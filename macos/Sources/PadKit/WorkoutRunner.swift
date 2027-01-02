import Foundation

/// Runs a workout on the pad: sets the belt speed for each step, records the session, writes a FIT file.
///
/// The workout clock only runs while the belt moves. If the belt stops (remote pause, or anything else)
/// the workout pauses too, and the app never restarts the belt on its own. The remote's +/- override
/// the speed until the next step or ramp update sets a new target.
///
/// Commands to the pad run beside the clock, so a slow or lost reply never holds up the timer or a pause.
@MainActor
public final class WorkoutRunner: ObservableObject {
    public enum State: String { case ready, starting, running, paused, finishing, done, error }

    /// When to pause because nobody seems to be on the belt.
    public struct StepOff {
        /// Seconds without a step or any distance, once you've been walking.
        public var after = 10.0
        /// Seconds from the belt starting for the first steps to show.
        public var neverOn = 45.0
        public init() {}
    }

    /// The length of its main step changes as you go with a time-in-zone goal (see `zoneGoal`).
    public private(set) var workout: Workout
    public let pad: PadClient
    public let hr: HeartRateSource
    public let link: SessionLink
    public let outDir: URL
    private let cues: CueOutput
    private var lostTask: Task<Void, Never>?
    /// Shared with the Apple Watch so its Health workout and this session's Health save match.
    public let sessionID = UUID()

    @Published public private(set) var state: State = .ready {
        // Pauses, errors and the finish reach the mirror and the Live Activity straight away.
        didSet { if state != oldValue { sendStatus(force: true) } }
    }
    @Published public private(set) var message = ""
    @Published public private(set) var clock: Double = 0  // where in the workout we are, in seconds
    /// Seconds the belt has moved. Unlike `clock`, skipping, repeating or jumping to the cool-down doesn't change it.
    public private(set) var movingSeconds: Double = 0
    @Published public private(set) var cadence = 0
    @Published public private(set) var savedURL: URL?
    @Published public private(set) var trace: [(t: Double, speed: Double, hr: Int?)] = []
    /// What happened about Apple Health, e.g. "Saved to Apple Health" or "Sent to iPhone for Apple Health".
    @Published public private(set) var healthNote: String?
    /// Saves the finished session to Apple Health (iPhone) or hands it over (Mac). Returns a note to show.
    public var onSession: ((HealthSession) async -> String?)?
    @Published public private(set) var testResult: FitnessTest.Result?
    /// Each status snapshot this workout sends (about once a second while running), for the iPhone's Live Activity.
    public var onStatus: ((LiveStatus) -> Void)?

    public struct TestConfig {
        public let mode: FitnessTest.Mode; public let age: Int; public let restingHR: Int?; public var knownMaxHR: Int?
        public init(mode: FitnessTest.Mode, age: Int, restingHR: Int?, knownMaxHR: Int? = nil) {
            self.mode = mode; self.age = age; self.restingHR = restingHR; self.knownMaxHR = knownMaxHR
        }
        var maxHR: Double { knownMaxHR.map(Double.init) ?? FitnessTest.predictedMaxHR(age: age) }
        /// What ends this test, for the workout screen.
        public var ending: String {
            mode == .maximal ? "Full test: keeps going until you press Stop Test."
                : "Gentle test: stops by itself when your heart rate reaches \(FitnessTest.stopHeartRate(maxHR: maxHR)) bpm."
        }
    }
    /// Set when this run is the fitness test.
    public var test: TestConfig?
    public var onTestResult: ((FitnessTest.Result) -> Void)?
    private var testStopped = false

    /// Heart-rate mode: the "Heart rate" steps take their speed from the wearer's heart rate.
    public struct HeartRateConfig {
        public let control: HeartRateControl.Config; public let zoneName: String
        public init(control: HeartRateControl.Config, zoneName: String) { self.control = control; self.zoneName = zoneName }
    }
    public var heartRateMode: HeartRateConfig?

    /// The zone matcher this workout can use: chosen steps keep to a heart-rate zone, close to their planned speed.
    public struct ZoneMatcher: Equatable, Sendable {
        /// Heart-rate zone, 1–5, and its range in bpm.
        public var zone: Int
        public var low: Int
        public var high: Int
        public var steps: Set<Int>
        /// The slowest it goes.
        public var minKmh: Double
        public var maxHR: Int?
        /// Never faster than planned.
        public var easeOffOnly: Bool
    }
    /// Nil when the workout doesn't suit one.
    public var zoneMatcher: ZoneMatcher?
    @Published public private(set) var zoneMatching = false
    /// The speed matched steps ended at, so a cool-down doesn't start by speeding up.
    private var matchedKmh: Double?

