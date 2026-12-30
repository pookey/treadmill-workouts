import Foundation
import HealthKit
import PadKit
import WatchConnectivity
import WatchKit

/// Runs a pad workout as a real Apple Watch workout (HKWorkoutSession), so it lands in Apple Health with
/// full Activity ring credit. Mirrors the session to the iPhone app, which relays heart rate to the Mac
/// app and the pad's speed and distance back here.
///
/// The iPhone (or the Mac, through the iPhone) runs the pad workout; this app is a remote for it: it lists
/// the workouts, asks the iPhone to open one, shows the running workout and sends Start/Pause/Skip/End.
/// Outside a Watch workout that goes over WatchConnectivity; during one, over the mirrored session.
///
/// Linked to a pad workout, the iPhone saves that workout to Apple Health (the pad's distance, steps
/// and calories, and the best heart rate: a strap on the iPhone or Mac, else this Watch's, which may be
/// a strap paired to the Watch). Ours is then discarded and stops collecting energy so nothing counts
/// twice. On its own (Walk/Run without the pad) it's a normal Watch workout and is saved.
///
/// A run outside led by the iPhone works the same way. One the Watch leads itself is `OutdoorWorkout`; while
/// that's on, this stays out of the way.
@MainActor
final class WorkoutManager: NSObject, ObservableObject {
    static let shared = WorkoutManager()

    @Published private(set) var running = false
    @Published private(set) var paused = false
    @Published private(set) var heartRate: Int?
    @Published private(set) var activeKcal: Double = 0
    @Published private(set) var started: Date?
    @Published private(set) var padSpeedKmh: Double?
    @Published private(set) var padDistanceM: Double = 0
    @Published private(set) var workoutName: String?
    @Published private(set) var phoneLinked = false
    /// The iPhone app is reachable over WatchConnectivity.
    @Published private(set) var phoneReachable = false
    /// Workouts to choose from, sent by the iPhone app.
    @Published private(set) var library: [Workout] = []
    /// The pad workout as the iPhone or Mac runs it (nil when none is open).
    @Published private(set) var status: LiveStatus?
    private var statusSeen = Date.distantPast
    /// What the workout just finished came to, until you close it or the next one starts.
    @Published private(set) var summary: WorkoutResult?
    /// The pad workout so far, for its summary.
    private var tally: WorkoutTally?
    /// The pad workout that has ended: a late update about it mustn't bring its screen back.
    @Published private var endedID: UUID?
    private var statusTimer: Timer?
    @Published var message = ""

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var dataSource: HKLiveWorkoutDataSource?
    /// The Mac's session id, once the Mac has told us; saved on the workout so the iPhone importer skips the Mac's copy.
    private var macSessionID: UUID?
    /// The iPhone opened this workout for a pad workout, so it's never ours to save, even before we hear which one.
    private var openedByPhone = false
    private var starting = false
    /// When we last asked for the session to be mirrored to the iPhone. Nil: not yet, or the link was lost.
    private var mirrorAsked: Date?
    /// Data has gone through the mirrored session, so the iPhone really has it. (`phoneLinked` can also be
    /// WatchConnectivity, which stops when our app isn't in front.)
    private var mirrored = false
    private var lastPadDistance: (at: Date, m: Double)?
    private var heartbeat: Timer?

