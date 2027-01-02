import Combine
import Foundation
import PadKit
#if os(macOS)
import AppKit
#endif

struct LibraryItem: Identifiable {
    let url: URL
    let workout: Workout?
    let error: String?
    var id: String { url.path }
    var title: String { workout?.name ?? url.deletingPathExtension().lastPathComponent }
}

/// App state shared by the Mac and iPhone apps.
///
/// Either app can run a workout. The pad takes one Bluetooth connection, so the app that starts a workout
/// tells the other one, which lets go of the pad and shows a mirror of the workout instead (with
/// pause/resume/skip/end buttons that act on the running device).
@MainActor
final class AppModel: ObservableObject {
    let pad = PadClient.forApp()
    private(set) var history: HistoryStore!
    let hr = HeartRateMonitor()
    let link: SessionLink

    @Published var library: [LibraryItem] = []
    @Published var runner: WorkoutRunner?
    /// The workout open in `runner`, as it was before it was fitted to the treadmill.
    private(set) var chosen: Workout?
    /// A workout run outside, guided by the iPhone's GPS, instead of one on the treadmill.
    @Published private(set) var outdoor: OutdoorRunner?
    /// Set by the iPhone app: gives a run outside its positions while it's open (nil: it's closed). The Mac has no GPS.
    var onOutside: ((OutdoorRunner?) -> Void)?
    var canRunOutside: Bool { onOutside != nil }
    /// Your weight from Apple Health, for the calories of a run outside. Set by the iPhone app.
    var bodyMassKg: (() async -> Double?)?
    /// A workout running on the other device.
    @Published private(set) var remote: LiveStatus?
    /// The mirrored workout's time without skipped steps, for its summary.
    private(set) var remoteTally: WorkoutTally?
    @Published private(set) var remoteTrace: [(t: Double, speed: Double, hr: Int?)] = []
    @Published private(set) var peerName: String?
    /// What the other device has connected.
    struct Holding: Equatable { var pad = false, strap = false }
    @Published private(set) var peerHas = Holding()
    private var holding = Holding()
    private var holdingWatch: AnyCancellable?
    /// Your threshold speed as you entered it; used when there's no fitness test, or you'd rather use your own.
    @Published var manualThresholdKmh: Double {
        didSet { UserDefaults.standard.set(manualThresholdKmh, forKey: "manualThresholdKmh"); reload() }
    }
    /// Take the threshold from the latest fitness test, and follow it when it changes.
    @Published var thresholdFromTest: Bool {
        didSet { UserDefaults.standard.set(thresholdFromTest, forKey: "thresholdFromTest"); reload() }
    }
    /// 100% in workouts, and what the speed bands (easy, steady, threshold…) go by.
    var thresholdKmh: Double {
        if thresholdFromTest, let t = latestTest?.thresholdKmh { return t }
        return manualThresholdKmh > 0 ? manualThresholdKmh : defaultThresholdKmh
    }
    /// The threshold is really yours, not the starting default.
    var thresholdKnown: Bool { (thresholdFromTest && latestTest?.thresholdKmh != nil) || manualThresholdKmh > 0 }
    @Published var age: Int { didSet { UserDefaults.standard.set(age, forKey: "age") } }
    @Published var restingHR: Int { didSet { UserDefaults.standard.set(restingHR, forKey: "restingHR"); refreshLatestTest() } }
    /// A max heart rate you know (from a race or a hard effort); 0 when not set. It overrides the
    /// fitness test's peak and the age formula everywhere.
    @Published var knownMaxHR: Int { didSet { UserDefaults.standard.set(knownMaxHR, forKey: "knownMaxHR"); refreshLatestTest() } }
    var knownMax: Int? { (100...240).contains(knownMaxHR) ? knownMaxHR : nil }
    @Published var latestTest: FitnessTest.Result?
    /// The training plan built from a fitness test, with what's been done so far.
    @Published private(set) var plan: TrainingPlan?
    @Published var hrName: String {
        didSet { UserDefaults.standard.set(hrName, forKey: "hrName"); hr.preferredName = hrName }
    }