    /// Turns the zone matcher on or off, at any point. Off goes back to the planned speed.
    public func setZoneMatching(_ on: Bool) {
        guard zoneMatcher != nil, on != zoneMatching else { return }
        zoneMatching = on
        if hrControl != nil { hrControl = nil; message = "" }
        matchedKmh = nil
        forceSpeed = true
        if state == .running { driveBelt() }
        sendStatus(force: true)
    }

    /// The time-in-zone goal this workout can be done by. Nil when it doesn't suit one.
    public var zoneGoalOption: ZoneGoal?
    /// Set when the main step lasts until you've had that long in the zone, instead of a fixed time.
    @Published public private(set) var zoneGoal: ZoneGoal?

    /// Done by time in zone (`seconds` of it, or the suggested time), or by the clock. Only before the start.
    public func setZoneGoal(_ on: Bool, seconds: Int? = nil) {
        guard activity == nil, var g = zoneGoalOption, workout.steps.indices.contains(g.step) else { return }
        if let seconds { g.seconds = seconds }
        zoneGoalOption = g
        workout.steps[g.step].duration = on ? g.seconds : g.plannedSeconds
        zoneGoal = on ? g : nil
        sendStatus(force: true)
    }

    private func start(ofStep i: Int) -> Double { Double(workout.steps[..<i].reduce(0) { $0 + $1.duration }) }

    /// The clock moved on by `dt` in the goal's step: counts it if you're in the zone, and moves the step's end to
    /// match. Returns the time left before and now.
    private func advanceGoal(_ dt: Double) -> (Double, Double)? {
        guard var g = zoneGoal, workout.locate(clock - dt).0 == g.step else { return nil }
        let into = clock - start(ofStep: g.step), was = g.left
        // Averaged, so a beat either side of the edge doesn't make it stop and start.
        g.advance(dt, into: into, hr: hr.current.map { now in Int((recentHR ?? Double(now)).rounded()) })
        workout.steps[g.step].duration = g.left > 0 ? Int((into + g.left).rounded(.up)) : max(1, Int(into))
        zoneGoal = g
        return (was, g.left)
    }

    private var inMatchedStep: Bool { zoneMatching && zoneMatcher?.steps.contains(stepIndex) == true }
    @Published public private(set) var hrControl: HeartRateControl?
    public var inHeartRateStep: Bool { (heartRateMode != nil && currentStep?.label == HeartRateWorkout.stepLabel) || inMatchedStep }

    /// Nil turns step-off detection off.
    public var stepOff: StepOff? = StepOff()
    /// The workout's speeds turned up or down as you go: 1.05 is 5% faster.
    @Published public private(set) var speedScale = 1.0
    /// The speed on a free walk.
    @Published public private(set) var freeKmh: Double

    /// Percentage points on top of the workout's inclines, once you've changed it with + or −.
    @Published public private(set) var inclineOffset: Double?

    // The belt
    /// The last speed the pad confirmed, nil until it has. A speed that wasn't confirmed is sent again.
    private var confirmed: Double?
    private var speedTask: Task<Void, Never>?
    private var speedFailures = 0
    private var lastCommandAt = Date.distantPast
    private var forceSpeed = false
    /// The last incline the treadmill confirmed since the belt started.
    private var inclineConfirmed: Double?
    private var inclineFailures = 0
    /// It wouldn't take this one. Another is still tried.
    @Published private var inclineRefused: Double?
    private var lastInclineAt = Date.distantPast
    private var haltTask: Task<Void, Never>?
    private var pauseTask: Task<Void, Never>?
    private var limitsReadAt = Date.distantPast
    private var beltStartedAt = Date.distantPast
    private var stepsAtBeltStart = 0
    private var presentAt = Date.distantPast

    private var lastTick: Date?
    private var ticker: Task<Void, Never>?
    private var lastWatchSend = Date.distantPast
    private var lastStatusSend = Date.distantPast
    private var hrSeen = Date.distantPast

    // The recording
    private var activity: Fit.Activity?
    private var journal: SessionJournal?
    private var laps: [Fit.Lap] = []
    private var lap: (start: Date, distance: Double, kcal: Int, maxSpeed: Double)?
    private var cadenceEstimator = CadenceEstimator()
    /// The pad's own counters last time, and what they've added up to since this workout began. Counting the
    /// changes keeps the totals when the pad drops out or its session is ended from the remote.
    private var raw = TreadmillData()
    /// Metres worked out from the speed, for a treadmill that doesn't send its distance.
    private var ownDistance = 0.0
    private var lastDataAt: Date?
    @Published public private(set) var distanceM = 0
    @Published public private(set) var steps = 0
    @Published public private(set) var kcal = 0
    /// Metres climbed, on a treadmill with an incline.
    @Published public private(set) var ascentM: Double?

