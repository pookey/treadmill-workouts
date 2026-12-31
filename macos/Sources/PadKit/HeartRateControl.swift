import Foundation

/// Heart-rate mode: the belt speed follows your heart rate to keep you in a chosen zone.
///
/// Heart rate lags speed by 30–90 s, so the controller changes speed in small steps and waits between
/// them: at least `upHoldSeconds` after any change before speeding up (and never while heart rate is
/// still climbing), and `downHoldSeconds` before slowing down. It slows down sooner and in bigger steps
/// than it speeds up. Over the safety limit (zone top + `overshootBPM`, or max heart rate) it drops
/// `safetyDropKmh` every `safetyHoldSeconds`. Without a heart-rate reading it never speeds up: it holds the
/// speed for `noHeartRateSeconds`, then eases down to a walk until readings come back. Speed always stays between `minKmh` and `maxKmh`.
public struct HeartRateControl: Sendable {
    public struct Config: Equatable, Codable, Sendable {
        /// The zone, in bpm.
        public var low: Int
        public var high: Int
        public var minKmh: Double
        public var maxKmh: Double
        /// Heart rate at or above this always slows the belt (e.g. your measured or predicted max).
        public var maxHR: Int?
        public var maxStepUpKmh = 0.3
        public var maxStepDownKmh = 0.5
        public var upHoldSeconds = 30.0
        public var downHoldSeconds = 15.0
        public var safetyHoldSeconds = 8.0
        public var safetyDropKmh = 1.0
        public var overshootBPM = 10
        public var noHeartRateSeconds = 60.0
        public var walkKmh = 4.0
        /// Zone matcher: the workout's own speed, which the matcher works around (see `matching`). Nil in heart-rate mode.
        public var plannedKmh: Double?

        public init(low: Int, high: Int, minKmh: Double, maxKmh: Double, maxHR: Int? = nil) {
            self.low = low
            self.high = high
            self.minKmh = minKmh
            self.maxKmh = max(minKmh, maxKmh)
            self.maxHR = maxHR
        }

        /// The zone matcher, for a workout that already has a sensible speed. Heart rate can take 20 minutes to
        /// level off at one speed, so chasing it would overshoot. It stays close to `plannedKmh` instead: a
        /// little quicker until you're in the zone, then back towards the plan as heart rate drifts up.
        /// With `easeOffOnly` it never goes faster than planned.
        public static func matching(low: Int, high: Int, plannedKmh: Double, minKmh: Double, topKmh: Double,
                                    maxHR: Int?, easeOffOnly: Bool = false) -> Config {
            var top = easeOffOnly ? plannedKmh : plannedKmh * (1 + lateExtra)
            // A walk stays a walk: just above this is too fast to walk and too slow to run.
            if plannedKmh <= fastestWalkKmh { top = min(top, fastestWalkKmh) }
            var c = Config(low: low, high: high, minKmh: min(minKmh, plannedKmh), maxKmh: min(top, topKmh), maxHR: maxHR)
            c.plannedKmh = min(plannedKmh, c.maxKmh)
            c.walkKmh = c.plannedKmh!  // without heart rate, the workout goes on as planned
            return c
        }

        static let fastestWalkKmh = 6.2
        /// How much faster than planned the matcher may go: at first, and once heart rate has had time to settle.
        static let leadExtra = 0.10, lateExtra = 0.20
        static let settledSeconds = 720.0

        /// The band the controller aims for: the zone, 2 bpm in from each edge when the zone is wide enough.
        var aimLow: Int { high - low >= 8 ? low + 2 : low }
        var aimHigh: Int { high - low >= 8 ? high - 2 : high }
    }

    public enum Status: String, Equatable, Codable, Sendable {
        case waiting      // not enough heart-rate readings yet
        case inZone
        case speedingUp
        case slowingDown
        case settling     // outside the zone, waiting for heart rate to respond to the last change
        case atTopSpeed   // below the zone but already at the speed cap
        case atMinSpeed   // above the zone but already at the slowest speed
        case tooHigh      // over the safety limit
        case noHeartRate  // readings stopped: holding speed, then easing down to a walk
        case leadingIn    // zone matcher: below the zone, a little quicker than planned
        case easingBack   // zone matcher: in the zone, going back towards the planned speed
    }

    public let config: Config
    public private(set) var speed: Double
    public private(set) var status: Status = .waiting
    /// Smoothed heart rate (mean of the last `windowSeconds`).
    public private(set) var smoothedHR: Double?
    private var samples: [(t: Double, hr: Int)] = []
    private var lastChange = -Double.infinity
    private var hadHR = false
    private var lastHR: Double?
    private var firstUpdate: Double?
    private var trendSamples: [(t: Double, hr: Int)] = []
    /// The planned speed and the top one, once you've changed the belt by hand while the zone matcher is on.
    private var ownPlanned: Double?
    private var ownTop: Double?
    private var startedAt: Double?
    private static let windowSeconds = 15.0
    private static let staleSeconds = 10.0

    public init(config: Config, startKmh: Double) {
        self.config = config
        speed = Self.clamp(startKmh, config)
    }

