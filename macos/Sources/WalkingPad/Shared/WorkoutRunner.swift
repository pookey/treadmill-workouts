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
    let link: SessionLink
    let outDir: URL
    /// Shared with the Apple Watch so its Health workout and this session's Health save match.
    let sessionID = UUID()
    /// The Watch recorded a workout for this session at some point, so it's already in Apple Health.
    private var watchRecorded = false
    private var lastWatchSend = Date.distantPast
    private var lastStatusSend = Date.distantPast

    @Published private(set) var state: State = .ready {
        // Pauses, errors and the finish reach the mirror and the Live Activity straight away.
        didSet { if state != oldValue { sendStatus(force: true) } }
    }
    @Published private(set) var message = ""
    @Published private(set) var clock: Double = 0  // workout seconds done (moving time)
    @Published private(set) var cadence = 0
    @Published private(set) var savedURL: URL?
    @Published private(set) var trace: [(t: Double, speed: Double, hr: Int?)] = []
    /// What happened about Apple Health, e.g. "Saved to Apple Health" or "Sent to iPhone for Apple Health".
    @Published private(set) var healthNote: String?
    /// Saves the finished session to Apple Health (iPhone) or hands it over (Mac). Returns a note to show.
    var onSession: ((HealthSession) async -> String?)?
    @Published private(set) var testResult: FitnessTest.Result?
    /// Each status snapshot this workout sends (about once a second while running), for the iPhone's Live Activity.
    var onStatus: ((LiveStatus) -> Void)?

    struct TestConfig { let mode: FitnessTest.Mode; let age: Int; let restingHR: Int?; var knownMaxHR: Int? = nil }
    /// Set when this run is the fitness test.
    var test: TestConfig?
    var onTestResult: ((FitnessTest.Result) -> Void)?
    private var testStopped = false

    /// Heart-rate mode: the "Heart rate" steps take their speed from the wearer's heart rate.
    struct HeartRateConfig { let control: HeartRateControl.Config; let zoneName: String }
    var heartRateMode: HeartRateConfig?
    @Published private(set) var hrControl: HeartRateControl?
    var inHeartRateStep: Bool { heartRateMode != nil && currentStep?.label == HeartRateWorkout.stepLabel }

    private var cues: CuePlayer { .shared }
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

    init(workout: Workout, pad: PadClient, hr: HeartRateMonitor, link: SessionLink, outDir: URL) {
        self.workout = workout.clamped(min: pad.minSpeedKmh, max: pad.maxSpeedKmh)
        self.pad = pad
        self.hr = hr
        self.link = link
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
    var target: Double? {
        if inHeartRateStep, let c = hrControl { return c.speed }
        return workout.target(at: clock)
    }
    var distanceM: Int { totals?.distanceM ?? (activity == nil ? 0 : max(0, pad.data.distanceM - distanceAtStart)) }
    var steps: Int { totals?.steps ?? (activity == nil ? 0 : max(0, pad.data.steps - stepsAtStart)) }
    var kcal: Int { totals?.kcal ?? (activity == nil ? 0 : max(0, pad.data.kcal - kcalAtStart)) }
    /// Frozen at the end, because stopping the pad resets its counters.
    private var totals: (distanceM: Int, steps: Int, kcal: Int)?
    /// While the End & Save question is open, the workout doesn't move on to the next step.
    var holdClock = false
    /// The workout has begun (the belt was started at least once) and hasn't finished.
    var active: Bool { activity != nil && state != .done }

    /// For the other app's mirror screen.
    var liveStatus: LiveStatus {
        LiveStatus(sessionID: sessionID, device: link.deviceName, workout: workout, isTest: test != nil,
                   state: state.rawValue, message: message, clock: clock, speedKmh: pad.data.speedKmh,
                   distanceM: distanceM, steps: steps, kcal: kcal, cadence: cadence, heartRate: hr.current)
    }

    /// Also sent before the belt first starts, so the Watch can show the workout and a Start button.
    private func sendStatus(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastStatusSend) >= 1 else { return }
        lastStatusSend = Date()
        let s = liveStatus
        link.send(.status(s))
        if activity != nil { onStatus?(s) }
    }

    /// A button pressed on the other app's mirror screen.
    func perform(_ c: LiveCommand) async {
        switch c {
        case .pause: await pause()
        case .resume: await start()
        case .skip: skip()
        case .stopTest: stopTest()
        case .end: await end()
        }
        sendStatus(force: true)
    }

    // MARK: - Data

    private func onData(_ d: TreadmillData) {
        guard var a = activity, state != .done, state != .ready else { return }
        cadence = cadenceEstimator.update(t: Date().timeIntervalSince1970, steps: d.steps, moving: d.moving)
        a.samples.append(Fit.Sample(time: Date(), distanceM: Double(max(0, d.distanceM - distanceAtStart)),
                                    speedKmh: d.speedKmh, cadenceSpm: cadence, heartRate: hr.current))
        activity = a
        if link.watchRecording(sessionID) { watchRecorded = true }
        if Date().timeIntervalSince(lastWatchSend) >= 1 {
            lastWatchSend = Date()
            link.send(.pad(.init(sessionID: sessionID, speedKmh: d.speedKmh, distanceM: Double(distanceM),
                                 kcal: kcal, steps: steps, at: Date())))
        }
        if let l = lap { lap = (l.start, l.distance, l.kcal, max(l.maxSpeed, d.speedKmh)) }
        // In the background (iPhone) timers stall, but pad notifications still arrive about once a second.
        if let t = lastTick, Date().timeIntervalSince(t) > 1.5 { _ = Task { await tick() } }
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
            link.send(.controller(device: link.deviceName, sessionID: sessionID))
            link.send(.workoutStarted(sessionID: sessionID, name: workout.name, run: workout.meanSpeedKmh >= 7))
            if let first = workout.steps.first { cues.play([.say("First: " + CuePlanner.describe(first))], workout: workout) }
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
            sendStatus(force: true)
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
        let was = clock
        clock += Double(s.duration) - into
        cue(from: was)
        closeLap()
        if stepIndex < workout.steps.count { openLap() }
        lastCommandAt = .distantPast
        sendStatus(force: true)
    }

    var inRamp: Bool { currentStep.map { $0.label.hasPrefix("Stage") || $0.label == FitnessTest.holdLabel } == true }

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
        let was = clock
        clock = Double(workout.steps[..<cool].reduce(0) { $0 + $1.duration })
        cue(from: was)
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
        if state != .running, state != .done { sendStatus() }  // keep the mirror and the Watch up to date
        guard state == .running, !busy else { return }
        if !pad.connected { return }
        if !pad.data.moving {
            state = .paused
            message = "Belt stopped. Press Resume to carry on."
            return
        }
        if let cfg = test, !testStopped, cfg.mode == .submaximal, inRamp,
           let bpm = recentHR, bpm >= FitnessTest.submaxStopFraction * (cfg.knownMaxHR.map(Double.init) ?? FitnessTest.predictedMaxHR(age: cfg.age)) {
            stopTest(reason: "Reached \(Int(bpm)) bpm (85% of your predicted max). Cooling down.")
        }
        let before = stepIndex
        let was = clock
        if !holdClock { clock += dt }
        cue(from: was)
        trace.append((clock, pad.data.speedKmh, hr.current))
        let after = stepIndex
        if after != before {
            closeLap()
            if after < workout.steps.count { openLap() }
        }
        updateHeartRateMode(stepChanged: after != before)
        sendStatus()
        if after >= workout.steps.count {
            await finish()
            return
        }
        busy = true
        defer { busy = false }
        do { try await applyTarget(force: after != before) } catch { message = "Speed command failed: \(error.localizedDescription)" }
    }

    private func updateHeartRateMode(stepChanged: Bool) {
        guard let cfg = heartRateMode else { return }
        guard inHeartRateStep, let step = currentStep else {
            if hrControl != nil { hrControl = nil; message = "" }
            return
        }
        if hrControl == nil || stepChanged {
            hrControl = HeartRateControl(config: cfg.control, startKmh: step.speedFrom)
        }
        guard var c = hrControl else { return }
        // The remote's +/- changed the belt: carry on from the new speed.
        if let cmd = commanded, abs(pad.data.speedKmh - cmd) >= 0.25, Date().timeIntervalSince(lastCommandAt) > 8 {
            c.adopt(pad.data.speedKmh, at: clock)
            commanded = pad.data.speedKmh  // above the cap, the next speed command brings it back down
        }
        c.update(t: clock, hr: hr.current)
        hrControl = c
        message = c.describe(zoneName: cfg.zoneName)
    }

    /// Beeps and spoken cues for the clock moving on from `was` (see CuePlanner).
    private func cue(from was: Double) {
        cues.play(CuePlanner.cues(for: workout, from: was, to: clock), workout: workout)
    }

    private func finish() async {
        state = .finishing
        message = "Stopping the belt…"
        if pad.connected {
            do { try await pad.pause() } catch { message = "Couldn't pause the belt. Use the remote." }
        }
        save()
        link.send(.workoutEnded(sessionID: sessionID))
        if let cfg = test {
            let r = FitnessTest.analyse(workout: workout, trace: trace, mode: cfg.mode, age: cfg.age, restingHR: cfg.restingHR,
                                        knownMaxHR: cfg.knownMaxHR)
            testResult = r
            onTestResult?(r)
        }
        totals = (distanceM, steps, kcal)
        if pad.connected { try? await pad.stop() }
        state = .done
        if let u = savedURL { message = "Saved \(u.lastPathComponent)" }
        sendStatus(force: true)
        link.send(.controller(device: link.deviceName, sessionID: nil))
        if let s = pendingSession, let onSession {
            pendingSession = nil
            healthNote = await onSession(s)
        }
    }

    private var pendingSession: HealthSession?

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
            if a.timerSeconds ?? 0 >= 60 {
                pendingSession = HealthSession(activity: a, name: workout.name, id: sessionID,
                                               watchRecorded: watchRecorded || link.watchRecording(sessionID))
            }
        } catch {
            message = "Couldn't save the FIT file: \(error.localizedDescription)"
        }
        return savedURL
    }

    /// For quitting: pause the belt if it's moving and keep what was recorded.
    func shutdown() async {
        timer?.invalidate()
        cues.stop()
        if pad.connected, pad.data.moving || pad.starting { try? await pad.pause() }
        if state != .done {
            save()
            link.send(.workoutEnded(sessionID: sessionID))
            link.send(.controller(device: link.deviceName, sessionID: nil))
            if let s = pendingSession, let onSession { pendingSession = nil; _ = await onSession(s) }
        }
    }
}