    public init(workout: Workout, pad: PadClient, hr: HeartRateSource, link: SessionLink, cues: CueOutput, outDir: URL) {
        // To what the pad can ever do; the handle's limit applies as each speed is sent, since it can change.
        self.workout = workout.clamped(min: pad.minSpeedKmh, max: pad.topSpeedKmh)
        freeKmh = self.workout.steps.first?.speedFrom ?? pad.minSpeedKmh
        self.pad = pad
        self.hr = hr
        self.link = link
        self.cues = cues
        self.outDir = outDir
        pad.onData = { [weak self] d in self?.onData(d) }
        pad.onDisconnect = { [weak self] in self?.padLost() }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                await PadTime.sleep(0.5)
                self?.tick()
            }
        }
    }

    deinit { ticker?.cancel() }

    public var stepIndex: Int { workout.locate(clock).0 }
    public var stepRemaining: Double {
        let (i, t) = workout.locate(clock)
        if let g = zoneGoal, g.step == i { return g.left }
        return i < workout.steps.count ? Double(workout.steps[i].duration) - t : 0
    }
    public var currentStep: Step? { stepIndex < workout.steps.count ? workout.steps[stepIndex] : nil }
    public var nextStep: Step? { stepIndex + 1 < workout.steps.count ? workout.steps[stepIndex + 1] : nil }

    /// The speed to be at now: the workout's, with any adjustment, within what the pad can do at the moment.
    public var target: Double? { target(at: clock).map(pad.clamped) }

    private func target(at t: Double) -> Double? {
        if workout.free != nil { return workout.target(at: t) == nil ? nil : freeKmh }
        if inHeartRateStep, let c = hrControl { return c.speed }
        let planned = workout.target(at: t).map { $0 * speedScale }
        if let m = matchedKmh, stepIndex == workout.coolDownIndex { return planned.map { min($0, m) } }
        return planned
    }

    /// The incline to be at now, or nil to leave it as it is: apps can't set it, or neither the workout nor
    /// you have asked for one. The fitness test is always flat.
    public var targetIncline: Double? {
        guard pad.inclineSettable, let range = pad.inclineRange, let step = currentStep else { return nil }
        if test != nil { return range.nearest(0) }
        guard workout.hasIncline || inclineOffset != nil else { return nil }
        return range.nearest((step.incline ?? 0) + (inclineOffset ?? 0))
    }

    /// The workout as this treadmill does it: without its inclines if it has none.
    private var shown: Workout { pad.connected && !pad.hasIncline ? workout.level : workout }

    /// The belt takes a few seconds over a big change, so it's sent that much before the step starts and the
    /// belt is halfway there as it does. The fitness test keeps to its exact times.
    private var sendTarget: Double? {
        guard test == nil, !inHeartRateStep, workout.free == nil, !holdClock,
              let next = nextStep, let now = target else { return target }
        let to = pad.clamped(next.speedFrom * speedScale)
        let lead = min(2, abs(to - now) / 3)
        return stepRemaining <= lead ? to : now
    }

    /// While the End & Save question is open, the workout doesn't move on to the next step.
    public var holdClock = false
    /// The workout has begun (the belt was started at least once) and hasn't finished.
    public var active: Bool { activity != nil && state != .done }

    /// Something the walker should act on, whatever the state.
    public var warning: String? {
        guard state != .done, state != .finishing else { return nil }
        if pad.connected, pad.limited, workout.peakKmh > pad.maxSpeedKmh + 0.05 {
            return String(format: "The handle is down, so the belt stops at %.0f km/h. Lift it for this workout's %.0f km/h.", pad.maxSpeedKmh, workout.peakKmh)
        }
        if pad.connected, pad.speedLocked { return "This treadmill says apps can't set its speed. You may have to do it yourself." }
        if let i = inclineRefused, i == targetIncline {
            return "The treadmill didn't take the incline. Set it to \(formatIncline(i)) yourself."
        }
        if test != nil, !pad.inclineSettable, let i = pad.inclinePct, i >= 0.5 { return "The test needs a flat belt. Set the incline to 0." }
        if state == .ready, pad.connected, workout.hasIncline, !pad.inclineSettable {
            return pad.hasIncline ? "This treadmill doesn't let apps set its incline. You'll have to do it yourself."
                : "This workout has hills, but the \(pad.noun) doesn't let apps set an incline, so it's flat."
        }
        if test != nil, hr.current == nil { return "No heart rate yet. The test needs a strap or your Watch." }
        return nil
    }

    /// For the other app's mirror screen.
    public var liveStatus: LiveStatus {
        var s = LiveStatus(sessionID: sessionID, device: link.deviceName, workout: shown, isTest: test != nil,
                   state: state.rawValue, message: message, clock: clock, speedKmh: pad.data.speedKmh,
                   distanceM: distanceM, steps: steps, kcal: kcal, cadence: cadence, heartRate: hr.current,
                   targetKmh: target, speedScale: speedScale == 1 ? nil : speedScale, warning: warning, countsSteps: pad.countsSteps,
                   inclinePct: pad.inclinePct, targetInclinePct: targetIncline,
                   canIncline: pad.inclineSettable && canAdjust, ascentM: ascentM)
        s.zoneGoal = zoneGoal
        return s
    }

    /// Also sent before the belt first starts, so the Watch can show the workout and a Start button.
    private func sendStatus(force: Bool = false) {
        guard force || PadTime.now.timeIntervalSince(lastStatusSend) >= 1 else { return }
        lastStatusSend = PadTime.now
        let s = liveStatus
        link.send(.status(s))
        if activity != nil { onStatus?(s) }
    }

    /// A button pressed on the other app's mirror screen or the Watch.
    public func perform(_ c: LiveCommand) async {
        switch c {
        case .pause: await pause()
        case .resume: await start()
        case .skip: skip()
        case .stopTest: stopTest()
        case .faster: adjust(up: true)
        case .slower: adjust(up: false)
        case .steeper: adjustIncline(up: true)
        case .flatter: adjustIncline(up: false)
        case .repeatStep: repeatStep()
        case .coolDown: coolDown()
        case .end: await end()
        }
        sendStatus(force: true)
    }

    // MARK: - Data

    private func onData(_ d: TreadmillData) {
        guard activity != nil, state != .done, state != .ready else { return }
        let now = PadTime.now
        func gained(_ new: Int, _ old: Int) -> Int { new >= old ? new - old : new }  // the pad's session was reset
        var more = (m: gained(d.distanceM, raw.distanceM), steps: gained(d.steps, raw.steps), kcal: gained(d.kcal, raw.kcal))
        raw = d
        if !d.hasDistance, d.moving, let t = lastDataAt {
            ownDistance += d.speedKmh / 3.6 * min(now.timeIntervalSince(t), 5)
            more.m = Int(ownDistance)
            ownDistance -= Double(more.m)
        }
        lastDataAt = now
        distanceM += more.m
        steps += more.steps
        kcal += more.kcal
        let incline = pad.inclinePct
        if let i = incline { ascentM = (ascentM ?? 0) + Fit.climb(Double(more.m), i) }
        if more.m > 0 || more.steps > 0 { presentAt = now }
        cadence = cadenceEstimator.update(t: now.timeIntervalSince1970, steps: d.steps, moving: d.moving)
        let s = Fit.Sample(time: now, distanceM: Double(distanceM), speedKmh: d.speedKmh, cadenceSpm: cadence, heartRate: hr.current,
                           inclinePct: incline)
        activity?.samples.append(s)
        journal?.add(s, clock: movingSeconds, kcal: kcal, steps: steps)
        if now.timeIntervalSince(lastWatchSend) >= 1 {
            lastWatchSend = now
            link.send(.pad(.init(sessionID: sessionID, speedKmh: d.speedKmh, distanceM: Double(distanceM),
                                 kcal: kcal, steps: steps, at: now)))
        }
        if let l = lap { lap = (l.start, l.distance, l.kcal, max(l.maxSpeed, d.speedKmh)) }
        // In the background (iPhone) timers stall, but pad notifications still arrive about once a second.
        if let t = lastTick, now.timeIntervalSince(t) > 1.5 { tick() }
    }

    private func openLap() {
        lap = (PadTime.now, Double(distanceM), kcal, 0)
    }

    private func closeLap() {
        guard let l = lap else { return }
        let done = Fit.Lap(start: l.start, end: PadTime.now, startDistanceM: l.distance, endDistanceM: Double(distanceM),
                           kcal: max(0, kcal - l.kcal), maxSpeedKmh: l.maxSpeed)
        laps.append(done)
        journal?.add(done)
        lap = nil
    }

    // MARK: - Halting the belt

    private func padLost() {
        guard activity != nil, state != .done else { return }
        if state != .finishing {
            state = .error
            message = "Lost the \(pad.noun). Use \(pad.ownStop) to stop the belt if it's still running. Reconnecting…"
        }
        haltWhenConnected()
        warnIfStillLost()
    }

    /// The pad takes one connection, so if another device got in first, this app can't stop the belt. Say so, out loud too.
    private func warnIfStillLost() {
        lostTask?.cancel()
        lostTask = Task {
            await PadTime.sleep(12)
            guard !Task.isCancelled, state == .error, !pad.connected, !pad.held else { return }
            message = "Still can't reach the \(pad.noun), so the belt may be running. Stop it with \(pad.ownStop). Another phone or computer may have taken the connection: close Walking Pad there."
            cues.play([.say("Can't reach the \(pad.noun). Stop the belt with \(pad.ownStop).")], workout: workout)
        }
    }

    /// However long it takes, once the pad is back make sure the belt isn't running with nobody in charge.
    /// The task keeps this runner alive until then, even after End & Save.
    private func haltWhenConnected() {
        guard haltTask == nil else { return }
        pad.pauseOnLink = true
        haltTask = Task {
            defer { haltTask = nil; pad.pauseOnLink = false }
            while !Task.isCancelled {
                if pad.held { return }  // handed to the other device
                if pad.connected {
                    do {
                        try await pad.pause()
                        if state == .error {
                            state = .paused
                            message = "Reconnected, and the belt is stopped. Press Resume to carry on."
                        }
                        return
                    } catch PadClient.PadError.superseded {
                        return
                    } catch {}
                }
                await PadTime.sleep(0.5)
            }
        }
    }

    public func pause() async { await pause(because: "") }

    /// Works at any point, including while the belt counts down or a speed change waits for its reply.
    private func pause(because reason: String) async {
        guard state == .running || state == .starting else { return }
        state = .paused
        message = reason
        let t = Task {
            do { try await pad.pause() } catch PadClient.PadError.superseded {} catch {
                guard state == .paused else { return }
                message = "The belt didn't stop: \(error.localizedDescription). Stop it with \(pad.ownStop)."
                if pad.connected { haltWhenConnected() }
            }
        }
        pauseTask = t
        await t.value
        if pauseTask == t { pauseTask = nil }
    }

    // MARK: - Commands

    public func start() async {
        guard state == .ready || state == .paused else { return }
        guard pad.connected else { message = "The \(pad.noun) isn't connected yet."; return }
        if test != nil, activity == nil, pad.limited, workout.peakKmh > pad.maxSpeedKmh + 0.05 {
            await pad.refreshLimits()
            guard state == .ready else { return }
            if pad.limited {
                message = "Lift the handle first: the test goes up to \(Int(workout.peakKmh)) km/h."
                return
            }
        }
        state = .starting
        message = "Belt starting (3-2-1)…"
        await pauseTask?.value  // the belt is still slowing down from a pause
        guard state == .starting else { return }
        if activity == nil {
            let now = PadTime.now
            activity = Fit.Activity(start: now)
            journal = SessionJournal(url: Self.journalURL(in: outDir), id: sessionID, name: workout.name, start: now)
            raw = pad.data
            openLap()
            link.send(.controller(device: link.deviceName, sessionID: sessionID))
            link.send(.workoutStarted(sessionID: sessionID, name: workout.name, run: workout.meanSpeedKmh >= 7))
            if let first = shown.steps.first {
                let say = workout.free != nil ? "Free walk" : "First: " + CuePlanner.describe(first)
                cues.play([.say(say)], workout: shown)
            }
        }
        do {
            try await pad.start()
            guard state == .starting else { return }
            let now = PadTime.now
            confirmed = nil
            speedFailures = 0
            forceSpeed = true
            inclineConfirmed = nil  // some go flat when the belt stops
            inclineFailures = 0
            inclineRefused = nil
            lastTick = now
            beltStartedAt = now
            presentAt = now
            stepsAtBeltStart = steps
            hrSeen = now
            state = .running
            message = ""
            driveBelt()
        } catch {
            guard state == .starting else { return }  // paused or ended meanwhile
            state = .paused
            message = "Couldn't start the belt: \(error.localizedDescription)."
            if pad.connected { haltWhenConnected() }  // in case it starts late
        }
    }

    public func skip() {
        guard state == .running || state == .paused, workout.free == nil, let s = currentStep else { return }
        let (_, into) = workout.locate(clock)
        jump(to: clock + Double(s.duration) - into)
    }

    /// Back to the start of this step.
    public func repeatStep() {
        guard state == .running || state == .paused, test == nil, workout.free == nil, currentStep != nil else { return }
        let to = clock - workout.locate(clock).1
        if var g = zoneGoal, g.step == stepIndex {
            g.restart()
            zoneGoal = g
            workout.steps[g.step].duration = g.seconds
        }
        jump(to: to)
    }

    public var canCoolDown: Bool { test == nil && workout.canCoolDown(at: clock) }

    /// Skip the rest and cool down now.
    public func coolDown() {
        guard state == .running || state == .paused, canCoolDown, let i = workout.coolDownIndex else { return }
        jump(to: Double(workout.steps[..<i].reduce(0) { $0 + $1.duration }))
    }

    private func jump(to t: Double) {
        let was = clock
        closeLap()
        if inMatchedStep { hrControl = nil }  // what it knew was from another point in the workout
        clock = t
        cue(from: was)
        if stepIndex < workout.steps.count { openLap() }
        forceSpeed = true
        sendStatus(force: true)
        if state == .running { driveBelt() }
    }

    /// The + and − buttons: half a km/h on a free walk, 5% of the workout's speeds otherwise. In heart-rate
    /// mode it moves the belt now and heart rate carries on from there. Not in the fitness test.
    public func adjust(up: Bool) {
        guard canAdjust else { return }
        if workout.free != nil {
            // To the next half km/h, like the remote.
            let halves = freeKmh * 2
            let next = up ? (halves + 0.05).rounded(.down) + 1 : (halves - 0.05).rounded(.up) - 1
            var v = pad.clamped(next / 2)
            // The treadmill's own steps may not fall on half km/h: always move by at least one.
            if up ? v <= freeKmh : v >= freeKmh { v = pad.clamped(freeKmh + (up ? 1 : -1) * pad.range.stepKmh) }
            freeKmh = v
        } else if inHeartRateStep, var c = hrControl {
            c.adopt(c.speed + (up ? 0.5 : -0.5), at: clock)
            hrControl = c
        } else {
            speedScale = min(max(((speedScale + (up ? 0.05 : -0.05)) * 100).rounded() / 100, 0.5), 1.5)
        }
        forceSpeed = true
        sendStatus(force: true)
        if state == .running { driveBelt() }
    }

    /// The incline's own + and −: at least half a percent, for the rest of the workout.
    public func adjustIncline(up: Bool) {
        guard canAdjust, pad.inclineSettable, let range = pad.inclineRange else { return }
        let now = targetIncline ?? pad.inclinePct ?? 0
        let next = range.nearest(now + (up ? 1 : -1) * max(range.stepPct, 0.5))
        guard next != now else { return }
        inclineOffset = next - (currentStep?.incline ?? 0)
        inclineRefused = nil
        inclineFailures = 0
        sendStatus(force: true)
        if state == .running { driveBelt() }
    }
    public var canAdjust: Bool { test == nil && [.ready, .starting, .running, .paused].contains(state) }

    public var inRamp: Bool { currentStep.map { $0.label.hasPrefix("Stage") || $0.label == FitnessTest.holdLabel } == true }

    /// Mean heart rate over the last ~10 s.
    private var recentHR: Double? {
        let hrs = trace.suffix(20).compactMap(\.hr)
        return hrs.count >= 10 ? Double(hrs.reduce(0, +)) / Double(hrs.count) : nil
    }

    /// Fitness test: end the ramp now and go to the cool-down.
    public func stopTest(reason: String = "Test stopped. Cooling down.") {
        guard test != nil, !testStopped, inRamp,
              let cool = workout.steps.lastIndex(where: { $0.label == "Cool down" }) else { return }
        testStopped = true
        message = reason
        jump(to: Double(workout.steps[..<cool].reduce(0) { $0 + $1.duration }))
    }

    public func end() async {
        guard state != .done, state != .finishing else { return }
        await finish()
    }

    // MARK: - The belt's speed

    /// Sends the current target if the pad hasn't confirmed it, one command at a time. A command that fails
    /// is sent again; a belt that keeps ignoring them is paused.
    private func driveBelt() {
        guard state == .running, speedTask == nil, pad.connected, pad.data.moving,  // a speed command never starts the belt
              let want = sendTarget else { return }
        let t = pad.clamped(want)
        if let c = confirmed, abs(t - c) < 0.1 - 1e-9 { forceSpeed = false; driveIncline(); return }
        if !forceSpeed, PadTime.now.timeIntervalSince(lastCommandAt) < 2 { return }
        forceSpeed = false
        lastCommandAt = PadTime.now
        speedTask = Task {
            do {
                confirmed = try await pad.setSpeed(t)
                if speedFailures > 0 { speedFailures = 0; if state == .running { message = "" } }
            } catch PadClient.PadError.superseded {
            } catch PadClient.PadError.notMoving {
            } catch PadClient.PadError.notConnected {
            } catch {
                speedFailures += 1
                if state == .running { message = "The belt didn't take \(String(format: "%.1f", t)) km/h. Trying again…" }
            }
            lastCommandAt = PadTime.now
            speedTask = nil
            if speedFailures >= 4, state == .running {
                await pause(because: "The belt stopped taking speed changes, so it was paused. Press Resume to try again.")
            } else {
                driveBelt()  // the target may have moved on while this one was in flight
            }
        }
    }

    /// Once the speed is right, the incline: in turn with the speed, so the treadmill only gets one command at a time.
    /// The speed matters more, so an incline it won't take is given up on, and the workout carries on.
    private func driveIncline() {
        guard let want = targetIncline, want != inclineRefused else { return }
        if let c = inclineConfirmed, abs(want - c) < 0.05 { return }
        if inclineFailures > 0, PadTime.now.timeIntervalSince(lastInclineAt) < 3 { return }
        lastInclineAt = PadTime.now
        speedTask = Task {
            do {
                inclineConfirmed = try await pad.setIncline(want)
                inclineFailures = 0
                inclineRefused = nil
            } catch PadClient.PadError.superseded {
            } catch PadClient.PadError.notConnected {
            } catch {
                inclineFailures += 1
                if inclineFailures >= 3 { inclineRefused = want; inclineFailures = 0 }
            }
            lastInclineAt = PadTime.now
            speedTask = nil
            driveBelt()
        }
    }

    /// The treadmill's own incline buttons: unless the workout has hills, carry on from what they set.
    /// A steep one can take a minute to reach, so not before.
    private func followOwnIncline() {
        guard test == nil, !workout.hasIncline, inclineOffset != nil, speedTask == nil, pad.data.hasIncline,
              let c = inclineConfirmed, let range = pad.inclineRange, targetIncline == c,
              PadTime.now.timeIntervalSince(lastInclineAt) > 90 else { return }
        let now = range.nearest(pad.data.inclinePct)
        guard abs(now - c) > range.stepPct / 2 else { return }
        inclineOffset = now
        inclineConfirmed = now
    }

    private func tick() {
        let now = PadTime.now
        let dt = lastTick.map { now.timeIntervalSince($0) } ?? 0
        lastTick = now
        if hr.current != nil { hrSeen = now }
        if state != .running, state != .done { sendStatus() }  // keep the mirror and the Watch up to date
        if state == .ready || state == .paused || (state == .running && pad.limited && warning != nil) {
            // The handle may have been moved.
            if now.timeIntervalSince(limitsReadAt) > 5, pad.connected {
                limitsReadAt = now
                Task { await pad.refreshLimits() }
            }
        }
        guard state == .running, pad.connected else { return }
        if !pad.data.moving {
            state = .paused
            message = "Belt stopped. Press Resume to carry on."
            return
        }
        if let why = steppedOff(now) {
            Task { await pause(because: why) }
            return
        }
        if checkTest(now) { return }

        let before = stepIndex
        let was = clock
        movingSeconds += dt
        if !holdClock { clock += dt }
        if !holdClock, let g = zoneGoal, let (had, left) = advanceGoal(dt) {
            cues.play(CuePlanner.cues(for: shown, goal: g.step, left: had, to: left), workout: shown)
        } else {
            cue(from: was)
        }
        trace.append((clock, pad.data.speedKmh, hr.current))
        let after = stepIndex
        if after != before {
            closeLap()
            if after < workout.steps.count { openLap() }
            forceSpeed = true
        }
        followRemote()
        followOwnIncline()
        updateHeartRateMode(stepChanged: after != before)
        sendStatus()
        var over = after >= workout.steps.count
        if case let .metres(m)? = workout.free, distanceM >= m { over = true }
        if over {
            Task { await finish() }
        } else {
            driveBelt()
        }
    }

    /// The belt is moving but the pad's foot sensor has seen nobody for a while. Only judged on fresh readings.
    private func steppedOff(_ now: Date) -> String? {
        guard let s = stepOff, pad.countsSteps, now.timeIntervalSince(pad.dataTime) < 3 else { return nil }
        if steps - stepsAtBeltStart >= 5 {
            return now.timeIntervalSince(presentAt) >= s.after ? "Paused: it looks like you stepped off. Press Resume to carry on." : nil
        }
        return now.timeIntervalSince(beltStartedAt) >= s.neverOn ? "Paused: nobody seems to be on the belt. Press Resume to carry on." : nil
    }

    /// Fitness test: needs a heart rate to go on past the warm-up, and stops the ramp at the submaximal limit
    /// or when a submaximal test has lost the heart rate it stops by. True if it paused the belt.
    private func checkTest(_ now: Date) -> Bool {
        guard let cfg = test, !testStopped else { return false }
        if stepIndex == 0, stepRemaining < 1, now.timeIntervalSince(hrSeen) > 5 {
            Task { await pause(because: "Paused: the test needs your heart rate. Put on a strap or your Watch, then Resume.") }
            return true
        }
        guard cfg.mode == .submaximal, inRamp else { return false }
        if let bpm = recentHR, bpm >= FitnessTest.submaxStopFraction * cfg.maxHR {
            stopTest(reason: "Reached \(Int(bpm)) bpm (85% of your max). Cooling down.")
        } else if now.timeIntervalSince(hrSeen) > 20 {
            stopTest(reason: "Lost your heart rate, so the test ended. Cooling down.")
        }
        return false
    }

    /// The remote's + and − changed the belt: a free walk and heart-rate mode carry on from the new speed.
    private func followRemote() {
        guard workout.free != nil || inHeartRateStep, speedTask == nil, !forceSpeed, let c = confirmed,
              abs(pad.data.speedKmh - c) >= 0.25, PadTime.now.timeIntervalSince(lastCommandAt) > 8 else { return }
        let v = pad.data.speedKmh
        if workout.free != nil { freeKmh = pad.clamped(v) } else { hrControl?.adopt(v, at: clock) }
        confirmed = v  // above heart-rate mode's cap, the next speed command brings it back down
    }

    private func updateHeartRateMode(stepChanged: Bool) {
        guard inHeartRateStep, let step = currentStep else {
            if hrControl != nil { hrControl = nil; message = "" }
            return
        }
        if hrControl == nil || stepChanged {
            if inMatchedStep, let m = zoneMatcher {
                let cfg = HeartRateControl.Config.matching(low: m.low, high: m.high, plannedKmh: step.speedFrom * speedScale, minKmh: m.minKmh,
                                                           topKmh: pad.topSpeedKmh, maxHR: m.maxHR, easeOffOnly: m.easeOffOnly)
                // Turned on part-way through a step: from the planned speed, with no quicker start.
                let fresh = workout.locate(clock).1 < 5
                hrControl = HeartRateControl(config: cfg, startKmh: fresh ? HeartRateControl.matchingStart(cfg, hr: hr.current) : cfg.plannedKmh ?? step.speedFrom)
            } else if let cfg = heartRateMode {
                hrControl = HeartRateControl(config: cfg.control, startKmh: step.speedFrom * speedScale)
            }
        }
        guard var c = hrControl else { return }
        c.update(t: clock, hr: hr.current)
        hrControl = c
        if inMatchedStep { matchedKmh = c.speed }
        if speedFailures == 0 { message = c.describe(zoneName: inMatchedStep ? "Z\(zoneMatcher?.zone ?? 0)" : heartRateMode?.zoneName ?? "") }
    }

    /// Beeps and spoken cues for the clock moving on from `was` (see CuePlanner).
    private func cue(from was: Double) {
        guard workout.free == nil else { return }
        let w = shown
        cues.play(CuePlanner.cues(for: w, from: was, to: clock), workout: w)
    }

    // MARK: - Finishing

    private func finish() async {
        guard state != .finishing, state != .done else { return }
        state = .finishing
        message = "Stopping the belt…"
        var stopped = false
        if pad.connected {
            do { try await pad.pause(); stopped = true } catch { message = "Couldn't stop the belt. Use \(pad.ownStop)." }
        }
        if activity != nil, !stopped { haltWhenConnected() }
        save()
        link.send(.workoutEnded(sessionID: sessionID))
        if let cfg = test, activity != nil {
            let r = FitnessTest.analyse(workout: workout, trace: trace, mode: cfg.mode, age: cfg.age, restingHR: cfg.restingHR,
                                        knownMaxHR: cfg.knownMaxHR)
            testResult = r
            onTestResult?(r)
        }
        if stopped {
            // Flat again for the next person, if it was this workout that raised it.
            if let i = inclineConfirmed, i != 0 { _ = try? await pad.setIncline(0) }
            try? await pad.stop()
        }
        state = .done
        message = stopped ? "" : "Check the belt has stopped. Use \(pad.ownStop) if it hasn't."
        sendStatus(force: true)
        link.send(.controller(device: link.deviceName, sessionID: nil))
        await handOver()
    }

    private var pendingSession: HealthSession?

    /// Gives the finished session to the app to keep; the crash-safe recording can go then.
    private func handOver() async {
        if let s = pendingSession, let onSession {
            pendingSession = nil
            healthNote = await onSession(s)
        }
        if savedURL != nil { journal?.remove(); journal = nil }
    }

    /// The crash-safe recording of the workout under way (see `SessionJournal`).
    public static func journalURL(in dir: URL) -> URL { dir.appendingPathComponent("Workout in progress.jsonl") }

    /// Shorter workouts keep their FIT file but don't go to Apple Health or the history.
    public nonisolated static let minSessionSeconds = 60.0

    /// Writes the FIT file (once). Also used when quitting mid-workout.
    @discardableResult
    public func save() -> URL? {
        guard var a = activity, savedURL == nil else { return savedURL }
        closeLap()
        a.laps = laps.filter { $0.end.timeIntervalSince($0.start) >= 1 }
        a.kcal = kcal
        a.steps = steps
        a.timerSeconds = movingSeconds
        guard !a.samples.isEmpty else { journal?.remove(); journal = nil; return nil }
        do {
            savedURL = try Fit.save(a, to: outDir, name: workout.name)
        } catch {
            message = "Couldn't save the FIT file: \(error.localizedDescription)"
        }
        if movingSeconds >= Self.minSessionSeconds {
            // Always saved with the pad's and the strap's full data. A Watch linked to this workout
            // doesn't save its own copy (see WorkoutManager.finish), so there's no double count.
            pendingSession = HealthSession(activity: a, name: workout.name, id: sessionID)
            pendingSession?.zoneGoal = zoneGoal
        }
        return savedURL
    }

    /// For quitting: pause the belt if it's moving and keep what was recorded.
    public func shutdown() async {
        ticker?.cancel()
        cues.stop()
        let running = state != .done && activity != nil
        if running { save() }  // first: the system may not wait for the belt
        if pad.connected, pad.data.moving || pad.starting { try? await pad.pause() }
        if running {
            link.send(.workoutEnded(sessionID: sessionID))
            link.send(.controller(device: link.deviceName, sessionID: nil))
            await handOver()
        }
    }
}
