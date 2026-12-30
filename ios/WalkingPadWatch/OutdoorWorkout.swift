import CoreLocation
import Foundation
import HealthKit
import PadKit
import WatchKit

/// Runs a workout outside from the Watch alone, with the iPhone at home.
///
/// PadKit's `OutdoorRunner` has the steps, the clock and the guidance. This feeds it the Watch's GPS, heart
/// rate, distance and energy, keeps a real outdoor HKWorkoutSession in step with it (which also keeps the app
/// going with the wrist down), and saves the workout and its route to Apple Health. The finished session then
/// goes to the iPhone when it's next around (`SessionOutbox`).
///
/// watchOS runs one workout session at a time, so this and `WorkoutManager` take turns: neither starts while
/// the other has one. It isn't mirrored to the iPhone.
@MainActor
final class OutdoorWorkout: NSObject, ObservableObject {
    static let shared = OutdoorWorkout()

    enum GPS { case finding, ready, denied, imprecise }

    /// The workout chosen to run outside, from its ready page until it's saved.
    @Published private(set) var workout: Workout?
    /// The run as it goes. Nil before the start.
    @Published private(set) var status: LiveStatus?
    @Published private(set) var result: WorkoutResult?
    @Published private(set) var gps = GPS.finding
    @Published private(set) var message = ""

    private var runner: OutdoorRunner?
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var routeBuilder: HKWorkoutRouteBuilder?
    private var location: CLLocationManager?
    private let heart = Heart()
    /// Collecting for Apple Health, from the moment the clock first runs. The value: whether that worked.
    private var collecting: Task<Bool, Never>?
    private var collected: Bool?
    private var began: Date?
    /// The session is stopping because we asked it to.
    private var ending = false
    private var wrapping = false
    private var savedToHealth = false
    private var averageHR: Int?
    /// When we last paused or resumed the session ourselves.
    private var asked = Date.distantPast
    private var lastFix: Date?
    private var locatingSince = Date()
    private var trouble = ""
    private var recovery: Task<Void, Never>?
    private var recovered = false
    private var alarming: Task<Void, Never>?

    /// There's a run outside going on, so nothing else may start.
    var active: Bool { session != nil }

    /// Heart rate from the live workout, if it's fresh.
    private final class Heart: HeartRateSource {
        var last: (bpm: Int, at: Date)?
        var current: Int? { last.flatMap { Date().timeIntervalSince($0.at) < 15 ? $0.bpm : nil } }
    }

    // MARK: Ready page