    /// Where the zone matcher starts a step: a little quicker than planned if you're below the zone.
    static func matchingStart(_ c: Config, hr: Int?) -> Double {
        let planned = c.plannedKmh ?? c.minKmh
        guard let hr, hr < c.low else { return planned }
        return min(planned * (1 + Config.leadExtra), c.maxKmh)
    }

    static func clamp(_ v: Double, _ c: Config) -> Double {
        (min(max(v, c.minKmh), c.maxKmh) * 10).rounded() / 10
    }

    /// The belt was changed by hand (the remote): carry on from there, after a full wait.
    public mutating func adopt(_ kmh: Double, at t: Double) {
        let was = speed
        speed = Self.clamp(kmh, config)
        lastChange = t
        guard let planned = ownPlanned ?? config.plannedKmh else { return }
        // Zone matcher: you know best, so it doesn't undo what you chose.
        if speed < was { ownPlanned = min(planned, speed); ownTop = speed }
        if speed > was { ownPlanned = max(planned, speed); ownTop = ownTop.map { max($0, speed) } }
    }

    /// Feed one reading (`t` in seconds of moving time, `hr` nil when there's none) and get the speed to set.
    @discardableResult
    public mutating func update(t: Double, hr: Int?) -> Double {
        if let hr, hr > 0 { samples.append((t, hr)); hadHR = true; lastHR = t }
        samples.removeAll { $0.t < t - Self.windowSeconds }
        let since = t - lastChange
        if startedAt == nil { startedAt = t }
        if config.plannedKmh != nil {
            if let hr, hr > 0 { trendSamples.append((t, hr)) }
            trendSamples.removeAll { $0.t < t - Self.trendSeconds }
        }

        guard let latest = samples.last, t - latest.t <= Self.staleSeconds else {
            status = hadHR ? .noHeartRate : .waiting
            smoothedHR = nil
            let lost = lastHR ?? firstUpdate ?? t
            if firstUpdate == nil { firstUpdate = t }
            if t - lost >= config.noHeartRateSeconds, since >= config.safetyHoldSeconds, speed > config.walkKmh {
                change(max(-config.maxStepDownKmh, config.walkKmh - speed), at: t)
            }
            return speed
        }
        // Over the safety limit: react to the latest reading, not the average.
        if latest.hr >= safetyLimit {
            status = .tooHigh
            if since >= config.safetyHoldSeconds { change(-config.safetyDropKmh, at: t) }
            smoothedHR = Double(latest.hr)
            return speed
        }
        guard samples.count >= 5, latest.t - samples[0].t >= 5 else { status = .waiting; return speed }
        let avg = Double(samples.map(\.hr).reduce(0, +)) / Double(samples.count)
        smoothedHR = avg
        if let planned = ownPlanned ?? config.plannedKmh {
            match(avg, planned: planned, since: since, at: t)
            return speed
        }
        let rising = Double(latest.hr - samples[0].hr)  // bpm over the window

        if avg > Double(config.aimHigh) {
            guard speed > config.minKmh + 1e-9 else { status = .atMinSpeed; return speed }
            guard since >= config.downHoldSeconds, rising >= -2 else { status = .settling; return speed }
            let step = min(config.maxStepDownKmh, max(0.1, 0.04 * (avg - Double(config.aimHigh))))
            change(-step, at: t)
            status = .slowingDown
        } else if avg < Double(config.aimLow) {
            guard speed < config.maxKmh - 1e-9 else { status = .atTopSpeed; return speed }
            guard since >= config.upHoldSeconds, rising < 3 else { status = .settling; return speed }
            let step = min(config.maxStepUpKmh, max(0.1, 0.03 * (Double(config.aimLow) - avg)))
            change(step, at: t)
            status = .speedingUp
        } else {
            status = .inZone
        }
        return speed
    }

    private static let trendSeconds = 90.0

    /// How fast heart rate is changing, in bpm a minute, over the last 90 seconds.
    private var trend: Double {
        guard let a = trendSamples.first, let b = trendSamples.last, b.t - a.t >= 45 else { return 0 }
        let mid = (a.t + b.t) / 2
        let early = trendSamples.filter { $0.t < mid }.map { Double($0.hr) }, late = trendSamples.filter { $0.t >= mid }.map { Double($0.hr) }
        guard !early.isEmpty, !late.isEmpty else { return 0 }
        return (late.reduce(0, +) / Double(late.count) - early.reduce(0, +) / Double(early.count)) / ((b.t - a.t) / 2) * 60
    }

