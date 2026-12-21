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
    let pad = PadClient()
    let hr = HeartRateMonitor()
    let link: SessionLink

    @Published var library: [LibraryItem] = []
    @Published var runner: WorkoutRunner?
    /// A workout running on the other device.
    @Published private(set) var remote: LiveStatus?
    @Published private(set) var remoteTrace: [(t: Double, speed: Double, hr: Int?)] = []
    @Published private(set) var peerName: String?
    @Published var thresholdKmh: Double {
        didSet { UserDefaults.standard.set(thresholdKmh, forKey: "zwoThresholdKmh"); reload() }
    }
    @Published var age: Int { didSet { UserDefaults.standard.set(age, forKey: "age") } }
    @Published var restingHR: Int { didSet { UserDefaults.standard.set(restingHR, forKey: "restingHR"); refreshLatestTest() } }
    /// A max heart rate you know (from a race or a hard effort); 0 when not set. It overrides the
    /// fitness test's peak and the age formula everywhere.
    @Published var knownMaxHR: Int { didSet { UserDefaults.standard.set(knownMaxHR, forKey: "knownMaxHR"); refreshLatestTest() } }
    var knownMax: Int? { (100...240).contains(knownMaxHR) ? knownMaxHR : nil }
    /// Personal threshold speed from a fitness test; when set, every workout's zones use it.
    @Published var personalThresholdKmh: Double? {
        didSet { UserDefaults.standard.set(personalThresholdKmh ?? 0, forKey: "personalThresholdKmh"); reload() }
    }
    @Published var latestTest: FitnessTest.Result?
    /// The training plan built from a fitness test, with what's been done so far.
    @Published private(set) var plan: TrainingPlan?
    @Published var hrName: String {
        didSet { UserDefaults.standard.set(hrName, forKey: "hrName"); hr.preferredName = hrName }
    }

    /// Saves a finished session to Apple Health, or hands it over. Returns a note for the run screen.
    /// Set by each app (the iPhone saves directly; the Mac sends it to the iPhone).
    var saveSession: ((HealthSession) async -> String?)?
    /// Called with the workout list whenever it's loaded (the iPhone app hands it to the Watch).
    var onLibrary: (([Workout]) -> Void)? { didSet { onLibrary?(workouts) } }
    /// The library, with the plan's next session first (so the Watch can start it too).
    var workouts: [Workout] {
        let next = plan?.next.flatMap { $0.kind == .retest ? nil : $0.workout }
        return (next.map { [$0] } ?? []) + library.compactMap(\.workout)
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
        let t = UserDefaults.standard.double(forKey: "zwoThresholdKmh")
        thresholdKmh = t > 0 ? t : 6.0
        hrName = UserDefaults.standard.string(forKey: "hrName") ?? ""
        age = UserDefaults.standard.integer(forKey: "age")
        restingHR = UserDefaults.standard.integer(forKey: "restingHR")
        knownMaxHR = UserDefaults.standard.integer(forKey: "knownMaxHR")
        let p = UserDefaults.standard.double(forKey: "personalThresholdKmh")
        personalThresholdKmh = p > 0 ? p : nil
        savedLatestTest = loadTests().first
        latestTest = Self.adjusted(savedLatestTest, knownMaxHR: knownMaxHR, restingHR: restingHR)
        plan = loadPlan()
        hr.preferredName = hrName
        link.onMessage = { [weak self] m in self?.handle(m) }
        link.onPeerChange = { [weak self] in self?.peerChanged() }
        peerName = link.peerName
        seedWorkouts()
        reload()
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
    /// workout at launch; WALKINGPAD_DEMO_START=1 also starts it.
    private func startDemoIfAsked() {
        let env = ProcessInfo.processInfo.environment
        guard pad.simulated, let name = env["WALKINGPAD_DEMO"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let w = self.workouts.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) else { return }
                self.choose(w)
                if env["WALKINGPAD_DEMO_START"] == "1", let r = self.runner { Task { await r.start() } }
            }
        }
    }

    /// True while a workout runs here (the belt has been started and it hasn't finished).
    var localActive: Bool { runner?.active ?? false }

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
            if !localActive { pad.release(true, for: 120) }
        case let .status(s):
            guard !localActive else { return }
            pad.release(true)
            if remote?.sessionID != s.sessionID { remoteTrace = [] }
            if s.state == "running" { remoteTrace.append((s.clock, s.speedKmh, s.heartRate)) }
            remote = s
            remoteSeen = Date()
            if s.state != "ready" { onLiveStatus?(s) }
            if s.state == "done" { remoteGone(keep: true) }
        case let .command(c):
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
            guard !localActive, remote == nil || remote?.state == "done" else { return }
            if runner != nil { back() }
            if runner == nil, let w = workouts.first(where: { $0.name == name }) { choose(w) }
        case let .healthSession(s):
            recordPlan(s)
            onRemoteSession?(s)
        default:
            break
        }
    }

    private func peerChanged() {
        peerName = link.peerName
        if peerName == nil, remote != nil { remoteGone() }
    }

    /// The other device's workout finished or it went away: show it no more, and look for the pad again.
    private func remoteGone(keep: Bool = false) {
        if !keep { remote = nil; remoteTrace = []; onLiveStatus?(nil) }
        pad.release(false)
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
                if w.thresholdKmh == nil, let p = personalThresholdKmh { w.thresholdKmh = p }
                return LibraryItem(url: url, workout: w, error: nil)
            }
            catch { return LibraryItem(url: url, workout: nil, error: error.localizedDescription) }
        }
        onLibrary?(workouts)
    }

    private func makeRunner(_ w: Workout) -> WorkoutRunner {
        dismissRemote()
        let r = WorkoutRunner(workout: w, pad: pad, hr: hr, link: link, outDir: baseDir)
        r.onSession = { [weak self] s in
            self?.recordPlan(s)
            return await self?.saveSession?(s)
        }
        r.onStatus = { [weak self] s in self?.onLiveStatus?(s) }
        if !pad.connected, peerName != nil { takePad() } else { pad.release(false) }
        pad.lookNow()
        return r
    }

    func choose(_ w: Workout) {
        runner = makeRunner(w)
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
    }

    func startFitnessTest(mode: FitnessTest.Mode) {
        var w = FitnessTest.protocolWorkout(maxKmh: pad.maxSpeedKmh)
        w.thresholdKmh = personalThresholdKmh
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
        let top = min(hrModeTopKmh, pad.maxSpeedKmh)
        let start = min(HeartRateWorkout.startSpeed(zoneIndex: hrModeZone, zone: zone, test: latestTest), top)
        var w = HeartRateWorkout.make(zoneIndex: hrModeZone, zone: zone, minutes: hrModeMinutes, startKmh: start, maxKmh: top)
        w.thresholdKmh = personalThresholdKmh
        let r = makeRunner(w)
        r.heartRateMode = .init(control: .init(low: zone.low, high: zone.high, minKmh: max(pad.minSpeedKmh, 2.0),
                                               maxKmh: top, maxHR: maxHR),
                                zoneName: "Z\(hrModeZone + 1)")
        runner = r
    }

    private func saveTest(_ r: FitnessTest.Result) {
        savedLatestTest = r
        latestTest = r
        if var p = plan, p.record(test: r) != nil { savePlan(p) }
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

    /// Use a test's threshold speed for every workout's zones (and for .zwo 100%).
    func applyZones(from r: FitnessTest.Result) {
        guard let t = r.thresholdKmh else { return }
        personalThresholdKmh = t
        thresholdKmh = t
    }

    // MARK: - Training plan

    var planURL: URL { baseDir.appendingPathComponent("Training plan.json") }

    private func loadPlan() -> TrainingPlan? {
        guard let d = try? Data(contentsOf: planURL) else { return nil }
        return try? TrainingPlan.decoder.decode(TrainingPlan.self, from: d)
    }

    private func savePlan(_ p: TrainingPlan?) {
        plan = p
        if let p {
            try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
            try? TrainingPlan.encoder.encode(p).write(to: planURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: planURL)
        }
        onLibrary?(workouts)
    }

    /// Builds a plan from the latest fitness test. Replaces any plan there was.
    func createPlan(weeks: Int, sessionsPerWeek: Int, start: Date) throws {
        guard let t = latestTest else { throw TrainingPlan.PlanError.noThreshold }
        savePlan(try TrainingPlan(test: t, weeks: weeks, sessionsPerWeek: sessionsPerWeek, start: start))
    }

    func deletePlan() { savePlan(nil) }

    /// A finished plan workout (here, or sent over from the other device) ticks off its session.
    private func recordPlan(_ s: HealthSession) {
        guard var p = plan, p.record(s) != nil else { return }
        savePlan(p)
    }

    func markPlan(_ id: String, _ outcome: TrainingPlan.Outcome?) {
        guard var p = plan else { return }
        if let outcome { p.mark(id, outcome) } else { p.unmark(id) }
        savePlan(p)
    }

    /// Opens a plan session, ready to start. The retest is the fitness test itself.
    func startPlanSession(_ s: TrainingPlan.Session) {
        guard runner == nil, !localActive else { return }
        if s.kind == .retest { startFitnessTest(mode: .submaximal) } else { choose(s.workout) }
    }

    func back() {
        guard let r = runner, [.ready, .done, .error].contains(r.state) else { return }
        if r.state != .done, r.active || r.state == .error { link.send(.workoutEnded(sessionID: r.sessionID)) }
        link.send(.controller(device: link.deviceName, sessionID: nil))
        pad.onData = nil
        pad.onDisconnect = nil
        runner = nil
        onLiveStatus?(nil)
        reload()
    }

    #if os(macOS)
    func openWorkoutsFolder() { NSWorkspace.shared.open(workoutsDir) }
    func openFitFolder() { NSWorkspace.shared.open(baseDir) }
    #endif
}
