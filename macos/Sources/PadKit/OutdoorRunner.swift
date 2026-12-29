import Foundation

/// Runs a workout outside: the same steps and clock as on the treadmill, but you set the speed, so this
/// guides you to it by voice, beeps and taps, and records where you went.
///
/// The iPhone and the Apple Watch each feed it from their own sensors. It has no radio or GPS of its own.
/// The clock goes by the time of day, and the sensors move it on too, since timers stall in the background.
@MainActor
public final class OutdoorRunner: ObservableObject {
    /// `starting` is the 3-2-1 before the clock first runs.
    public enum State: String { case ready, starting, running, paused, finishing, done }

    public let workout: Workout
    public let sessionID = UUID()
    public let outDir: URL
    private let device: String
    private let hr: HeartRateSource
    private let link: SessionLink?
    private let cues: CueOutput

    @Published public private(set) var state: State = .ready {
        didSet {
            guard state != oldValue else { return }
            onState?(state)
            sendStatus(force: true)
        }
    }
    @Published public private(set) var message = ""
    /// Where in the workout you are, in seconds.
    @Published public private(set) var clock: Double = 0
    /// Seconds actually run, without pauses, skips or repeats.
    public private(set) var movingSeconds: Double = 0
    /// Smoothed over the last several seconds. 0 when it isn't known.
    @Published public private(set) var speedKmh: Double = 0
    @Published public private(set) var distanceM: Double = 0
    @Published public private(set) var steps = 0
    @Published public private(set) var kcal = 0
    @Published public private(set) var hint: PaceHint?
    /// The latest reading's accuracy in metres; nil with none in the last 10 s.
    @Published public private(set) var accuracyM: Double?
    @Published public private(set) var trace: [(t: Double, speed: Double, hr: Int?)] = []
    @Published public private(set) var route: [GeoPoint] = []
    /// 1.05 is 5% faster than written.
    @Published public private(set) var speedScale = 1.0
    /// The FIT file, once it's finished.
    @Published public private(set) var savedURL: URL?
    @Published public private(set) var healthNote: String?
    /// While the End & Save question is open, the workout doesn't move on to the next step. Lets go by itself
    /// after 10 s, in case the phone was locked with the question still open.
    public var holdClock = false {
        didSet { if holdClock, !oldValue { holdUntil = time().addingTimeInterval(10) } }
    }
    private var holdUntil = Date.distantPast
    /// For the calories, when nothing measures them.
    public var weightKg = 75.0
    /// Saves the finished session. Returns a note to show. Not called for less than `WorkoutRunner.minSessionSeconds`.
    public var onSession: ((HealthSession) async -> String?)?
    /// About once a second from the start on, and at once on any change of state.
    public var onStatus: ((LiveStatus) -> Void)?
    /// Pauses, resumes and the end, for whoever keeps a workout session in step.
    public var onState: ((State) -> Void)?

    // The clock
    private var time: () -> Date = { PadTime.now }
    private var selfTicking = true
    private var ticker: Task<Void, Never>?
    private var lastTick = Date.distantPast
    private var lastStatusSend = Date.distantPast
    private var lastTrace = Date.distantPast
    private var countdownFrom = Date.distantPast
    private var counted = 0
    /// When the clock last began to run: the start, or the end of a pause.
    private var runningSince = Date.distantPast
    private var pausedAt = Date.distantPast

    // The sensors
    private var tracker = GpsTracker()
    private var guide = PaceGuide()
    private var accuracyAt = Date.distantPast
    /// The last reading good enough to use.
    private var fixAt = Date.distantPast
    /// Steady enough to be guided by: from the receiver or measured, not worked out from positions.
    private var speedSteady = false
    /// The measured distance: the last figure given, and what it comes to without any pauses.
    private var measuredLast = 0.0
    private var measuredTotal = 0.0
    private var measuredAt = Date.distantPast
    private var measuredRecent: [(t: Date, m: Double)] = []
    private var measuredKcal: Double?
    private var estimatedKcal = 0.0
    private var countsSteps = false
    private var cadence = 0
    private var cadenceAt = Date.distantPast
    private var cadenceEstimator = CadenceEstimator()