    private var shareTypes: Set<HKSampleType> {
        [HKObjectType.workoutType(), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.activeEnergyBurned),
         HKQuantityType(.heartRate)]
    }
    private var readTypes: Set<HKObjectType> {
        [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned), HKObjectType.workoutType()]
    }

    private override init() {
        super.init()
        if let d = try? Data(contentsOf: Self.libraryFile), case let .library(ws)? = try? LiveMessage.decode(d) { library = ws }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.status != nil, Date().timeIntervalSince(self.statusSeen) > 10 else { return }
                self.status = nil
            }
        }
    }

    /// A pad workout is open on the iPhone or Mac, so the buttons act on it (and the belt).
    var padLinked: Bool { status.map { $0.state != "done" && $0.sessionID != endedID } ?? false }

    /// There's a workout session here, or about to be.
    var busy: Bool { session != nil || starting }

    /// Time recorded so far, without the pauses.
    func elapsed(at date: Date) -> Double { builder?.elapsedTime(at: date) ?? 0 }

    func closeSummary() { summary = nil }

    /// Ask the iPhone for the workout list (and the running workout, if any).
    func hello() { send(.hello) }

    /// Open this workout on the iPhone, ready to start.
    func choose(_ w: Workout) { send(.chooseWorkout(name: w.name)) }

    /// Start, pause, resume, skip or end the pad workout on the iPhone or Mac. The Watch taps once it has
    /// been delivered, and says so clearly when it hasn't.
    func command(_ c: LiveCommand) {
        commandID += 1
        let id = commandID
        let ending = c == .end ? status?.sessionID : nil
        commandState = .sending
        deliver(.command(c)) { [weak self] ok in
            guard let self else { return }
            if ok, let ending { self.padEnded(ending) }
            guard id == self.commandID else { return }
            self.commandState = ok ? .sent : .failed
            WKInterfaceDevice.current().play(ok ? .click : .failure)
            Task {
                try? await Task.sleep(for: .seconds(ok ? 2 : 6))
                if id == self.commandID { self.commandState = nil }
            }
        }
        // No answer either way counts as not delivered.
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard id == self.commandID, self.commandState == .sending else { return }
            self.commandState = .failed
            WKInterfaceDevice.current().play(.failure)
        }
    }

    enum CommandState { case sending, sent, failed }
    /// What became of the last button press.
    @Published private(set) var commandState: CommandState?
    private var commandID = 0

    private func takeContext(_ ctx: [String: Any]) {
        if let d = ctx["library"] as? Data, case let .library(ws)? = try? LiveMessage.decode(d) { keepLibrary(ws) }
    }

    /// Also on file, so the workouts are here when the app is opened with the iPhone at home.
    private func keepLibrary(_ ws: [Workout]) {
        guard ws != library else { return }
        library = ws
        try? LiveMessage.library(ws).encoded().write(to: Self.libraryFile, options: .atomic)
    }

    private static let libraryFile = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Library.json")

    func requestAuthorization() async {
        try? await store.requestAuthorization(toShare: shareTypes, read: readTypes)
    }

    // MARK: Start / stop

    func start(run: Bool) async {
        guard session == nil, !starting, !OutdoorWorkout.shared.active else { return }
        // Left from a pad workout we never joined: this one is ours to save.
        macSessionID = nil
        workoutName = nil
        openedByPhone = false
        let config = HKWorkoutConfiguration()
        config.activityType = run ? .running : .walking
        config.locationType = .indoor
        await start(config)
    }

    /// The iPhone app opened us for a pad workout that started there or on the Mac. It asks again when it
    /// hasn't heard from us.
    func openedForPad(_ config: HKWorkoutConfiguration) async {
        guard !OutdoorWorkout.shared.active else { return }  // a run outside goes on
        guard session == nil else { mirror(); return }
        guard !starting else { return }
        openedByPhone = true
        await start(config)
        if session == nil { openedByPhone = false } else { WKInterfaceDevice.current().play(.start) }
    }

    private func start(_ config: HKWorkoutConfiguration) async {
        guard session == nil, !starting else { return }
        starting = true
        summary = nil
        defer { starting = false }
        await OutdoorWorkout.shared.recover()  // there can only be one session, so first end any a crash left
        OutdoorWorkout.shared.close()
        await requestAuthorization()
        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: config)
            let b = s.associatedWorkoutBuilder()
            let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
            source.disableCollection(for: HKQuantityType(.distanceWalkingRunning))  // the pad's distance is used instead
            b.dataSource = source
            dataSource = source
            if openedByPhone || macSessionID != nil { leaveEnergyToPhone() }
            s.delegate = self
            b.delegate = self
            session = s
            builder = b
            lastPadDistance = nil
            padDistanceM = 0
            activeKcal = 0
            heartRate = nil
            let now = Date()
            s.startActivity(with: now)
            try await b.beginCollection(at: now)
            started = now
            running = true
            message = ""
            startHeartbeat()
            mirror()
        } catch {
            message = "Couldn't start: \(error.localizedDescription)"
            session = nil
            builder = nil
            dataSource = nil
        }
    }

    /// Mirrors our session to the iPhone app, which is how it joins. Tried again with the heartbeat until the
    /// iPhone answers: since iOS 26 the request can fail without ever returning, above all when it's made
    /// before the session runs (https://developer.apple.com/forums/thread/804276).
    private func mirror() {
        guard let s = session, s.state == .running || s.state == .paused, !mirrored,
              mirrorAsked.map({ Date().timeIntervalSince($0) > 9 }) ?? true else { return }
        mirrorAsked = Date()
        Task {
            do {
                try await s.startMirroringToCompanionDevice()
                if message == Self.notMirrored { message = "" }
            } catch {
                guard session === s, !mirrored else { return }
                mirrorAsked = nil
                message = Self.notMirrored
            }
        }
    }

    private static let notMirrored = "iPhone not reachable: no heart rate for the iPhone or Mac."

    func togglePause() {
        if padLinked {
            command(status?.state == "running" ? .pause : .resume)  // the pad's state then pauses or resumes ours
            return
        }
        guard let s = session else { return }
        if paused { s.resume() } else { s.pause() }
    }

    /// Ends the pad workout too, if one is linked (that pauses the belt and saves it); ours ends when it has.
    func end() {
        if padLinked { command(.end) }
        endLocal()
    }

    private func endLocal() {
        guard let s = session, s.state != .ended, s.state != .stopped else { return }
        send(.watchWorkout(running: false, sessionID: macSessionID))
        s.stopActivity(with: Date())
    }

    /// Shows the summary of a pad workout, once the iPhone or Mac has said it's over (or taken our End).
    private func padEnded(_ id: UUID) {
        guard let t = tally, t.sessionID == id, endedID != id else { return }
        endedID = id
        guard t.movingSeconds >= 1 else { return }
        summary = WorkoutResult(t)
        WKInterfaceDevice.current().play(.stop)
    }

    private func finish(_ s: HKWorkoutSession, at date: Date) async {
        guard let b = builder else { return }
        heartbeat?.invalidate()
        // Linked to a pad workout: the iPhone saves that one to Apple Health with the pad's speed,
        // distance and steps and the strap's heart rate (or ours, relayed), so don't save a second copy.
        if openedByPhone || macSessionID != nil {
            try? await b.endCollection(at: date)
            b.discardWorkout()
            s.end()
            return
        }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        var result = WorkoutResult(name: s.workoutConfiguration.activityType == .running ? "Run" : "Walk",
                                   seconds: b.elapsedTime(at: date))
        result.kcal = Int(activeKcal.rounded())
        result.averageHR = b.statistics(for: HKQuantityType(.heartRate))?.averageQuantity().map { Int($0.doubleValue(for: bpm).rounded()) }
        WKInterfaceDevice.current().play(.stop)
        // Started by mistake, most likely. The same limit as for pad workouts.
        if result.seconds < WorkoutRunner.minSessionSeconds {
            try? await b.endCollection(at: date)
            b.discardWorkout()
            result.note = "Under a minute, so not saved."
            summary = result
            s.end()
            return
        }
        do {
            var meta: [String: Any] = [HKMetadataKeyIndoorWorkout: true]
            if let id = macSessionID { meta[HKMetadataKeyExternalUUID] = id.uuidString }
            if let n = workoutName { meta["WalkingPadWorkout"] = n }
            try await b.addMetadata(meta)
            try await b.endCollection(at: date)
            _ = try await b.finishWorkout()
            result.note = "Saved to Apple Health."
        } catch {
            result.warning = "Couldn't save: \(error.localizedDescription)"
        }
        summary = result
        s.end()
    }

    private func reset() {
        session = nil
        builder = nil
        running = false
        paused = false
        started = nil
        padSpeedKmh = nil
        workoutName = nil
        macSessionID = nil
        openedByPhone = false
        mirrorAsked = nil
        mirrored = false
        phoneLinked = false
    }

    // MARK: Link to the iPhone (and through it, the Mac)

    private func startHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.running else { return }
                self.mirror()
                self.send(.watchWorkout(running: true, sessionID: self.macSessionID))
            }
        }
    }

    private func send(_ m: LiveMessage) { deliver(m) { _ in } }

    /// Over the mirrored workout session if there is one, else WatchConnectivity (also when the mirrored
    /// session fails). `done` says whether the iPhone got it.
    private func deliver(_ m: LiveMessage, done: @escaping @MainActor (Bool) -> Void) {
        guard let d = try? m.encoded() else { done(false); return }
        guard let s = session else { deliverDirect(d, done: done); return }
        s.sendToRemoteWorkoutSession(data: d) { [weak self] ok, _ in
            Task { @MainActor in
                if self?.session === s { self?.mirrored = ok; self?.phoneLinked = ok }
                if ok { done(true) } else if case .command = m { self?.deliverDirect(d, done: done) } else { done(false) }
            }
        }
    }

    private func deliverDirect(_ d: Data, done: @escaping @MainActor (Bool) -> Void) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            done(false)
            return
        }
        WCSession.default.sendMessageData(d, replyHandler: { _ in Task { @MainActor in done(true) } },
                                          errorHandler: { _ in Task { @MainActor in done(false) } })
    }

    private func received(_ data: [Data]) {
        for d in data {
            guard let m = try? LiveMessage.decode(d) else { continue }
            if OutdoorWorkout.shared.active {
                // Your own run: what the iPhone or Mac is doing mustn't replace it, or end it.
                if case let .library(ws) = m { keepLibrary(ws) }
                continue
            }
            if session != nil { phoneLinked = true }
            switch m {
            case let .workoutStarted(id, name, _, _):
                leaveEnergyToPhone()
                macSessionID = id
                workoutName = name
                lastPadDistance = nil
                if running { send(.watchWorkout(running: true, sessionID: id)) }
            case let .pad(p):
                if macSessionID == nil { leaveEnergyToPhone(); macSessionID = p.sessionID }
                guard p.sessionID == macSessionID else { continue }
                padSpeedKmh = p.speedKmh
                addPadDistance(p)
            case let .workoutEnded(id):
                padEnded(id)
                guard id == macSessionID else { continue }
                if session != nil { endLocal() } else { macSessionID = nil; workoutName = nil }  // we never joined it
            case let .status(st):
                if let prev = status, prev.sessionID == st.sessionID, st.state == "running" {
                    var cues = CuePlanner.cues(for: st.workout, from: prev.clock, to: st.clock)
                    if let h = st.paceHint, h != prev.paceHint, h != .onPace { cues.append(.nudge(h)) }
                    // About once a second, so within a second or so of the iPhone's beeps.
                    WristTaps.play(cues)
                }
                // Started elsewhere while a run outside was only being looked at here.
                if ["starting", "running"].contains(st.state), OutdoorWorkout.shared.workout != nil { OutdoorWorkout.shared.close() }
                status = st
                statusSeen = Date()
                follow(st)
                if workoutName == nil, running { workoutName = st.workout.name }
                // Keep our workout's pause state in step with the belt's.
                if let s = session {
                    if st.state == "paused", !paused { s.pause() }
                    if st.state == "running", paused { s.resume() }
                }
                if st.state == "done", st.sessionID == macSessionID { endLocal() }
            case let .library(ws):
                keepLibrary(ws)
            default:
                break
            }
        }
    }

    /// Keeps the figures for the summary.
    private func follow(_ st: LiveStatus) {
        if tally?.sessionID == st.sessionID {
            tally?.add(st, at: Date())
        } else if st.state != "ready", st.state != "done" {
            tally = WorkoutTally(st, at: Date())
        }
        if st.state == "done" {
            padEnded(st.sessionID)
            // The last word on it: the final figures, and whether the belt really stopped.
            if let t = tally, t.sessionID == st.sessionID, summary?.id == st.sessionID { summary = WorkoutResult(t) }
        } else if st.sessionID != endedID {
            summary = nil  // the next one
        }
    }

    nonisolated static let hapticsKey = "cueHaptics"

    /// Linked to a pad workout: the iPhone saves it with the pad's distance and calories, so stop
    /// collecting our own energy (samples the live builder collects stay in Health even when the
    /// workout is discarded, and would count twice). Heart rate is still collected and relayed.
    private func leaveEnergyToPhone() {
        guard let source = dataSource else { return }
        source.disableCollection(for: HKQuantityType(.activeEnergyBurned))
        source.disableCollection(for: HKQuantityType(.basalEnergyBurned))
    }

    /// Tracks the pad distance for the display. It isn't added to our workout: the iPhone saves the
    /// pad workout with it, and ours is discarded.
    private func addPadDistance(_ p: LiveMessage.PadSample) {
        guard builder != nil, let started, p.at > started else { return }
        padDistanceM = max(padDistanceM, p.distanceM)
    }
}