    /// The zone matcher: small, slow changes, judged by where heart rate is heading.
    private mutating func match(_ avg: Double, planned: Double, since: Double, at t: Double) {
        let heading = avg + min(max(trend, -6), 6)  // in a minute's time
        let settled = t - (startedAt ?? t) >= Config.settledSeconds
        var top = settled ? config.maxKmh : min(config.maxKmh, max(planned, (config.plannedKmh ?? planned) * (1 + Config.leadExtra)))
        if let o = ownTop { top = min(top, o) }

        if max(avg, heading) > Double(config.high) {
            guard speed > config.minKmh + 1e-9 else { status = .atMinSpeed; return }
            // Already coming down: let the last change work.
            guard since >= 30, avg <= Double(config.high) || trend > -1 else { status = .settling; return }
            change(avg > Double(config.high) + 3 ? -0.3 : -0.2, at: t)
            status = .slowingDown
        } else if avg < Double(config.low) {
            if speed < top - 0.05, since >= 60, heading < Double(config.low) {
                change(min(0.2, top - speed), at: t)
                status = .speedingUp
            } else if speed > planned + 0.05 {
                status = .leadingIn
            } else {
                status = speed >= top - 0.05 ? .atTopSpeed : .settling
            }
        } else if speed > planned + 0.05, heading >= Double(config.low + config.high) / 2 {
            // Far enough in: heart rate keeps drifting up, so give back the extra bit by bit.
            if since >= 45 { change(max(-0.1, planned - speed), at: t) }
            status = .easingBack
        } else {
            status = .inZone
        }
    }

    private var safetyLimit: Int {
        let over = config.high + config.overshootBPM
        return config.maxHR.map { min($0, over) } ?? over
    }

    private mutating func change(_ delta: Double, at t: Double) {
        let s = Self.clamp(speed + delta, config)
        if s != speed { speed = s; lastChange = t }
    }

    /// A short line for the run screen.
    public func describe(zoneName: String) -> String {
        let hr = smoothedHR.map { "\(Int($0.rounded())) bpm" } ?? ""
        let zone = "\(zoneName) \(config.low)–\(config.high)"
        let matching = config.plannedKmh != nil
        switch status {
        case .leadingIn: return "Below \(zone) (\(hr)). A bit quicker until you're in it"
        case .easingBack: return "In \(zone) (\(hr)). Easing back to the planned speed"
        case .atTopSpeed where matching: return "Below \(zone) (\(hr)). As fast as this workout should go for now"
        case .noHeartRate where matching: return "No heart rate, so it's the planned speed. Check your strap or Watch"
        case .waiting where matching: return "Zone matcher, \(zone): waiting for heart rate"
        case .waiting: return "Heart-rate mode, \(zone): waiting for heart rate"
        case .inZone: return "In \(zone) (\(hr)). Holding speed"
        case .speedingUp: return "Below \(zone) (\(hr)). Speeding up"
        case .slowingDown: return "Above \(zone) (\(hr)). Slowing down"
        case .settling: return "Outside \(zone) (\(hr)). Waiting for heart rate to settle"
        case .atTopSpeed: return String(format: "Below \(zone) (\(hr)) at the %.1f km/h cap", config.maxKmh)
        case .atMinSpeed: return "Above \(zone) (\(hr)) at the slowest speed. Ease off or pause"
        case .tooHigh: return "Heart rate too high (\(hr)). Slowing down"
        case .noHeartRate: return speed > config.walkKmh ? "No heart rate. Slowing to a walk soon" : "No heart rate. Check your strap or Watch"
        }
    }
}

/// Builds heart-rate mode workouts.
public enum HeartRateWorkout {
    /// Label of the step whose speed the heart-rate controller sets.
    public static let stepLabel = "Heart rate"
    public static let warmupSeconds = 300
    public static let cooldownSeconds = 180

    /// Walking speeds to start each zone at, when there's no fitness test to go by.
    static let defaultStartKmh = [3.5, 4.5, 5.5, 7.0, 8.5]

    /// A 5-minute warm-up, `minutes` with the speed set by heart rate, then a 3-minute cool-down.
    public static func make(zoneIndex: Int, zone: FitnessTest.Zone, minutes: Int, startKmh: Double, maxKmh: Double) -> Workout {
        let start = (min(max(startKmh, 1), maxKmh) * 10).rounded() / 10
        let warm = (min(start, 5.0) * 10).rounded() / 10
        return Workout(name: "Heart rate Z\(zoneIndex + 1) · \(minutes) min", steps: [
            Step(warmupSeconds, min(3.0, warm), warm, "Warm up"),
            Step(minutes * 60, start, nil, stepLabel),
            Step(cooldownSeconds, min(3.5, start), nil, "Cool down"),
        ], heartRateZone: zoneIndex + 1)
    }

    /// A speed to start the zone at: from a fitness test's heart rate vs speed, else a default. Starts a
    /// little low so heart rate comes up into the zone rather than overshooting it.
    public static func startSpeed(zoneIndex: Int, zone: FitnessTest.Zone, test: FitnessTest.Result?, maxKmh: Double = 12) -> Double {
        let mid = Double(zone.low + zone.high) / 2
        if let st = test?.stages, st.count >= 3,
           let f = FitnessTest.linearFit(st.map(\.kmh), st.map(\.heartRate)), f.b > 0 {
            let v = (mid - f.a) / f.b - 0.5
            if v.isFinite { return (min(max(v, 2.5), maxKmh) * 10).rounded() / 10 }
        }
        return defaultStartKmh[min(max(zoneIndex, 0), defaultStartKmh.count - 1)]
    }
}