    /// Opens the ready page, and asks for what a run outside needs the first time.
    func open(_ w: Workout) async {
        guard workout == nil, !active, !WorkoutManager.shared.busy else { return }
        await recover()  // before a new recording takes the place of one a crash left
        guard workout == nil, result == nil, !active, !WorkoutManager.shared.busy else { return }
        let r = OutdoorRunner(workout: w, device: "Apple Watch", hr: heart, link: nil, cues: WatchCues.shared,
                              outDir: SessionOutbox.documents)
        r.onStatus = { [weak self] in self?.status = $0 }
        r.onState = { [weak self] in self?.follow($0) }
        r.onSession = { [weak self] in await self?.save($0) }
        reset()
        runner = r
        workout = r.workout
        let share: Set<HKSampleType> = [HKObjectType.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.distanceWalkingRunning),
                                        HKQuantityType(.activeEnergyBurned), HKQuantityType(.heartRate), HKQuantityType(.stepCount)]
        try? await store.requestAuthorization(toShare: share, read: share)
        guard runner === r else { return }  // closed meanwhile
        locate()
    }

    /// Back from the ready page without running, or a pad workout has started. A run under way stays.
    func close() {
        guard !active else { return }
        stopLocating()
        reset()
    }

    func closeResult() { result = nil }

    private func reset() {
        runner = nil
        workout = nil
        status = nil
        result = nil
        session = nil
        builder = nil
        routeBuilder = nil
        collecting = nil
        collected = nil
        began = nil
        ending = false
        wrapping = false
        savedToHealth = false
        averageHR = nil
        heart.last = nil
        asked = .distantPast
        lastFix = nil
        gps = .finding
        message = ""
        trouble = ""
    }

    // MARK: Buttons

    func command(_ c: LiveCommand) {
        guard let r = runner else { return }
        if c == .resume, r.state == .ready { Task { await start() }; return }
        Task { await r.perform(c) }
    }

    /// The End & Save question is open.
    func hold(_ on: Bool) { runner?.holdClock = on }

    /// Starts the workout session at once, while the app is certainly in front, and the 3-2-1. Collecting for
    /// Apple Health begins with the clock.
    private func start() async {
        guard let r = runner, r.state == .ready else { return }
        if session == nil {
            guard !WorkoutManager.shared.busy else { message = "Another workout is running."; return }
            let config = HKWorkoutConfiguration()
            config.activityType = r.workout.meanSpeedKmh < 7 && r.workout.peakKmh < 7 ? .walking : .running
            config.locationType = .outdoor
            do {
                let s = try HKWorkoutSession(healthStore: store, configuration: config)
                let b = s.associatedWorkoutBuilder()
                let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
                source.enableCollection(for: HKQuantityType(.stepCount), predicate: nil)
                b.dataSource = source
                s.delegate = self
                b.delegate = self
                session = s
                builder = b
                routeBuilder = b.seriesBuilder(for: HKSeriesType.workoutRoute()) as? HKWorkoutRouteBuilder
                let now = Date()
                UserDefaults.standard.set(now, forKey: Self.runningKey)
                s.startActivity(with: now)
                message = ""
            } catch {
                message = "Couldn't start: \(error.localizedDescription)"
                return
            }
        }
        await r.start()
    }

    // MARK: Keeping the workout session in step

    private func follow(_ state: OutdoorRunner.State) {
        switch state {
        case .running:
            if began == nil { collect() }
            if asked != .distantPast { ask(paused: false) }  // it has been paused, perhaps during the 3-2-1
        case .paused: ask(paused: true)
        case .done:
            ending = true
            guard let r = runner else { return }
            Task {
                await r.end()  // the runner is done before the session has been handed over (`save`): wait for that
                await wrapUp()
            }
        default: break
        }
    }

    private func collect() {
        guard let b = builder else { return }
        let at = Date()
        began = at
        collecting = Task {
            do { try await b.beginCollection(at: at); return true } catch {
                NSLog("Couldn't begin collecting: %@", error.localizedDescription)
                return false
            }
        }
    }

    /// Whether Apple Health is collecting. If it doesn't answer in good time, it isn't, and the iPhone saves the run.
    private func isCollecting() async -> Bool {
        if let collected { return collected }
        guard let collecting else { return false }
        let ok = await within(10, collecting) ?? false
        collected = ok
        return ok
    }

    private func ask(paused: Bool) {
        guard let s = session, !ending else { return }
        asked = Date()
        if paused { s.pause() } else { s.resume() }
        // The session changes a moment later. If two quick presses left it the wrong way round, put it right.
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard session === s, !ending, let r = runner, Date().timeIntervalSince(asked) >= 1.9 else { return }
            if r.state == .paused, s.state == .running { s.pause() }
            if r.state == .running, s.state == .paused { s.resume() }
        }
    }

    /// The session changed. Just after we asked, it's only answering; otherwise watchOS did it, and the run follows.
    private func sessionChanged(_ s: HKWorkoutSession, to: HKWorkoutSessionState) {
        guard session === s, !ending, let r = runner else { return }
        switch to {
        case .paused where Date().timeIntervalSince(asked) > 2 && r.state == .running: r.pause()
        case .running where Date().timeIntervalSince(asked) > 2 && r.state == .paused: Task { await r.start() }
        case .stopped, .ended: lost("The Watch ended the workout early.")
        default: break
        }
    }

    /// Both buttons on the Watch pressed together.
    private func pauseOrResume() {
        guard let r = runner, !ending else { return }
        if r.state == .running { r.pause() } else if r.state == .paused { Task { await r.start() } }
    }

    /// Without a session the app would soon be suspended, so save the run as far as it got.
    private func lost(_ why: String) {
        guard let r = runner, session != nil, !ending else { return }
        ending = true
        trouble = why
        Task {
            await r.end()
            await wrapUp()
        }
    }

    // MARK: The end

    /// The run is over and long enough to keep: into Apple Health, then on its way to the iPhone.
    private func save(_ finished: HealthSession) async -> String? {
        ending = true
        stopLocating()
        await saveToHealth(finished)
        var s = finished
        s.outdoor = true
        s.watchRecorded = savedToHealth ? true : nil  // if Health didn't take it, the iPhone saves it
        guard SessionOutbox.put(s) else {
            // The runner deletes its recording after this, so keep a copy to try again.
            try? FileManager.default.copyItem(at: OutdoorRunner.journalURL(in: SessionOutbox.documents), to: Self.asideURL())
            recovered = false
            return savedToHealth ? "Saved to Apple Health, but it can't be sent to your iPhone."
                : "This run couldn't be saved."
        }
        return savedToHealth ? "Saved to Apple Health. Your iPhone gets it when it's next nearby."
            : "Your iPhone adds it to Apple Health when it's next nearby."
    }

    private func saveToHealth(_ finished: HealthSession) async {
        guard let s = session, let b = builder, let began, await isCollecting() else { return }
        let end = max(Date(), began.addingTimeInterval(1))
        await stop(s, at: end)
        averageHR = Self.averageHeartRate(b)
        do {
            let workout = try await finish(b, finished, from: began, to: end)
            savedToHealth = true
            if let workout, lastFix != nil {
                do { _ = try await routeBuilder?.finishRoute(with: workout, metadata: nil) } catch {
                    NSLog("Couldn't save the route: %@", error.localizedDescription)
                }
            }
        } catch {
            NSLog("Couldn't save the workout: %@", error.localizedDescription)
        }
    }

    /// Stops the session, but doesn't end it: the last readings come in before it has stopped.
    private func stop(_ s: HKWorkoutSession, at end: Date) async {
        guard s.state == .running || s.state == .paused else { return }
        s.stopActivity(with: end)
        for _ in 0..<30 where s.state != .stopped && s.state != .ended { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Saves what the builder collected as a workout, with one segment per step. It throws if that fails. No
    /// workout and no error means it's saved but the Watch is locked, so only the route can't be added.
    private func finish(_ b: HKLiveWorkoutBuilder, _ run: HealthSession, from start: Date, to end: Date) async throws -> HKWorkout? {
        let segments: [HKWorkoutEvent] = run.laps.compactMap {
            let from = max($0.start, start), to = min($0.end, end)
            return to > from ? HKWorkoutEvent(type: .segment, dateInterval: DateInterval(start: from, end: to), metadata: nil) : nil
        }
        if !segments.isEmpty { try? await b.addWorkoutEvents(segments) }
        try await b.addMetadata([HKMetadataKeyIndoorWorkout: false, HKMetadataKeyExternalUUID: run.id.uuidString,
                                 "WalkingPadWorkout": run.name])
        try await b.endCollection(at: end)
        let workout = try await b.finishWorkout()
        Self.noteInHealth(run.id)
        return workout
    }

    private static func averageHeartRate(_ b: HKLiveWorkoutBuilder) -> Int? {
        b.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()
            .map { Int($0.doubleValue(for: .count().unitDivided(by: .minute())).rounded()) }
    }

    /// Runs that are in Apple Health, noted at once, so a crash before the iPhone has been told can't add one twice.
    private static func noteInHealth(_ id: UUID) {
        let known = UserDefaults.standard.stringArray(forKey: inHealthKey) ?? []
        UserDefaults.standard.set(Array((known + [id.uuidString]).suffix(20)), forKey: inHealthKey)
    }

    private static func inHealth(_ id: UUID) -> Bool {
        UserDefaults.standard.stringArray(forKey: inHealthKey)?.contains(id.uuidString) ?? false
    }

    private static let inHealthKey = "outdoorInHealth"

    /// Ends the session and shows what the run came to.
    private func wrapUp() async {
        guard let r = runner, !wrapping else { return }
        wrapping = true
        ending = true
        stopLocating()
        if let b = builder, !savedToHealth {
            // Under a minute, most likely started by mistake, or Health wouldn't have it.
            if await isCollecting() { try? await b.endCollection(at: Date()) }
            b.discardWorkout()
        }
        // Before the session ends: after that, taps and the voice are cut off with the wrist down.
        WKInterfaceDevice.current().play(.stop)
        try? await Task.sleep(for: .milliseconds(400))
        await WatchCues.shared.finishTalking()
        session?.end()
        UserDefaults.standard.removeObject(forKey: Self.runningKey)
        Self.removeFitFiles()
        var out: WorkoutResult?
        if r.movingSeconds >= 1 || !trouble.isEmpty {
            var o = WorkoutResult(name: r.workout.name, seconds: r.movingSeconds)
            o.distanceM = Int(r.distanceM.rounded())
            o.steps = r.steps
            o.kcal = r.kcal
            o.averageHR = averageHR
            o.warning = trouble
            o.note = r.movingSeconds < WorkoutRunner.minSessionSeconds ? "Under a minute, so not saved." : r.healthNote ?? ""
            out = o
        }
        reset()
        result = out
    }

    /// The runner also writes a FIT file, which can't be got at on the Watch. The iPhone has it all.
    private static func removeFitFiles() {
        let files = (try? FileManager.default.contentsOfDirectory(at: SessionOutbox.documents, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "fit" { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: After a crash

    /// When our session started, while there is one.
    private static let runningKey = "outdoorSessionStarted"

    /// At launch: saves the run a crash cut short, in Apple Health if its session is still there, and tells you.
    /// Tried again later if something went wrong. A session from a pad workout isn't touched.
    func recover() async {
        if recovery == nil {
            guard !recovered, session == nil else { return }
            recovery = Task {
                recovered = await recoverNow()
                recovery = nil
            }
        }
        await recovery?.value
    }

    private typealias CutShort = (url: URL, run: SessionJournal.Recovered)

    /// False if there's something left to try again.
    private func recoverNow() async -> Bool {
        // The session first: it wants its data source back at once.
        let (left, sure) = await leftOver()
        // Out of the way of the next run, which writes over the recording.
        let files = FileManager.default, main = OutdoorRunner.journalURL(in: SessionOutbox.documents)
        if files.fileExists(atPath: main.path) { try? files.moveItem(at: main, to: Self.asideURL()) }
        var runs: [CutShort] = []
        for url in (try? files.contentsOfDirectory(at: SessionOutbox.documents, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "jsonl" && (url.lastPathComponent.hasPrefix(Self.asidePrefix) || url.lastPathComponent == main.lastPathComponent) {
            if let r = SessionJournal.recover(url) { runs.append((url, r)) } else { try? files.removeItem(at: url) }  // nothing in it
        }
        runs.sort { $0.run.activity.start < $1.run.activity.start }
        var ok = sure
        if let left {
            // The newest recording is this session's, unless the app closed before the clock ran.
            let from = left.startDate ?? .distantPast
            if let r = runs.last, r.run.activity.start > from.addingTimeInterval(-5) {
                runs.removeLast()
                if await !rescue(r, left) { ok = false }
            } else {
                alarm()
                await discard(left)
                WatchCues.shared.announce("Walking Pad closed. Your run has ended.")
                await endRecovered(left)
            }
        }
        for r in runs where await !rescue(r, nil) { ok = false }
        Self.removeFitFiles()
        return ok
    }

    private enum LeftOver { case session(HKWorkoutSession), gone, failed }

    /// The session of a run outside that a crash left going, collecting again. `sure` is false if it couldn't be found out.
    private func leftOver() async -> (HKWorkoutSession?, sure: Bool) {
        guard let started = UserDefaults.standard.object(forKey: Self.runningKey) as? Date else { return (nil, true) }
        let store = store
        let asking = Task { () -> LeftOver in
            do { return try await store.recoverActiveWorkoutSession().map { LeftOver.session($0) } ?? .gone } catch {
                NSLog("Couldn't recover the workout session: %@", error.localizedDescription)
                return .failed
            }
        }
        switch await within(10, asking) ?? .failed {
        case let .session(s):
            // Another one, from a pad workout since: not ours to end.
            if let at = s.startDate, abs(at.timeIntervalSince(started)) > 10 { break }
            let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: s.workoutConfiguration)
            source.enableCollection(for: HKQuantityType(.stepCount), predicate: nil)
            let b = s.associatedWorkoutBuilder()
            s.delegate = self
            b.delegate = self
            b.dataSource = source
            return (s, true)
        case .gone: break
        case .failed:
            // No session lasts this long, so stop asking.
            if Date().timeIntervalSince(started) < 24 * 3600 { return (nil, false) }
        }
        UserDefaults.standard.removeObject(forKey: Self.runningKey)
        return (nil, true)
    }

    /// Saves a run that was cut short: in Apple Health here if its session came back, otherwise through the iPhone.
    /// False if it couldn't be passed on; its recording then stays.
    private func rescue(_ cut: CutShort, _ s: HKWorkoutSession?) async -> Bool {
        let seconds = cut.run.activity.timerSeconds ?? 0
        let long = seconds >= WorkoutRunner.minSessionSeconds
        var run = HealthSession(activity: cut.run.activity, name: cut.run.name, id: cut.run.id)
        run.outdoor = true
        // Closed after the run was saved: nothing was cut short.
        let known = Self.inHealth(run.id)
        let recent = !known && (s != nil || Date().timeIntervalSince(run.end) < 600)
        if recent { alarm() }
        var saved = known, hr: Int?
        if let s, !known {
            hr = Self.averageHeartRate(s.associatedWorkoutBuilder())
            if long { saved = await finishRecovered(s, run) }
            if !saved { await discard(s) }
        }
        var kept = true
        if long {
            run.watchRecorded = saved ? true : nil
            kept = SessionOutbox.put(run)
        }
        if kept { try? FileManager.default.removeItem(at: cut.url) }
        if !known, long || recent {
            var o = WorkoutResult(name: run.name, seconds: seconds)
            o.distanceM = Int(run.distanceM.rounded())
            o.steps = run.steps
            o.kcal = Int(run.kcal.rounded())
            o.averageHR = hr
            o.warning = "Walking Pad closed during this run, so it ended early."
            o.note = !long ? "Under a minute, so not saved."
                : saved ? "Saved to Apple Health up to then."
                : kept ? "Your iPhone adds it to Apple Health, up to then, when it's next nearby."
                : "It couldn't be saved yet. Walking Pad tries again when it's next opened."
            result = o
        }
        if recent {
            WatchCues.shared.announce("Walking Pad closed. " + (!long ? "Your run has ended."
                : saved || kept ? "Your run so far is saved." : "Your run couldn't be saved yet."))
        }
        if let s { await endRecovered(s) }
        return kept
    }

    /// False if Apple Health didn't take it.
    private func finishRecovered(_ s: HKWorkoutSession, _ run: HealthSession) async -> Bool {
        let b = s.associatedWorkoutBuilder()
        // Opened again at once, up to now. Otherwise nobody knows what happened since the last reading.
        let end = max(Date().timeIntervalSince(run.end) > 30 ? run.end : Date(), run.start.addingTimeInterval(1))
        await stop(s, at: end)
        do {
            guard let workout = try await finish(b, run, from: b.startDate ?? run.start, to: end) else { return true }
            await addRoute(run.route ?? [], to: workout)
            return true
        } catch {
            NSLog("Couldn't save the recovered workout: %@", error.localizedDescription)
            return Self.inHealth(run.id)
        }
    }

    private func addRoute(_ points: [GeoPoint], to workout: HKWorkout) async {
        let places = points.filter { (0...50).contains($0.hAcc) }.map {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon), altitude: $0.alt,
                       horizontalAccuracy: $0.hAcc, verticalAccuracy: $0.vAcc, timestamp: $0.t)
        }
        guard !places.isEmpty else { return }
        let route = HKWorkoutRouteBuilder(healthStore: store, device: nil)
        do {
            try await route.insertRouteData(places)
            _ = try await route.finishRoute(with: workout, metadata: nil)
        } catch {
            NSLog("Couldn't save the recovered route: %@", error.localizedDescription)
        }
    }

    private func discard(_ s: HKWorkoutSession) async {
        let b = s.associatedWorkoutBuilder()
        try? await b.endCollection(at: Date())
        b.discardWorkout()
    }

    /// Ends it once you've been told, as the taps and the voice need it.
    private func endRecovered(_ s: HKWorkoutSession) async {
        await alarming?.value
        await WatchCues.shared.finishTalking()
        s.end()
        UserDefaults.standard.removeObject(forKey: Self.runningKey)
    }

    /// The run has stopped without you knowing: hard to miss, whatever the step taps are set to.
    private func alarm() {
        alarming = Task {
            for _ in 0..<3 {
                WKInterfaceDevice.current().play(.failure)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private static let asidePrefix = "Unsent run "
    private static func asideURL() -> URL {
        SessionOutbox.documents.appendingPathComponent("\(asidePrefix)\(UUID().uuidString).jsonl")
    }

    // MARK: GPS

    /// Location updates may go on in the background. Setting it without the background mode in Info.plist
    /// crashes the app, so make sure.
    private static let backgroundLocation = (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?
        .contains("location") ?? false

    private func locate() {
        if location == nil {
            let l = CLLocationManager()
            l.desiredAccuracy = kCLLocationAccuracyBest
            l.activityType = .fitness
            l.delegate = self
            location = l
        }
        authorizationChanged()
    }

    private func authorizationChanged() {
        guard let l = location, runner != nil else { return }
        switch l.authorizationStatus {
        case .notDetermined: l.requestWhenInUseAuthorization()
        case .denied, .restricted: gps = .denied
        default:
            gps = l.accuracyAuthorization == .reducedAccuracy ? .imprecise : .finding
            locatingSince = Date()
            if Self.backgroundLocation { l.allowsBackgroundLocationUpdates = true }
            l.startUpdatingLocation()
        }
    }

    private func stopLocating() {
        location?.stopUpdatingLocation()
        if Self.backgroundLocation { location?.allowsBackgroundLocationUpdates = false }
        location?.delegate = nil
        location = nil
    }

    private func located(_ all: [CLLocation]) {
        guard let r = runner else { return }
        // The first can be an old one from before.
        let good = all.filter { (0...50).contains($0.horizontalAccuracy) && $0.timestamp > locatingSince.addingTimeInterval(-5) }
        guard let last = good.last else { return }
        lastFix = Date()
        if gps != .ready { gps = .ready }
        r.add(good.map {
            GeoPoint(t: $0.timestamp, lat: $0.coordinate.latitude, lon: $0.coordinate.longitude, alt: $0.altitude,
                     hAcc: $0.horizontalAccuracy, vAcc: $0.verticalAccuracy)
        }, speedMps: last.speed >= 0 ? last.speed : nil)
        if let began, r.state == .running {
            let route = good.filter { $0.timestamp >= began }
            if !route.isEmpty { routeBuilder?.insertRouteData(route) { _, _ in } }
        }
    }

    /// On the ready page: whether the last fix still counts.
    func checkFix() {
        if gps == .ready, let lastFix, Date().timeIntervalSince(lastFix) > 10 { gps = .finding }
    }
}

/// The task's value, or nil if it takes longer than this. The task itself goes on.
@MainActor
private func within<T: Sendable>(_ seconds: Double, _ task: Task<T, Never>) async -> T? {
    await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
        var waiting: CheckedContinuation<T?, Never>? = c
        @MainActor func answer(_ v: T?) {
            waiting?.resume(returning: v)
            waiting = nil
        }
        Task { @MainActor in answer(await task.value) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            answer(nil)
        }
    }
}

extension OutdoorWorkout: CLLocationManagerDelegate {
    // Core Location calls these on the thread the manager was made on: the main one.
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { located(locations) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated { authorizationChanged() }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}  // it keeps trying
}

extension OutdoorWorkout: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in self.sessionChanged(s, to: to) }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {
        let other = (error as? HKError)?.code == .errorAnotherWorkoutSessionStarted
        Task { @MainActor in
            guard self.session === s else { return }
            if other {
                self.lost("Another workout started on the Watch, so this one ended.")
            } else if s.state != .running, s.state != .paused {
                self.lost(error.localizedDescription)
            }
        }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        guard event.type == .pauseOrResumeRequest else { return }
        Task { @MainActor in if self.session === s { self.pauseOrResume() } }
    }
}

extension OutdoorWorkout: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ b: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ b: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        func sum(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
            let t = HKQuantityType(id)
            return types.contains(t) ? b.statistics(for: t)?.sumQuantity()?.doubleValue(for: unit) : nil
        }
        let distance = sum(.distanceWalkingRunning, .meter())
        let kcal = sum(.activeEnergyBurned, .kilocalorie())
        let steps = sum(.stepCount, .count())
        let hr = types.contains(HKQuantityType(.heartRate)) ? b.statistics(for: HKQuantityType(.heartRate)) : nil
        let bpm = hr?.mostRecentQuantity()?.doubleValue(for: .count().unitDivided(by: .minute()))
        Task { @MainActor in
            guard self.builder === b, let r = self.runner else { return }
            if let distance { r.measured(distanceM: distance) }
            if let kcal { r.measured(kcal: kcal) }
            if let steps { r.measured(steps: Int(steps.rounded())) }
            if let bpm { self.heart.last = (Int(bpm.rounded()), Date()) }
        }
    }
}