/// What a finished workout came to.
struct WorkoutResult: Identifiable {
    var id = UUID()
    var name: String
    var seconds: Double
    var distanceM: Int?
    var steps: Int?
    var kcal: Int?
    var averageHR: Int?
    var note = ""
    /// Something to act on, e.g. the belt may not have stopped.
    var warning = ""

    init(name: String, seconds: Double) {
        self.name = name
        self.seconds = seconds
    }

    init(_ t: WorkoutTally) {
        id = t.sessionID
        name = t.last.workout.name
        seconds = t.movingSeconds
        distanceM = t.last.distanceM
        steps = t.last.steps
        kcal = t.last.kcal
        averageHR = t.averageHeartRate
        note = seconds < WorkoutRunner.minSessionSeconds ? "Under a minute, so it isn't added to Apple Health."
            : "Your iPhone adds it to Apple Health."
        if t.last.state == "done" { warning = t.last.message }
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            self.paused = to == .paused
            switch to {
            case .running: self.mirror()
            case .stopped: await self.finish(s, at: date)
            case .ended: self.reset()
            default: break
            }
        }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in self.message = error.localizedDescription }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in
            if self.session === s { self.mirrored = true }
            self.received(data)
        }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        Task { @MainActor in
            guard self.session === s else { return }
            self.phoneLinked = false
            self.mirrorAsked = nil
            self.mirrored = false
        }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ b: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ b: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        let hr = b.statistics(for: HKQuantityType(.heartRate))?.mostRecentQuantity()?.doubleValue(for: bpmUnit)
        let kcal = b.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        let hrChanged = types.contains(HKQuantityType(.heartRate))
        Task { @MainActor in
            if let kcal { self.activeKcal = kcal }
            if let hr, hrChanged {
                self.heartRate = Int(hr.rounded())
                self.send(.heartRate(bpm: Int(hr.rounded()), at: Date()))
            }
        }
    }
}

extension WorkoutManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        let ctx = session.receivedApplicationContext
        Task { @MainActor in
            self.phoneReachable = reachable
            self.takeContext(ctx)
            SessionOutbox.send()
            if reachable { self.hello() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.phoneReachable = reachable
            if reachable { self.hello(); SessionOutbox.send() }
        }
    }

    /// The iPhone has kept a run outside.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let id = userInfo["outdoorReceived"] as? String else { return }
        Task { @MainActor in SessionOutbox.received(id) }
    }

    /// A run outside has gone to the iPhone. If it failed, it's sent again the next time the iPhone is near.
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard error == nil, let name = fileTransfer.file.metadata?["name"] as? String else { return }
        Task { @MainActor in SessionOutbox.delivered(name) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext ctx: [String: Any]) {
        Task { @MainActor in self.takeContext(ctx) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data) {
        Task { @MainActor in self.received([data]) }
    }
}