    /// Saves a finished session to Apple Health, or hands it over. Returns a note for the run screen.
    /// Set by each app (the iPhone saves directly; the Mac sends it to the iPhone).
    var saveSession: ((HealthSession) async -> String?)? {
        didSet { if saveSession != nil { Task { await handOverRecovered() } } }
    }
    /// Pause the belt when nobody has been walking on it for a few seconds.
    @Published var pauseOnStepOff: Bool = UserDefaults.standard.object(forKey: "pauseOnStepOff") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(pauseOnStepOff, forKey: "pauseOnStepOff")
            runner?.stepOff = pauseOnStepOff ? .init() : nil
        }
    }
    /// The fastest the belt may ever be set, on any treadmill. Raise it to use a faster one.
    @Published var topSpeedKmh: Double = {
        let v = UserDefaults.standard.double(forKey: "topSpeedKmh"); return v > 0 ? v : 12
    }() {
        didSet { UserDefaults.standard.set(topSpeedKmh, forKey: "topSpeedKmh"); pad.capKmh = topSpeedKmh }
    }
    static let topSpeedRange = 3.0...25.0
    /// The real Bluetooth connection; nil with a simulated pad.
    var bluetooth: BluetoothPad? { pad.transport as? BluetoothPad }

    /// Something that happened outside a workout, shown above the workout list until it's dismissed.
    @Published var notice: String?
    /// Called with the workout list whenever it's loaded (the iPhone app hands it to the Watch).
    var onLibrary: (([Workout]) -> Void)? { didSet { onLibrary?(workouts) } }
    /// The library, with the plan's next session first (so the Watch can start it too).
    var workouts: [Workout] {
        let next = plan?.next.flatMap { $0.kind == .retest ? nil : $0.workout }
        return (next.map { [$0] } ?? []) + [freeWalkWorkout] + library.compactMap(\.workout)
    }
    /// The iPhone app: a session from the Mac to save to Apple Health.
    var onRemoteSession: ((HealthSession) -> Void)?
    /// The workout running now, here or on the other device (nil when there's none), about once a second.
    /// The iPhone app shows it as a Live Activity on the Lock Screen and in the Dynamic Island.
    var onLiveStatus: ((LiveStatus?) -> Void)?

    let baseDir: URL
    var workoutsDir: URL { baseDir.appendingPathComponent("Workouts") }
    private var remoteSeen = Date.distantPast

    init(link: SessionLink) {
        self.link = link
        #if os(macOS)
        baseDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Walking pad")
        #else
        // Shown in the Files app under On My iPhone › Walking Pad.
        baseDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
        let d = UserDefaults.standard
        // Older versions kept two thresholds: one from the test, one for .zwo files (6.0 unless changed).
        let old = d.double(forKey: "personalThresholdKmh") > 0 ? d.double(forKey: "personalThresholdKmh")
            : d.double(forKey: "zwoThresholdKmh") == defaultThresholdKmh ? 0 : d.double(forKey: "zwoThresholdKmh")
        manualThresholdKmh = d.object(forKey: "manualThresholdKmh") as? Double ?? old
        thresholdFromTest = d.object(forKey: "thresholdFromTest") as? Bool ?? true
        hrName = UserDefaults.standard.string(forKey: "hrName") ?? ""
        age = UserDefaults.standard.integer(forKey: "age")
        restingHR = UserDefaults.standard.integer(forKey: "restingHR")
        knownMaxHR = UserDefaults.standard.integer(forKey: "knownMaxHR")
        savedLatestTest = loadTests().first
        latestTest = Self.adjusted(savedLatestTest, knownMaxHR: knownMaxHR, restingHR: restingHR)
        plan = loadPlan()
        hr.preferredName = hrName
        pad.capKmh = topSpeedKmh
        link.onMessage = { [weak self] m in self?.handle(m) }
        link.onPeerChange = { [weak self] in self?.peerChanged() }
        settingsSync = $age.map { _ in () }.merge(with: $restingHR.map { _ in () }, $knownMaxHR.map { _ in () }, $manualThresholdKmh.map { _ in () },
                                                  $thresholdFromTest.map { _ in () }, $hrModeTopKmh.map { _ in () }, $hrModeMinutes.map { _ in () })
            .merge(with: $hrModeZone.map { _ in () }, $pauseOnStepOff.map { _ in () }, $topSpeedKmh.map { _ in () })
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.stampSettings() } }
        peerName = link.peerName
        hr.onStrapReading = { [weak self] bpm in
            guard let self, self.peerName != nil, !self.peerHas.strap else { return }
            self.link.send(.strapReading(bpm: bpm))
        }
        holdingWatch = pad.$status.combineLatest(hr.$status)
            .map { Holding(pad: $0 == .connected, strap: $1 == "connected") }
            .removeDuplicates()
            .sink { [weak self] h in
                MainActor.assumeIsolated {
                    self?.holding = h
                    self?.link.send(.holding(pad: h.pad, strap: h.strap))
                }
            }
        seedWorkouts()
        reload()
        recoverRecording()
        history = HistoryStore(baseDir: baseDir)
        history.onChange = { [weak self] in self?.sendSync() }
        history.refresh()
        startDemoIfAsked()
        // A mirror with no news for a while: the other device went away mid-workout.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.remote != nil, Date().timeIntervalSince(self.remoteSeen) > 20 else { return }
                self.remoteGone()
            }
        }
    }

    /// For screenshots and tests, with the simulated pad only: WALKINGPAD_DEMO=<workout name> opens that
    /// workout at launch; WALKINGPAD_DEMO_START=1 also starts it. WALKINGPAD_DEMO_OUTDOOR=<workout name> (iPhone)
    /// opens and starts it outside, with a made-up route; with WALKINGPAD_DEMO_START=0 it isn't started.
    private func startDemoIfAsked() {
        let env = ProcessInfo.processInfo.environment
        let outside = env["WALKINGPAD_DEMO_OUTDOOR"]
        guard pad.simulated, let name = outside ?? env["WALKINGPAD_DEMO"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let w = self.workouts.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) else { return }
                if outside != nil {
                    self.startOutside(w)
                    if env["WALKINGPAD_DEMO_START"] != "0", let r = self.outdoor { Task { await r.start() } }
                    return
                }
                self.choose(w)
                if env["WALKINGPAD_DEMO_START"] == "1", let r = self.runner { Task { await r.start() } }
            }
        }
    }

    /// True while a workout runs here, on the belt or outside (it has been started and hasn't finished).
    var localActive: Bool { beltCheck || runner?.active ?? false || outdoor?.active ?? false }
    /// A belt check has the pad: never let go of it for a paired iPhone, or the belt could be left running.
    private let beltCheck = ProcessInfo.processInfo.environment["WALKINGPAD_BELT_CHECK"] != nil

    // MARK: - Link

    private func handle(_ m: LiveMessage) {
        switch m {
        case let .heartRate(bpm, _):
            hr.watchReading(bpm)
        case let .controller(_, sessionID):
            if sessionID == nil {
                remoteGone()
            } else if !localActive {
                pad.release(true)
            }
        case .releasePad:
            if !localActive, outdoor == nil { pad.release(true, for: 120) }  // with a run outside open, it's let go already
        case let .status(s):
            guard !localActive else { return }
            pad.release(true)
            if remote?.sessionID != s.sessionID { remoteTrace = [] }
            if remoteTally?.sessionID == s.sessionID { remoteTally?.add(s, at: Date()) } else { remoteTally = WorkoutTally(s, at: Date()) }
            if s.state == "running" { remoteTrace.append((s.clock, s.speedKmh, s.heartRate)) }
            remote = s
            remoteSeen = Date()
            if s.state != "ready" { onLiveStatus?(s) }
            if s.state == "done" { remoteGone(keep: true) }
        case let .command(c):
            if let o = outdoor {
                // Resume before the start is Start pressed on the Watch, with the iPhone already in a pocket.
                if o.active || (c == .resume && o.state == .ready) { Task { await o.perform(c) } }
                return
            }
            guard let r = runner else { return }
            if r.active {
                Task { await r.perform(c) }
            } else if c == .resume, r.state == .ready {
                // Start pressed on the Watch (or the other app's mirror) before the belt first started.
                Task { await r.perform(c) }
            }
        case .hello:
            link.send(.library(workouts))
        case let .chooseWorkout(name):
            // From the Watch: open it here, ready to start, unless a workout is already under way somewhere.
            guard !localActive, remote == nil || remote?.state == "done", outdoor == nil || outdoor?.state == .done else { return }
            closeOutside()
            if runner != nil { back() }
            if runner == nil, let w = workouts.first(where: { $0.name == name }) { choose(w) }
        case let .healthSession(s):
            recordPlan(s)
            keep(s)
            onRemoteSession?(s)
        case let .sync(p):
            takeSync(p)
        case let .holding(pad, strap):
            peerHas = Holding(pad: pad, strap: strap)
        case let .strapReading(bpm):
            hr.peerStrapReading(bpm)
        default:
            break
        }
    }

    private func peerChanged() {
        peerName = link.peerName
        if peerName == nil, remote != nil { remoteGone() }
        if peerName != nil {
            link.send(.holding(pad: holding.pad, strap: holding.strap))
            sendSync()
        } else {
            peerHas = Holding()
        }
    }

    /// The other device's workout finished or it went away: show it no more, and look for the pad again.
    private func remoteGone(keep: Bool = false) {
        if !keep { remote = nil; remoteTrace = []; if outdoor == nil { onLiveStatus?(nil) } }
        if outdoor == nil { pad.release(false) }  // it's of no use outside
    }

    /// Close the finished mirror screen.
    func dismissRemote() {
        if remote != nil { onLiveStatus?(nil) }
        remote = nil
        remoteTrace = []
    }

    /// A button on the mirror screen: carried out by the device running the workout.
    func sendCommand(_ c: LiveCommand) { link.send(.command(c)) }

    /// Ask the other device to let go of the pad, and look for it here.
    func takePad() {
        link.send(.releasePad(device: link.deviceName))
        pad.release(false)
    }

    // MARK: - Workouts

    /// First launch: copy the starter workouts into the workouts folder, where they can be edited.
    private func seedWorkouts() {
        let fm = FileManager.default
        try? fm.createDirectory(at: workoutsDir, withIntermediateDirectories: true)
        let existing = (try? fm.contentsOfDirectory(atPath: workoutsDir.path)) ?? []
        // Starter files nobody has edited move to the version that goes by your threshold speed.
        for (name, text) in BuiltinWorkouts.outdated where existing.contains(name) {
            let url = workoutsDir.appendingPathComponent(name)
            if let now = try? String(contentsOf: url, encoding: .utf8), now == text,
               let new = BuiltinWorkouts.files.first(where: { $0.name == name }) {
                try? new.text.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        guard !existing.contains(where: { $0.hasSuffix(".txt") || $0.hasSuffix(".zwo") }) else { return }
        for (name, text) in BuiltinWorkouts.files {
            try? text.write(to: workoutsDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    func reload() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: workoutsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["txt", "zwo"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        library = files.map { url in
            do {
                var w = try loadWorkout(url, thresholdKmh: thresholdKmh)
                if w.thresholdKmh == nil, thresholdKnown { w.thresholdKmh = thresholdKmh }
                return LibraryItem(url: url, workout: w, error: nil)
            }
            catch { return LibraryItem(url: url, workout: nil, error: error.localizedDescription) }
        }
        onLibrary?(workouts)
    }

    /// Reload pressed: files added, changed or deleted by hand go to the other device now, not at the next change.
    func reloadAndShare() {
        reload()
        sendSync()
    }

    private func makeRunner(_ w: Workout) -> WorkoutRunner {
        dismissRemote()
        let r = WorkoutRunner(workout: w, pad: pad, hr: hr, link: link, cues: CuePlayer.shared, outDir: baseDir)
        r.stepOff = pauseOnStepOff ? .init() : nil
        r.onSession = { [weak self] s in await self?.finished(s) }
        r.onStatus = { [weak self] s in self?.onLiveStatus?(s) }
        if !pad.connected, peerName != nil { takePad() } else { pad.release(false) }
        pad.lookNow()
        return r
    }

    /// A workout run here is over: ticks off the plan, keeps it and saves it to Apple Health. Returns a note to show.
    private func finished(_ s: HealthSession) async -> String? {
        recordPlan(s)
        keep(s)
        return await saveSession?(s)
    }

    func choose(_ w: Workout) {
        chosen = w
        let r = makeRunner(w)
        // However a plan session is started, here or from the Watch.
        if let p = plan, let s = p.session(named: w.name), let zones = hrZones {
            r.zoneMatcher = p.matcher(for: s, zones: zones, maxHR: maxHR)
            r.setZoneMatching(p.usesZoneMatcher(s.kind))
            r.zoneGoalOption = p.zoneGoal(for: s, zones: zones)
            r.setZoneGoal(p.usesZoneGoal(s.kind))
        }
        runner = r
    }

    // MARK: - Outside

    /// Opens a workout to run outside, ready to start. The treadmill plays no part: it's let go of until the run is closed.
    func startOutside(_ w: Workout) {
        guard canRunOutside, !localActive, outdoor == nil else { return }
        if runner != nil { back() }
        guard runner == nil else { return }
        if pad.connected, pad.data.moving {
            // Letting go of it now would leave it running with no way to stop it from here.
            notice = "The belt is still running. Stop it first."
            return
        }
        dismissRemote()
        if !stoppingBelt { pad.release(true) }  // else once that's done
        let o = OutdoorRunner(workout: w, device: link.deviceName, hr: hr, link: link, cues: CuePlayer.shared, outDir: baseDir)
        o.onSession = { [weak self] s in await self?.finished(s) }
        o.onStatus = { [weak self] s in self?.onLiveStatus?(s) }
        outdoor = o
        onOutside?(o)
        Task { [weak self, weak o] in
            if let kg = await self?.bodyMassKg?() { o?.weightKg = kg }
        }
    }

    /// Closes a run outside that hasn't started or has finished.
    func closeOutside() {
        guard let o = outdoor, !o.active else { return }
        link.send(.controller(device: link.deviceName, sessionID: nil))
        onOutside?(nil)
        outdoor = nil
        onLiveStatus?(nil)
        pad.release(false)
        reload()
    }

    /// A run the Watch did by itself, handed over when it was back in reach. The Watch has already saved it to
    /// Apple Health. The same one can come twice. False if it couldn't be kept, so it's to be tried again.
    func takeFromWatch(_ s: HealthSession) -> Bool {
        guard keep(s) else { return false }
        recordPlan(s)
        Task { _ = await saveSession?(s) }  // only notes that Apple Health has it
        return true
    }

    var testsDir: URL { baseDir.appendingPathComponent("Fitness tests") }
    /// The last test as it was saved; `latestTest` is it worked out again with your known max heart rate.
    private var savedLatestTest: FitnessTest.Result?

    private static func adjusted(_ r: FitnessTest.Result?, knownMaxHR: Int, restingHR: Int) -> FitnessTest.Result? {
        guard let r else { return nil }
        let known = (100...240).contains(knownMaxHR) ? knownMaxHR : nil
        if known == nil, r.maxHRKnown != true, r.restingHR == (restingHR > 0 ? restingHR : nil) { return r }
        if known == r.maxHR, r.maxHRKnown == true, r.restingHR == (restingHR > 0 ? restingHR : nil) { return r }
        return FitnessTest.reanalysed(r, knownMaxHR: known, restingHR: restingHR > 0 ? restingHR : nil)
    }

    private func refreshLatestTest() {
        latestTest = Self.adjusted(savedLatestTest, knownMaxHR: knownMaxHR, restingHR: restingHR)
        reload()  // the threshold may have moved
    }

    /// Opens a free walk, ready to start: + and − set the speed as you go.
    func startFreeWalk() { choose(freeWalkWorkout) }

    private var freeWalkWorkout: Workout {
        var goal = Workout.FreeGoal.none
        if freeGoal == .time { goal = .seconds(freeMinutes * 60) }
        if freeGoal == .distance { goal = .metres(Int((freeKm * 1000).rounded())) }
        var w = Workout.freeWalk(startKmh: freeStartKmh, goal: goal)
        w.thresholdKmh = thresholdKmh
        return w
    }
    enum FreeGoalKind: String, CaseIterable, Identifiable { case none = "No goal", time = "Time", distance = "Distance"; var id: String { rawValue } }
    @Published var freeGoal = FreeGoalKind(rawValue: UserDefaults.standard.string(forKey: "freeGoal") ?? "") ?? .none {
        didSet { UserDefaults.standard.set(freeGoal.rawValue, forKey: "freeGoal") }
    }
    @Published var freeMinutes = UserDefaults.standard.object(forKey: "freeMinutes") as? Int ?? 30 {
        didSet { UserDefaults.standard.set(freeMinutes, forKey: "freeMinutes") }
    }
    @Published var freeKm = UserDefaults.standard.object(forKey: "freeKm") as? Double ?? 3 {
        didSet { UserDefaults.standard.set(freeKm, forKey: "freeKm") }
    }
    @Published var freeStartKmh = UserDefaults.standard.object(forKey: "freeStartKmh") as? Double ?? 4 {
        didSet { UserDefaults.standard.set(freeStartKmh, forKey: "freeStartKmh") }
    }

    func startFitnessTest(mode: FitnessTest.Mode) {
        var w = FitnessTest.protocolWorkout(maxKmh: pad.topSpeedKmh)
        w.name = "Fitness test (\(mode == .maximal ? "full" : "gentle"))"
        w.thresholdKmh = thresholdKnown ? thresholdKmh : nil
        let r = makeRunner(w)
        r.test = .init(mode: mode, age: age, restingHR: restingHR > 0 ? restingHR : nil, knownMaxHR: knownMax)
        r.onTestResult = { [weak self] result in self?.saveTest(result) }
        runner = r
    }

    // MARK: - Heart-rate mode

    /// Fastest speed heart-rate mode may set.
    @Published var hrModeTopKmh: Double = {
        let v = UserDefaults.standard.double(forKey: "hrModeTopKmh"); return v > 0 ? v : 8.0
    }() { didSet { UserDefaults.standard.set(hrModeTopKmh, forKey: "hrModeTopKmh") } }
    @Published var hrModeMinutes: Int = {
        let v = UserDefaults.standard.integer(forKey: "hrModeMinutes"); return v > 0 ? v : 30
    }() { didSet { UserDefaults.standard.set(hrModeMinutes, forKey: "hrModeMinutes") } }
    @Published var hrModeZone: Int = UserDefaults.standard.object(forKey: "hrModeZone") as? Int ?? 1 {
        didSet { UserDefaults.standard.set(hrModeZone, forKey: "hrModeZone") }
    }

    /// Max heart rate: the one you entered, else measured or predicted in the last fitness test,
    /// else from age. Nil without any of them.
    var maxHR: Int? {
        if let k = knownMax { return k }
        if let t = latestTest { return t.maxHR }
        return (10...100).contains(age) ? Int(FitnessTest.predictedMaxHR(age: age).rounded()) : nil
    }

    /// Heart-rate zones from the last fitness test, else from age (and resting heart rate, if set).
    var hrZones: [FitnessTest.Zone]? {
        if let z = latestTest?.hrZones, z.count == 5 { return z }
        return maxHR.map { FitnessTest.heartRateZones(maxHR: Double($0), restingHR: restingHR > 0 ? restingHR : nil) }
    }

    /// Opens a heart-rate mode workout, ready to start: the belt speed follows heart rate to hold the zone.
    func startHeartRateMode() {
        guard let zones = hrZones, zones.indices.contains(hrModeZone) else { return }
        let zone = zones[hrModeZone]
        let top = min(hrModeTopKmh, pad.topSpeedKmh)
        let start = min(HeartRateWorkout.startSpeed(zoneIndex: hrModeZone, zone: zone, test: latestTest, maxKmh: top), top)
        var w = HeartRateWorkout.make(zoneIndex: hrModeZone, zone: zone, minutes: hrModeMinutes, startKmh: start, maxKmh: top)
        w.thresholdKmh = thresholdKnown ? thresholdKmh : nil
        let r = makeRunner(w)
        r.heartRateMode = .init(control: .init(low: zone.low, high: zone.high, minKmh: max(pad.minSpeedKmh, 2.0),
                                               maxKmh: top, maxHR: maxHR),
                                zoneName: "Z\(hrModeZone + 1)")
        runner = r
    }

    private func saveTest(_ r: FitnessTest.Result) {
        savedLatestTest = r
        refreshLatestTest()
        if var p = plan, p.record(test: r) != nil { savePlan(p) }
        writeTest(r)
        sendSync()
    }

    private func writeTest(_ r: FitnessTest.Result) {
        try? FileManager.default.createDirectory(at: testsDir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmm"
        try? FitnessTest.encoder.encode(r).write(to: testsDir.appendingPathComponent("\(f.string(from: r.date)).json"))
    }

    func loadTests() -> [FitnessTest.Result] {
        let files = (try? FileManager.default.contentsOfDirectory(at: testsDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? FitnessTest.decoder.decode(FitnessTest.Result.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    // MARK: - Sharing with the other device (see `Sync`)

    private var settingsSync: AnyCancellable?
    private var takingSync = false

    private var settingValues: [String: Double] {
        ["age": Double(age), "restingHR": Double(restingHR), "knownMaxHR": Double(knownMaxHR), "manualThresholdKmh": manualThresholdKmh,
         "thresholdFromTest": thresholdFromTest ? 1 : 0, "pauseOnStepOff": pauseOnStepOff ? 1 : 0,
         "hrModeTopKmh": hrModeTopKmh, "hrModeMinutes": Double(hrModeMinutes), "hrModeZone": Double(hrModeZone), "topSpeedKmh": topSpeedKmh]
    }

    private func apply(_ key: String, _ v: Double) {
        guard v.isFinite, (0...1000).contains(v) else { return }
        switch key {
        case "age": age = Int(v)
        case "restingHR": restingHR = Int(v)
        case "knownMaxHR": knownMaxHR = Int(v)
        case "manualThresholdKmh": manualThresholdKmh = min(v, 20)
        case "thresholdFromTest": thresholdFromTest = v != 0
        case "pauseOnStepOff": pauseOnStepOff = v != 0
        case "hrModeTopKmh": hrModeTopKmh = min(max(v, 3), Self.topSpeedRange.upperBound)
        case "topSpeedKmh": topSpeedKmh = min(max(v, Self.topSpeedRange.lowerBound), Self.topSpeedRange.upperBound)
        case "hrModeMinutes": hrModeMinutes = min(max(Int(v), 5), 120)
        case "hrModeZone": hrModeZone = min(Int(v), 4)
        default: break
        }
    }

    private func stored<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func store<T: Encodable>(_ v: T, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: key) }

    private var settingStamps: [String: SyncPacket.Setting] {
        get { stored("syncSettings") ?? [:] }
        set { store(newValue, "syncSettings") }
    }

    /// Notes when each setting changed, and shares it.
    private func stampSettings() {
        var stamps = settingStamps
        // The first time, what's there has no date: a real change on either device beats it.
        let first = stamps.isEmpty
        var changed = false
        for (k, v) in settingValues where stamps[k]?.value != v {
            stamps[k] = .init(value: v, at: first ? .distantPast : Date())
            changed = true
        }
        guard changed else { return }
        settingStamps = stamps
        if !takingSync { sendSync() }
    }

    /// The workout files here, and the ones deleted since they were last seen.
    private func trackFiles() -> [String: SyncPacket.File] {
        let fm = FileManager.default
        var folder: [String: SyncPacket.File] = [:]
        for u in (try? fm.contentsOfDirectory(at: workoutsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where ["txt", "zwo"].contains(u.pathExtension.lowercased()) {
            guard let text = try? String(contentsOf: u, encoding: .utf8), text.count < 200_000 else { continue }
            let at = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            folder[u.lastPathComponent] = .init(text: text, at: at)
        }
        let known: [String: SyncPacket.File] = stored("syncFiles") ?? [:]
        let now = Sync.track(known, folder: folder)
        if now != known { store(now, "syncFiles") }
        return now
    }

    private func sendSync() {
        guard peerName != nil, !takingSync else { return }
        stampSettings()
        var p = SyncPacket()
        p.settings = settingStamps
        p.tests = loadTests()
        if plan != nil || UserDefaults.standard.object(forKey: "planChanged") != nil {
            p.plan = .init(plan: plan, at: UserDefaults.standard.object(forKey: "planChanged") as? Date ?? plan?.created ?? .distantPast)
        }
        p.files = trackFiles()
        p.history = history.all
        link.send(.sync(p))
    }

    private func takeSync(_ p: SyncPacket) {
        takingSync = true
        defer { takingSync = false }
        stampSettings()
        var stamps = settingStamps
        for (k, s) in Sync.newer(p.settings, than: stamps) where settingValues[k] != nil {
            apply(k, s.value)
            stamps[k] = .init(value: settingValues[k] ?? s.value, at: s.at)
        }
        settingStamps = stamps

        let files = trackFiles()
        let newer = Sync.newer(p.files, than: files)
        if !newer.isEmpty {
            for (name, f) in newer {
                let url = workoutsDir.appendingPathComponent(name)
                if let t = f.text { try? t.write(to: url, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: url) }
            }
            store(files.merging(newer) { _, n in n }, "syncFiles")
            reload()
        }

        let tests = Sync.missing(p.tests, from: loadTests())
        if !tests.isEmpty {
            tests.forEach(writeTest)
            savedLatestTest = loadTests().first
            refreshLatestTest()
        }

        let mine = plan == nil && UserDefaults.standard.object(forKey: "planChanged") == nil ? nil
            : SyncPacket.Plan(plan: plan, at: UserDefaults.standard.object(forKey: "planChanged") as? Date ?? plan?.created ?? .distantPast)
        if let m = Sync.merge(mine, p.plan), m.plan != plan { savePlan(m.plan, at: m.at, share: false) }
        history.add(p.history)
    }

    // MARK: - Finished workouts

    /// Every finished workout, one JSON file each, whichever app ran it. On the iPhone the Health importer
    /// also saves from here anything that didn't make it into Apple Health first time.
    var sessionsDir: URL { Self.sessionsDir(in: baseDir) }
    static func sessionsDir(in base: URL) -> URL { base.appendingPathComponent("Sessions") }

    @discardableResult
    private func keep(_ s: HealthSession) -> Bool {
        do {
            try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
            try HealthSession.encoder.encode(s).write(to: sessionsDir.appendingPathComponent(s.fileName), options: .atomic)
            history?.refresh()
            return true
        } catch {
            notice = "Couldn't save \(s.name): \(error.localizedDescription)"
            return false
        }
    }

    private var recovered: [HealthSession] = []

    /// The workout a crash cut short in the last few minutes: the belt, and the Watch's workout, may still be going.
    var cutShort: UUID?
    /// It was a run outside, so there's no belt to stop.
    private var cutShortOutside = false

    /// The app closed in the middle of a workout (a crash, a flat battery): save what was recorded.
    private func recoverRecording() {
        recover(OutdoorRunner.journalURL(in: baseDir), outside: true)
        recover(WorkoutRunner.journalURL(in: baseDir), outside: false)  // last: if both were cut short, there's a belt to stop
    }

    private func recover(_ url: URL, outside: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if var r = SessionJournal.recover(url) {
            r.activity.outdoor = outside
            guard (try? Fit.save(r.activity, to: baseDir, name: r.name)) != nil else { return }  // try again next time
            if r.activity.timerSeconds ?? 0 >= WorkoutRunner.minSessionSeconds {
                let s = HealthSession(activity: r.activity, name: r.name, id: r.id)
                guard keep(s) else { return }
                recovered.append(s)
                recordPlan(s)
            }
            if let last = r.activity.samples.last, Date().timeIntervalSince(last.time) < 600 { cutShort = r.id; cutShortOutside = outside }
            notice = "The app closed during \(r.name). The \(formatDuration(r.activity.timerSeconds ?? 0)) up to then is saved."
        }
        try? FileManager.default.removeItem(at: url)
    }

    private func handOverRecovered() async {
        guard let saveSession else { return }
        let all = recovered
        recovered = []
        for s in all { _ = await saveSession(s) }
    }

    /// The app is about to be closed: stop the belt and keep the recording.
    func shutdown() async {
        if let o = outdoor { await o.shutdown() } else if let r = runner { await r.shutdown() } else if pad.connected, pad.data.moving { try? await pad.pause() }
    }

    /// `stopBeltAfterCrash` is still at it.
    private var stoppingBelt = false

    /// The app was opened again after a crash mid-workout: stop the belt as soon as the pad is back, for up to
    /// two minutes, unless the other device has it or a workout is started here.
    func stopBeltAfterCrash() {
        guard !localActive, outdoor == nil, !cutShortOutside, !stoppingBelt else { return }
        stoppingBelt = true
        pad.pauseOnLink = true
        pad.lookNow()
        Task {
            let limit = Date().addingTimeInterval(120)
            while Date() < limit, !pad.held, !beltCheck, runner?.active != true {
                if pad.connected {
                    if (try? await pad.pause()) != nil {
                        notice = (notice.map { $0 + " " } ?? "") + "The belt was stopped."
                        break
                    }
                }
                try? await Task.sleep(for: .seconds(0.5))
            }
            if runner?.active != true { pad.pauseOnLink = false }  // a running one sees to it itself
            stoppingBelt = false
            if outdoor != nil { pad.release(true) }  // a run outside was opened meanwhile
        }
    }

    /// The belt is moving with no workout open here (after a crash, or started from the remote).
    func stopBelt() async {
        do { try await pad.pause() } catch { notice = "The belt didn't stop: \(error.localizedDescription). Use \(pad.ownStop)." }
    }

    // MARK: - Training plan

    var planURL: URL { baseDir.appendingPathComponent("Training plan.json") }

    private func loadPlan() -> TrainingPlan? {
        guard let d = try? Data(contentsOf: planURL) else { return nil }
        return try? TrainingPlan.decoder.decode(TrainingPlan.self, from: d)
    }

    private func savePlan(_ p: TrainingPlan?, at: Date = Date(), share: Bool = true) {
        plan = p
        if let p {
            try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
            try? TrainingPlan.encoder.encode(p).write(to: planURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: planURL)
        }
        UserDefaults.standard.set(at, forKey: "planChanged")
        onLibrary?(workouts)
        if share { sendSync() }
    }

    /// A plan from the latest fitness test, not saved: for the preview, and for `createPlan`.
    func draftPlan(weeks: Int, sessionsPerWeek: Int, start: Date) throws -> TrainingPlan {
        guard let t = latestTest else { throw TrainingPlan.PlanError.noThreshold }
        return try TrainingPlan(test: t, weeks: weeks, sessionsPerWeek: sessionsPerWeek, start: start, maxKmh: pad.topSpeedKmh)
    }

    /// Builds a plan from the latest fitness test. Replaces any plan there was.
    func createPlan(weeks: Int, sessionsPerWeek: Int, start: Date) throws {
        savePlan(try draftPlan(weeks: weeks, sessionsPerWeek: sessionsPerWeek, start: start))
    }

    /// Moves the plan so its next session is on `date`.
    func reschedulePlan(nextTo date: Date) {
        guard var p = plan else { return }
        p.reschedule(nextTo: date)
        savePlan(p)
    }

    func deletePlan() { savePlan(nil) }

    /// A finished plan workout (here, or sent over from the other device) ticks off its session.
    private func recordPlan(_ s: HealthSession) {
        guard var p = plan, p.record(s) != nil else { return }
        savePlan(p)
    }

    /// Whether this type of session starts with the zone matcher on.
    func setPlanMatcher(_ k: TrainingPlan.Kind, _ on: Bool) {
        guard var p = plan else { return }
        p.setZoneMatcher(k, on)
        savePlan(p)
    }

    /// Whether this type of session starts as time in zone.
    func setPlanZoneGoal(_ k: TrainingPlan.Kind, _ on: Bool) {
        guard var p = plan else { return }
        p.setZoneGoal(k, on)
        savePlan(p)
    }

    func markPlan(_ id: String, _ outcome: TrainingPlan.Outcome?) {
        guard var p = plan else { return }
        if let outcome { p.mark(id, outcome) } else { p.unmark(id) }
        savePlan(p)
    }

    /// Opens a plan session, ready to start. The retest is the fitness test itself.
    func startPlanSession(_ s: TrainingPlan.Session) {
        guard runner == nil, outdoor == nil, !localActive else { return }
        if s.kind == .retest { startFitnessTest(mode: plan?.testMode ?? latestTest?.mode ?? .submaximal) } else { choose(s.workout) }
    }

    func back() {
        guard let r = runner, [.ready, .done, .error].contains(r.state) else { return }
        // Never throw away a recording: ending it saves it, and shows the finished screen.
        if r.active { Task { await r.end() }; return }
        link.send(.controller(device: link.deviceName, sessionID: nil))
        pad.onData = nil
        pad.onDisconnect = nil
        runner = nil
        chosen = nil
        onLiveStatus?(nil)
        reload()
    }

    #if os(macOS)
    func openWorkoutsFolder() { NSWorkspace.shared.open(workoutsDir) }
    func openFitFolder() { NSWorkspace.shared.open(baseDir) }
    #endif
}
