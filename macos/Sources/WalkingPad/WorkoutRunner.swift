import Foundation
import PadKit

/// Runs a workout on the pad: sets the belt speed for each step, records the session, writes a FIT file.
///
/// The workout clock only runs while the belt moves. If the belt stops (remote pause, or anything else)
/// the workout pauses too, and the app never restarts the belt on its own. The remote's +/- override
/// the speed until the next step or ramp update sets a new target.
@MainActor
final class WorkoutRunner: ObservableObject {
    enum State: String { case ready, starting, running, paused, finishing, done, error }

    let workout: Workout
    let pad: PadClient
    let hr: HeartRateMonitor
    let watch: WatchLink
    let outDir: URL
    /// Shared with the Apple Watch so its Health workout and this session's handoff file match.
    let sessionID = UUID()
    /// The Watch recorded a workout for this session at some point, so it's already in Apple Health.
    private var watchRecorded = false
    private var lastWatchSend = Date.distantPast

    @Published private(set) var state: State = .ready
    @Published private(set) var message = ""
    @Published private(set) var clock: Double = 0  // workout seconds done (moving time)
    @Published private(set) var cadence = 0
    @Published private(set) var savedURL: URL?
    @Published private(set) var trace: [(t: Double, speed: Double, hr: Int?)] = []
    @Published private(set) var healthExported: URL?
    @Published private(set) var testResult: FitnessTest.Result?

    struct TestConfig { let mode: FitnessTest.Mode; let age: Int; let restingHR: Int? }
    /// Set when this run is the fitness test.
    var test: TestConfig?
    var onTestResult: ((FitnessTest.Result) -> Void)?
    private var testStopped = false

    private var commanded: Double?
    private var lastCommandAt = Date.distantPast
    private var lastTick: Date?
    private var busy = false
    private var timer: Timer?
    private var activity: Fit.Activity?
    private var laps: [Fit.Lap] = []
    private var lap: (start: Date, distance: Double, kcal: Int, maxSpeed: Double)?
    private var cadenceEstimator = CadenceEstimator()
    private var stepsAtStart = 0
    private var distanceAtStart = 0
    private var kcalAtStart = 0

