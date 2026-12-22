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

        public init(low: Int, high: Int, minKmh: Double, maxKmh: Double, maxHR: Int? = nil) {
            self.low = low
            self.high = high
            self.minKmh = minKmh
            self.maxKmh = max(minKmh, maxKmh)
            self.maxHR = maxHR
        }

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
    private static let windowSeconds = 15.0
    private static let staleSeconds = 10.0

    public init(config: Config, startKmh: Double) {
        self.config = config
        speed = Self.clamp(startKmh, config)
    }

    static func clamp(_ v: Double, _ c: Config) -> Double {
        (min(max(v, c.minKmh), c.maxKmh) * 10).rounded() / 10
    }

    /// The belt was changed by hand (the remote): carry on from there, after a full wait.
    public mutating func adopt(_ kmh: Double, at t: Double) {
        speed = Self.clamp(kmh, config)
        lastChange = t
    }

    /// Feed one reading (`t` in seconds of moving time, `hr` nil when there's none) and get the speed to set.
    @discardableResult
    public mutating func update(t: Double, hr: Int?) -> Double {
        if let hr, hr > 0 { samples.append((t, hr)); hadHR = true; lastHR = t }
        samples.removeAll { $0.t < t - Self.windowSeconds }
        let since = t - lastChange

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
        switch status {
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