    // The recording
    private var activity: Fit.Activity?
    private var journal: SessionJournal?
    private var laps: [Fit.Lap] = []
    private var lap: (start: Date, distance: Double, kcal: Int, maxSpeed: Double)?
    private var distanceAtTick = 0.0
    private var pendingSession: HealthSession?
    private var handing: Task<Void, Never>?

    public init(workout: Workout, device: String, hr: HeartRateSource, link: SessionLink?, cues: CueOutput, outDir: URL) {
        self.workout = workout.outside
        self.device = device
        self.hr = hr
        self.link = link
        self.cues = cues
        self.outDir = outDir
        startTicker()
    }

    deinit { ticker?.cancel() }

    private func startTicker() {
        ticker?.cancel()
        guard selfTicking else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                await PadTime.sleep(0.5)
                if Task.isCancelled { return }
                self?.tick()
            }
        }
    }

    /// For tests: goes by this clock, and only moves on when `tick` is called.
    func drive(by time: @escaping () -> Date) {
        self.time = time
        selfTicking = false
        ticker?.cancel()
    }

    // MARK: From the sensors

    /// GPS readings, oldest first. Also wanted before the start, so it's known when there's a fix.
    /// `speedMps` is the receiver's own speed at the last of them; negative if it isn't valid.
    public func add(_ points: [GeoPoint], speedMps: Double? = nil) {
        guard state != .finishing, state != .done else { return }
        let now = time()
        for (i, p) in points.enumerated() where p.hAcc >= 0 && p.t <= now.addingTimeInterval(5) {
            if now.timeIntervalSince(p.t) <= 10, p.t >= accuracyAt {
                accuracyAt = p.t
                accuracyM = p.hAcc
                if p.hAcc <= GpsTracker.routeAccuracy { fixAt = p.t }
            }
            // A phone hands over where it was some time ago before it knows better.
            // After a long sleep, nor does anything count from after the workout was over.
            guard state == .running, p.t >= runningSince, p.t <= endsAt else { continue }
            let before = tracker.distanceM
            guard tracker.add(p, speed: i == points.count - 1 ? speedMps : nil) else { continue }
            updateSpeed(at: p.t)
            if measuredTotal == 0 { gained(tracker.distanceM - before) }
            if route.last.map({ $0.distance(to: p) >= 3 }) ?? true { route.append(p) }
            if p.t.timeIntervalSince(activity?.samples.last?.time ?? .distantPast) >= 0.9 { record(at: p.t, place: p) }
        }
        tickIfStalled(now)
    }

    /// The Watch's own measured distance since the start, which is then used instead of adding up the GPS.
    /// Should leave out pauses, as a paused workout session does.
    public func measured(distanceM m: Double) {
        let now = time()
        let since = max(measuredAt, runningSince)
        measuredAt = now
        var more = m - measuredLast
        guard more > 0 else { return }
        measuredLast = m
        // The last bit before a pause can come in just after it.
        guard state == .running || (state == .paused && now.timeIntervalSince(pausedAt) < 5) else { return }
        // Over a long sleep, only the part before the workout was over.
        if state == .running, now > endsAt, now > since { more *= max(0, endsAt.timeIntervalSince(since)) / now.timeIntervalSince(since) }
        measuredTotal += more
        gained(measuredTotal - distanceM)
        guard state == .running else { return }
        measuredRecent.append((now, measuredTotal))
        measuredRecent.removeAll { now.timeIntervalSince($0.t) > 15 }
        updateSpeed(at: now)
        tickIfStalled(now)
    }

    public func measured(steps n: Int) {
        guard active, state != .finishing else { return }
        countsSteps = true
        steps = max(steps, n)
        let now = time()
        cadence = cadenceEstimator.update(t: now.timeIntervalSince1970, steps: steps, moving: state == .running)
        cadenceAt = now
    }

    /// Measured active energy since the start, used instead of the estimate from weight and distance.
    public func measured(kcal k: Double) {
        guard active, state != .finishing, k > 0 else { return }
        measuredKcal = max(measuredKcal ?? 0, k)
        kcal = Int(measuredKcal!)
    }

    private func gained(_ m: Double) {
        guard m > 0 else { return }
        distanceM += m
        guard measuredKcal == nil else { return }
        estimatedKcal += weightKg * m / 1000 * (speedKmh >= 7 ? 1 : 0.5)
        if Int(estimatedKcal) != kcal { kcal = Int(estimatedKcal) }
    }

    /// The receiver's own speed if there is one, else the measured distance's, else that of the positions.
    private func updateSpeed(at now: Date) {
        var v: Double?, steady = true
        let gps = tracker.speed(at: now)
        if let gps, gps.doppler {
            v = gps.v
        } else if let a = measuredRecent.first, let b = measuredRecent.last, b.t.timeIntervalSince(a.t) >= 4, now.timeIntervalSince(b.t) < 10 {
            v = (b.m - a.m) / b.t.timeIntervalSince(a.t)
        } else {
            v = gps?.v
            steady = false
        }
        speedSteady = steady
        let kmh = min(v ?? 0, GpsTracker.topSpeed) * 3.6
        if kmh != speedKmh { speedKmh = kmh }
        if let l = lap, kmh > l.maxSpeed { lap?.maxSpeed = kmh }
    }

    private func tickIfStalled(_ now: Date) {
        if state != .ready, now.timeIntervalSince(lastTick) > 1.5 { tick() }
    }

    /// When the clock gets to the end, if nothing holds it up.
    private var endsAt: Date { (holdClock ? max(lastTick, holdUntil) : lastTick).addingTimeInterval(max(0, Double(workout.duration) - clock)) }

    // MARK: For the screen

    public var active: Bool { state != .ready && state != .done }
    public var stepIndex: Int { workout.locate(clock).0 }
    public var stepRemaining: Double {
        let (i, t) = workout.locate(clock)
        return i < workout.steps.count ? Double(workout.steps[i].duration) - t : 0
    }
    public var currentStep: Step? { stepIndex < workout.steps.count ? workout.steps[stepIndex] : nil }
    public var nextStep: Step? { stepIndex + 1 < workout.steps.count ? workout.steps[stepIndex + 1] : nil }
    /// The speed to aim for now, with any adjustment. Nil on a free run.
    public var target: Double? {
        guard workout.free == nil, state != .done else { return nil }
        return workout.target(at: clock).map { $0 * speedScale }
    }
    public var canAdjust: Bool { workout.free == nil && [.ready, .starting, .running, .paused].contains(state) }
    public var canCoolDown: Bool { workout.canCoolDown(at: clock) }

    public var warning: String? {
        let now = time()
        if now.timeIntervalSince(measuredAt) < 30 { return nil }  // the Watch knows the distance without GPS
        switch state {
        case .ready, .starting:
            return now.timeIntervalSince(fixAt) > 10 ? "Finding GPS…" : nil
        case .running:
            if now.timeIntervalSince(max(fixAt, runningSince)) > 15 { return "No GPS: pace and distance are on hold" }
            return fixAt == .distantPast ? "Finding GPS…" : nil
        case .paused, .finishing, .done:
            return nil
        }
    }

    public var liveStatus: LiveStatus {
        LiveStatus(sessionID: sessionID, device: device, workout: workout, isTest: false, state: state.rawValue,
                   message: message, clock: clock, speedKmh: speedKmh, distanceM: Int(distanceM), steps: steps, kcal: kcal,
                   cadence: cadence, heartRate: hr.current, targetKmh: target, speedScale: speedScale == 1 ? nil : speedScale,
                   warning: warning, countsSteps: countsSteps, outdoor: true, paceHint: hint)
    }

    /// Also sent before the start, so the Watch can show the workout and a Start button.
    private func sendStatus(force: Bool = false) {
        let now = time()
        guard force || now.timeIntervalSince(lastStatusSend) >= 0.95 else { return }
        lastStatusSend = now
        let s = liveStatus
        link?.send(.status(s))
        if state != .ready { onStatus?(s) }
        if state == .running {
            link?.send(.pad(.init(sessionID: sessionID, speedKmh: speedKmh, distanceM: distanceM, kcal: kcal, steps: steps, at: now)))
        }
    }

    // MARK: Buttons

    /// Starts after 3-2-1, or carries on at once after a pause. Returns without waiting for the 3-2-1.
    public func start() async {
        let now = time()
        switch state {
        case .ready:
            countdownFrom = now
            counted = 3
            lastTick = now
            message = "Starting (3-2-1)…"
            state = .starting
            startTicker()  // in step with the countdown
            link?.send(.controller(device: device, sessionID: sessionID))
            link?.send(.workoutStarted(sessionID: sessionID, name: workout.name, run: workout.meanSpeedKmh >= 7, outdoor: true))
            let w = guided
            let first = workout.free != nil ? workout.name : w.steps.first.map { "First: " + CuePlanner.describeOutside($0, in: w) }
            cues.play((first.map { [.say($0)] } ?? []) + [.countdown(3)], workout: w)
        case .paused:
            run(from: now)
        default:
            break
        }
    }

    /// The clock starts, or carries on.
    private func run(from now: Date) {
        if activity == nil {
            var a = Fit.Activity(start: now)
            a.outdoor = true
            activity = a
            journal = SessionJournal(url: Self.journalURL(in: outDir), id: sessionID, name: workout.name, start: now, outdoor: true)
            openLap(at: now)
            record(at: now)
            cues.play([.stepStarted(stepIndex)], workout: guided)
        }
        runningSince = now
        lastTick = now
        distanceAtTick = distanceM
        tracker.restart()
        measuredRecent = [(now, measuredTotal)]
        guide.resume(at: movingSeconds)
        message = ""
        state = .running
        startTicker()
    }

    public func pause() {
        guard state == .running || state == .starting else { return }
        if state == .running { tick() }  // up to now
        guard state == .running || state == .starting else { return }
        pausedAt = time()
        hint = nil
        speedKmh = 0
        speedSteady = false
        cadence = 0
        message = ""
        state = .paused
    }

    public func skip() {
        tickIfStalled(time())
        guard workout.free == nil, currentStep != nil else { return }
        jump(toStep: stepIndex + 1)
    }

    public func repeatStep() {
        tickIfStalled(time())
        guard workout.free == nil, currentStep != nil else { return }
        jump(toStep: stepIndex)
    }

    public func coolDown() {
        tickIfStalled(time())
        guard canCoolDown, let i = workout.coolDownIndex else { return }
        jump(toStep: i)
    }

    private func jump(toStep i: Int) {
        guard activity != nil, state == .running || state == .paused else { return }
        let now = time()
        catchUp()
        closeLap(at: now, distance: distanceM)
        clock = Double(workout.steps[..<i].reduce(0) { $0 + $1.duration })
        guide.resume(at: movingSeconds)
        hint = nil
        guard i < workout.steps.count else {
            cues.play([.stepStarted(i)], workout: guided)
            finish()
            return
        }
        openLap(at: now)
        cues.play([.stepStarted(i)] + sayCurrentStep(), workout: guided)
        sendStatus(force: true)
    }

    /// 5% faster or slower for the rest of the workout.
    public func adjust(up: Bool) {
        guard canAdjust else { return }
        speedScale = min(max(((speedScale + (up ? 0.05 : -0.05)) * 100).rounded() / 100, 0.5), 1.5)
        sendStatus(force: true)
    }

    public func end() async {
        tickIfStalled(time())
        finish()
        await handing?.value
    }

    public func perform(_ c: LiveCommand) async {
        switch c {
        case .pause: pause()
        case .resume: await start()
        case .skip: skip()
        case .faster: adjust(up: true)
        case .slower: adjust(up: false)
        case .repeatStep: repeatStep()
        case .coolDown: coolDown()
        case .end: await end()
        case .stopTest, .steeper, .flatter: break  // no tests and no belt out here
        }
        sendStatus(force: true)
    }

    /// The app is closing: save what there is.
    public func shutdown() async {
        ticker?.cancel()
        cues.stop()
        tickIfStalled(time())
        if active { finish() }
        await handing?.value
    }

    // MARK: The clock

    func tick() {
        let now = time()
        let dt = max(0, now.timeIntervalSince(lastTick))
        lastTick = now
        if accuracyM != nil, now.timeIntervalSince(accuracyAt) > 10 { accuracyM = nil }
        switch state {
        case .ready, .paused: sendStatus()
        case .starting: countDown(now)
        case .running: advance(by: dt, to: now)
        case .finishing, .done: break
        }
    }

    private func countDown(_ now: Date) {
        let left = 3 - now.timeIntervalSince(countdownFrom)
        guard left > 0.02 else { run(from: now); return }
        let n = Int((left - 0.02).rounded(.up))
        if n < counted {
            counted = n
            cues.play([.countdown(n)], workout: guided)
        }
        sendStatus()
    }

    private func advance(by dt: Double, to now: Date) {
        let was = clock, before = stepIndex, total = Double(workout.duration)
        let held = heldPart(of: dt, to: now)
        // After a long sleep in the background, no further than the end.
        let ran = min(dt - held, max(0, total - was))
        movingSeconds += held + ran
        clock = was + ran
        if total - clock < 1e-6 { clock = total }
        let asOf = now.addingTimeInterval(held + ran - dt)  // when it ended, if it has
        updateSpeed(at: asOf)
        if now.timeIntervalSince(cadenceAt) > 10 { cadence = 0 }
        let after = stepIndex
        // Each step gets its lap, at the moment it really ended, also when several went by in one go.
        if after > before {
            var end = Double(workout.steps[..<before].reduce(0) { $0 + $1.duration })
            for i in before..<after {
                end += Double(workout.steps[i].duration)
                let f = dt > 0 ? min(max((held + end - was) / dt, 0), 1) : 1
                let t = now.addingTimeInterval(-dt * (1 - f)), d = distanceAtTick + (distanceM - distanceAtTick) * f
                closeLap(at: t, distance: d)
                if i + 1 < workout.steps.count { openLap(at: t, distance: d) }
            }
        }
        distanceAtTick = distanceM
        // Between readings, or without any, the recording still goes on.
        if asOf.timeIntervalSince(activity?.samples.last?.time ?? .distantPast) >= (now.timeIntervalSince(fixAt) < 3 ? 2.5 : 0.95) { record(at: asOf) }
        if now.timeIntervalSince(lastTrace) >= 0.95 {
            lastTrace = now
            trace.append((clock, speedKmh, hr.current))
        }

        if workout.free == nil, clock > was {
            var play = CuePlanner.cues(for: guided, from: was, to: clock, outdoor: true)
            if clock - was > CuePlanner.jumpThreshold, after != before { play += sayCurrentStep() }
            if !play.isEmpty { cues.play(play, workout: guided) }
        }
        updateGuide()

        var over = after >= workout.steps.count
        if case let .metres(m)? = workout.free, distanceM >= Double(m), !holdClock { over = true }
        guard over else { sendStatus(); return }
        if workout.free != nil { cues.play([.stepStarted(workout.steps.count)], workout: workout) }
        finish(at: asOf)
    }

    /// How much of the time since the last tick the End & Save question held the clock. Lets go when it's been long enough.
    private func heldPart(of dt: Double, to now: Date) -> Double {
        guard holdClock else { return 0 }
        if now >= holdUntil { holdClock = false }
        return min(dt, max(0, holdUntil.timeIntervalSince(now) + dt))
    }

    /// The workout with its speeds as adjusted, for what's said.
    private var guided: Workout { workout.scaled(by: speedScale) }

    /// After a jump there was no "Next: …", so say what this step is. With what's left of it, if it's under way.
    private func sayCurrentStep() -> [Cue] {
        let w = guided
        let (i, into) = w.locate(clock)
        guard i < w.steps.count else { return [] }
        var s = w.steps[i]
        if s.isRamp { s.speedFrom = s.speed(at: into) }
        s.duration = max(1, s.duration - Int(into))
        return [.say(CuePlanner.describeOutside(s, in: w))]
    }

    private func updateGuide() {
        let (i, into) = workout.locate(clock)
        guard i < workout.steps.count else { hint = nil; return }
        let out = guide.update(.init(time: movingSeconds, step: i, into: into, duration: Double(workout.steps[i].duration),
                                     target: target, speed: speedSteady ? speedKmh : nil, easy: workout.isEasy(step: i)))
        if hint != out.hint { hint = out.hint }
        if let n = out.nudge {
            cues.play([.nudge(n)], workout: guided)
            sendStatus(force: true)
        }
    }

    // MARK: The recording

    private func record(at t: Date, place: GeoPoint? = nil) {
        guard let start = activity?.start, t >= activity?.samples.last?.time ?? start else { return }
        let s = Fit.Sample(time: t, distanceM: distanceM, speedKmh: speedKmh, cadenceSpm: cadence, heartRate: hr.current, place: place)
        activity?.samples.append(s)
        journal?.add(s, clock: movingSeconds, kcal: kcal, steps: steps)
    }

    private func openLap(at t: Date, distance: Double? = nil) {
        lap = (t, distance ?? distanceM, kcal, speedKmh)
    }

    private func closeLap(at t: Date, distance: Double) {
        guard let l = lap else { return }
        lap = nil
        guard t.timeIntervalSince(l.start) >= 1 else { return }
        let done = Fit.Lap(start: l.start, end: t, startDistanceM: l.distance, endDistanceM: max(l.distance, distance),
                           kcal: max(0, kcal - l.kcal), maxSpeedKmh: l.maxSpeed)
        laps.append(done)
        journal?.add(done)
    }

    // MARK: Finishing

    /// Saves and lets go, all at once, so nothing can come in between. Only handing it over takes time.
    /// `at`: when it ended, if that was a while ago.
    private func finish(at: Date? = nil) {
        guard state != .finishing, state != .done else { return }
        catchUp()
        // Ended from a pause, however long that was, it was over when the pause began.
        let end = at ?? (state == .paused ? pausedAt : time())
        state = .finishing
        hint = nil
        message = ""
        save(endedAt: end)
        ticker?.cancel()
        link?.send(.workoutEnded(sessionID: sessionID))
        speedKmh = 0
        state = .done
        link?.send(.controller(device: device, sessionID: nil))
        handing = Task {
            if let s = pendingSession, let onSession {
                pendingSession = nil
                healthNote = await onSession(s)
            }
            if savedURL != nil { journal?.remove(); journal = nil }
        }
    }

    /// The part of a second since the last tick.
    private func catchUp() {
        guard state == .running else { return }
        let now = time()
        let dt = max(0, now.timeIntervalSince(lastTick))
        lastTick = now
        let held = heldPart(of: dt, to: now), ran = min(dt - held, stepRemaining)
        movingSeconds += held + ran
        clock += ran
    }

    private func save(endedAt end: Date) {
        guard var a = activity, savedURL == nil else { return }
        if pausedAt < runningSince { record(at: end) }
        closeLap(at: end, distance: distanceM)
        // Ended at once: nothing worth keeping.
        guard movingSeconds >= 1 else { activity = nil; journal?.remove(); journal = nil; return }
        a.samples = activity?.samples ?? []
        a.laps = laps
        a.kcal = kcal
        a.steps = steps
        a.timerSeconds = movingSeconds
        do {
            savedURL = try Fit.save(a, to: outDir, name: workout.name)
        } catch {
            message = "Couldn't save the FIT file: \(error.localizedDescription)"
        }
        if movingSeconds >= WorkoutRunner.minSessionSeconds {
            pendingSession = HealthSession(activity: a, name: workout.name, id: sessionID)
        }
    }

    /// The crash-safe recording of a run outside (see `SessionJournal`). Separate from the treadmill's.
    public static func journalURL(in dir: URL) -> URL { dir.appendingPathComponent("Outdoor workout in progress.jsonl") }
}