    init(workout: Workout, pad: PadClient, hr: HeartRateMonitor, watch: WatchLink, outDir: URL) {
        self.workout = workout.clamped(min: pad.minSpeedKmh, max: pad.maxSpeedKmh)
        self.pad = pad
        self.hr = hr
        self.watch = watch
        self.outDir = outDir
        pad.onData = { [weak self] d in self?.onData(d) }
        pad.onDisconnect = { [weak self] in self?.padLost() }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.tick() } }
        }
    }

    deinit { timer?.invalidate() }

    var stepIndex: Int { workout.locate(clock).0 }
    var stepRemaining: Double {
        let (i, t) = workout.locate(clock)
        return i < workout.steps.count ? Double(workout.steps[i].duration) - t : 0
    }
    var currentStep: Step? { stepIndex < workout.steps.count ? workout.steps[stepIndex] : nil }
    var nextStep: Step? { stepIndex + 1 < workout.steps.count ? workout.steps[stepIndex + 1] : nil }
    var target: Double? { workout.target(at: clock) }
    var distanceM: Int { activity == nil ? 0 : max(0, pad.data.distanceM - distanceAtStart) }
    var steps: Int { activity == nil ? 0 : max(0, pad.data.steps - stepsAtStart) }
    var kcal: Int { activity == nil ? 0 : max(0, pad.data.kcal - kcalAtStart) }

    // MARK: - Data

    private func onData(_ d: TreadmillData) {
        guard var a = activity, state != .done, state != .ready else { return }
        cadence = cadenceEstimator.update(t: Date().timeIntervalSince1970, steps: d.steps, moving: d.moving)
        a.samples.append(Fit.Sample(time: Date(), distanceM: Double(max(0, d.distanceM - distanceAtStart)),
                                    speedKmh: d.speedKmh, cadenceSpm: cadence, heartRate: hr.current))
        activity = a
        if watch.watchRecording(sessionID) { watchRecorded = true }
        if Date().timeIntervalSince(lastWatchSend) >= 1 {
            lastWatchSend = Date()
            watch.pad(.init(sessionID: sessionID, speedKmh: d.speedKmh, distanceM: Double(distanceM),
                            kcal: kcal, steps: steps, at: Date()))
        }
        if let l = lap { lap = (l.start, l.distance, l.kcal, max(l.maxSpeed, d.speedKmh)) }
    }

    private func openLap() {
        lap = (Date(), Double(distanceM), kcal, 0)
    }

    private func closeLap() {
        guard let l = lap else { return }
        laps.append(Fit.Lap(start: l.start, end: Date(), startDistanceM: l.distance, endDistanceM: Double(distanceM),
                            kcal: max(0, kcal - l.kcal), maxSpeedKmh: l.maxSpeed))
        lap = nil
    }

    private func padLost() {
        guard state == .running || state == .starting || state == .paused else { return }
        state = .error
        message = "Lost the pad. Use the remote to stop the belt if it's still running. Reconnecting…"
        // When it reconnects, halt the belt and let the user resume.
        Task {
            if await pad.waitFor(60, { self.pad.connected }) {
                try? await pad.pause()
                state = .paused
                message = "Reconnected. Press Resume to carry on."
            }
        }
    }

    // MARK: - Commands

    func start() async {
        guard !busy, state == .ready || state == .paused else { return }
        busy = true
        defer { busy = false }
        if activity == nil {
            activity = Fit.Activity(start: Date())
            stepsAtStart = pad.data.steps
            distanceAtStart = pad.data.distanceM
            kcalAtStart = pad.data.kcal
            openLap()
            watch.workoutStarted(sessionID: sessionID, name: workout.name, run: workout.meanSpeedKmh >= 7)
        }
        state = .starting
        message = "Belt starting (3-2-1)…"
        do {
            try await pad.start()
            commanded = nil
            lastTick = Date()
            state = .running
            message = ""
            try await applyTarget(force: true)
        } catch {
            state = .paused
            message = "Couldn't start the belt: \(error.localizedDescription)"
        }
    }

    func pause() async {
        guard !busy, state == .running || state == .starting else { return }
        busy = true
        defer { busy = false }
        state = .paused
        message = ""
        do { try await pad.pause() } catch { message = "Pause failed: \(error.localizedDescription). Use the remote." }
    }

    func skip() {
        guard state == .running || state == .paused, let s = currentStep else { return }
        let (_, into) = workout.locate(clock)
        clock += Double(s.duration) - into
        closeLap()
        if stepIndex < workout.steps.count { openLap() }
        lastCommandAt = .distantPast
    }

    var inRamp: Bool { currentStep?.label.hasPrefix("Stage") == true }

    /// Mean heart rate over the last ~10 s.
    private var recentHR: Double? {
        let hrs = trace.suffix(20).compactMap(\.hr)
        return hrs.count >= 10 ? Double(hrs.reduce(0, +)) / Double(hrs.count) : nil
    }

    /// Fitness test: end the ramp now and go to the cool-down.
    func stopTest(reason: String = "Test stopped. Cooling down.") {
        guard test != nil, !testStopped, inRamp,
              let cool = workout.steps.lastIndex(where: { $0.label == "Cool down" }) else { return }
        testStopped = true
        closeLap()
        clock = Double(workout.steps[..<cool].reduce(0) { $0 + $1.duration })
        openLap()
        lastCommandAt = .distantPast
        message = reason
    }

    func end() async {
        guard state != .done, state != .finishing else { return }
        await finish()
    }

    private func applyTarget(force: Bool) async throws {
        guard let t = target, pad.data.moving else { return }  // never let a speed command start the belt
        if let c = commanded, abs(t - c) < 0.1 - 1e-9 { return }
        if !force, Date().timeIntervalSince(lastCommandAt) < 2 { return }
        lastCommandAt = Date()
        commanded = t
        commanded = try await pad.setSpeed(t)
    }

    private func tick() async {
        let now = Date()
        let dt = lastTick.map { now.timeIntervalSince($0) } ?? 0
        lastTick = now
        guard state == .running, !busy else { return }
        if !pad.connected { return }
        if !pad.data.moving {
            state = .paused
            message = "Belt stopped. Press Resume to carry on."
            return
        }
        if let cfg = test, !testStopped, cfg.mode == .submaximal, inRamp,
           let bpm = recentHR, bpm >= FitnessTest.submaxStopFraction * FitnessTest.predictedMaxHR(age: cfg.age) {
            stopTest(reason: "Reached \(Int(bpm)) bpm (85% of your predicted max). Cooling down.")
        }
        let before = stepIndex
        clock += dt
        trace.append((clock, pad.data.speedKmh, hr.current))
        let after = stepIndex
        if after != before {
            closeLap()
            if after < workout.steps.count { openLap() }
        }
        if after >= workout.steps.count {
            await finish()
            return
        }
        busy = true
        defer { busy = false }
        do { try await applyTarget(force: after != before) } catch { message = "Speed command failed: \(error.localizedDescription)" }
    }

    private func finish() async {
        state = .finishing
        message = "Stopping the belt…"
        if pad.connected {
            do { try await pad.pause() } catch { message = "Couldn't pause the belt. Use the remote." }
        }
        save()
        watch.workoutEnded(sessionID: sessionID)
        if let cfg = test {
            let r = FitnessTest.analyse(workout: workout, trace: trace, mode: cfg.mode, age: cfg.age, restingHR: cfg.restingHR)
            testResult = r
            onTestResult?(r)
        }
        if pad.connected { try? await pad.stop() }
        state = .done
        if let u = savedURL { message = "Saved \(u.lastPathComponent)" }
    }

    /// Writes the FIT file (once). Also used when quitting mid-workout.
    @discardableResult
    func save() -> URL? {
        guard var a = activity, savedURL == nil else { return savedURL }
        closeLap()
        a.laps = laps.filter { $0.end.timeIntervalSince($0.start) >= 1 }
        a.kcal = kcal
        a.steps = steps
        a.timerSeconds = clock
        guard !a.samples.isEmpty else { return nil }
        do {
            savedURL = try Fit.save(a, to: outDir, name: workout.name)
            healthExported = exportForHealth(a)
        } catch {
            message = "Couldn't save the FIT file: \(error.localizedDescription)"
        }
        return savedURL
    }

    /// For quitting: pause the belt if it's moving and keep what was recorded.
    func shutdown() async {
        timer?.invalidate()
        if pad.connected, pad.data.moving || pad.starting { try? await pad.pause() }
        if state != .done { save(); watch.workoutEnded(sessionID: sessionID) }
    }
}

extension WorkoutRunner {
    /// iCloud Drive folder that the iPhone app reads to save sessions to Apple Health.
    static var healthHandoffDir: URL? {
        let icloud = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        guard FileManager.default.fileExists(atPath: icloud.path) else { return nil }
        return icloud.appendingPathComponent("Walking pad/Sessions")
    }

    /// Writes the session as JSON to iCloud Drive for the iPhone app. Returns the file, or nil.
    func exportForHealth(_ a: Fit.Activity) -> URL? {
        guard let dir = Self.healthHandoffDir, a.timerSeconds ?? 0 >= 60 else { return nil }
        let session = HealthSession(activity: a, name: workout.name, id: sessionID,
                                    watchRecorded: watchRecorded || watch.watchRecording(sessionID))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd-HHmmss"
            let url = dir.appendingPathComponent("\(f.string(from: a.start)).json")
            try HealthSession.encoder.encode(session).write(to: url)
            return url
        } catch {
            message = "Couldn't write the Apple Health handoff file: \(error.localizedDescription)"
            return nil
        }
    }
}
