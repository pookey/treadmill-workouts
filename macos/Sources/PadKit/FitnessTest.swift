import Foundation

/// An incremental treadmill test (no incline, up to the top speed you allow) with a submaximal VO2max estimate
/// and personal zones. The ramp takes about 28 minutes to 12 km/h; after it the belt holds its top speed
/// until you stop, so a fit runner can still reach their max on a slower pad.
///
/// Method: each 1-minute stage's oxygen cost comes from the ACSM metabolic equations
/// (walking VO2 = 0.1·S + 3.5, running VO2 = 0.2·S + 3.5, S in m/min, flat ground). Stage heart
/// rates are regressed against VO2 and the line is extrapolated to maximum heart rate (measured in
/// a maximal test, otherwise Tanaka: 208 − 0.7 × age). This is the standard submaximal
/// HR–VO2 extrapolation; expect roughly ±10–15% versus a lab test.
public enum FitnessTest {
    public enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
        case submaximal, maximal
        public var id: String { rawValue }
        public var title: String { self == .submaximal ? "Gentle test" : "Full test" }
        /// The name sports science uses.
        public var technicalName: String { self == .submaximal ? "Submaximal" : "Maximal" }
    }

    public static let warmupSeconds = 180
    /// Walking stages (up to `walkingTopKmh`) last a minute; running stages last two, so heart
    /// rate is close to steady by the last 30 s that the analysis averages. Heart rate lags a speed
    /// change by a minute or more, and 1-minute running stages left it behind the belt.
    public static let stageSeconds = 60
    public static let runningStageSeconds = 120
    public static let walkingTopKmh = 7.0
    public static let startKmh = 5.0
    public static let stepKmh = 0.5
    public static let cooldownSeconds = 120
    public static let submaxStopFraction = 0.85
    /// The heart rate that ends a submaximal test.
    public static func stopHeartRate(maxHR: Double) -> Int { Int((submaxStopFraction * maxHR - 1e-6).rounded(.up)) }
    /// After the ramp, the top speed is held until you press Stop Test, for at most this long.
    public static let holdSeconds = 30 * 60
    public static let holdLabel = "Hold top speed"
    /// Heart rate rising faster than this (bpm a minute) at the end means it hadn't reached its max.
    public static let stillRisingBpmPerMin = 1.5

    /// Warm-up, ramp stages labelled "Stage n", the top speed held until you stop, then the cool-down.
    public static func protocolWorkout(maxKmh: Double = 12) -> Workout {
        var steps = [Step(warmupSeconds, 4.0, nil, "Warm up")]
        var v = startKmh, n = 1, top = startKmh
        while v <= maxKmh + 1e-9 {
            steps.append(Step(stageLength(v), v, nil, "Stage \(n)"))
            top = v
            v += stepKmh
            n += 1
        }
        steps.append(Step(holdSeconds, top, nil, holdLabel))
        steps.append(Step(cooldownSeconds, 3.5, nil, "Cool down"))
        return Workout(name: "Fitness test", steps: steps)
    }

    /// The slowest top speed that leaves enough stages to work anything out from.
    public static let minTopKmh = 6.0

    static func stageLength(_ kmh: Double) -> Int { kmh <= walkingTopKmh + 0.05 ? stageSeconds : runningStageSeconds }

    public static func predictedMaxHR(age: Int) -> Double { 208 - 0.7 * Double(age) }

    /// ACSM VO2 (ml/kg/min) for a treadmill at `kmh`; blends walking → running between 6 and 8 km/h.
    /// Going downhill counts as level: the equations don't cover it.
    public static func acsmVO2(kmh: Double, inclinePct: Double = 0) -> Double {
        let s = kmh * 1000 / 60, g = max(0, inclinePct) / 100
        let walk = 0.1 * s + 1.8 * s * g + 3.5, run = 0.2 * s + 0.9 * s * g + 3.5
        let w = min(max((kmh - 6) / 2, 0), 1)
        return (1 - w) * walk + w * run
    }

    /// The speed on the flat that takes as much oxygen as `kmh` at this incline.
    public static func flatKmh(_ kmh: Double, inclinePct: Double) -> Double {
        guard inclinePct > 0, kmh > 0 else { return kmh }
        let vo2 = acsmVO2(kmh: kmh, inclinePct: inclinePct)
        var lo = kmh, hi = 60.0
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if acsmVO2(kmh: mid) < vo2 { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    public struct Stage: Codable, Equatable, Sendable {
        public var kmh: Double
        public var heartRate: Double
        public var vo2: Double
    }

    public struct Zone: Codable, Equatable, Sendable {
        public var name: String
        public var low: Int
        public var high: Int
    }

    public struct Result: Codable, Equatable, Sendable {
        public var date: Date
        public var mode: Mode
        public var age: Int
        public var restingHR: Int?
        public var maxHR: Int
        public var maxHRMeasured: Bool
        /// True when the max heart rate is one you entered, not the test peak or the age formula.
        public var maxHRKnown: Bool?
        public var vo2max: Double?
        public var fitR2: Double?
        public var thresholdKmh: Double?
        public var peakKmh: Double
        /// The fastest the test could go. Missing from older ones, which could go to 12 km/h.
        public var topKmh: Double?
        public var stages: [Stage]
        public var hrZones: [Zone]
        public var notes: [String]
    }

    struct Fit1 { let a: Double; let b: Double; let r2: Double }

    static func linearFit(_ xs: [Double], _ ys: [Double]) -> Fit1? {
        let n = Double(xs.count)
        guard xs.count >= 2 else { return nil }
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for (x, y) in zip(xs, ys) { sxx += (x - mx) * (x - mx); sxy += (x - mx) * (y - my); syy += (y - my) * (y - my) }
        guard sxx > 0 else { return nil }
        let b = sxy / sxx
        return Fit1(a: my - b * mx, b: b, r2: syy > 0 ? (sxy * sxy) / (sxx * syy) : 1)
    }

    /// HR zones: % of heart-rate reserve (Karvonen) with a resting HR, otherwise % of max HR.
    public static func heartRateZones(maxHR: Double, restingHR: Int?) -> [Zone] {
        let bounds = [0.5, 0.6, 0.7, 0.8, 0.9, 1.0]
        let names = ["Z1 Recovery", "Z2 Endurance", "Z3 Tempo", "Z4 Threshold", "Z5 Max"]
        func hr(_ f: Double) -> Int {
            if let r = restingHR { return Int((Double(r) + f * (maxHR - Double(r))).rounded()) }
            return Int((f * maxHR).rounded())
        }
        return (0..<5).map { Zone(name: names[$0], low: hr(bounds[$0]), high: hr(bounds[$0 + 1])) }
    }

    /// Analyses a test from `(workout seconds, belt km/h, heart rate)` points.
    /// `knownMaxHR`, when given, is the max heart rate you know from elsewhere: it overrides the
    /// test peak and the age formula.
    public static func analyse(workout: Workout, trace: [(t: Double, speed: Double, hr: Int?)], mode: Mode,
                               age: Int, restingHR: Int?, knownMaxHR: Int? = nil, date: Date = Date()) -> Result {
        var notes: [String] = []
        let predicted = predictedMaxHR(age: age)

        // Stage HR = mean of the last 30 s of each completed ramp stage.
        var stages: [Stage] = []
        var stageStart = 0.0
        for s in workout.steps {
            defer { stageStart += Double(s.duration) }
            guard s.label.hasPrefix("Stage") else { continue }
            let end = stageStart + Double(s.duration)
            let window = trace.filter { $0.t >= end - 30 && $0.t < end }
            let hrs = window.compactMap(\.hr).map(Double.init)
            guard window.count >= 10, hrs.count >= Int(Double(window.count) * 0.6) else { continue }
            let speed = window.map(\.speed).reduce(0, +) / Double(window.count)
            stages.append(Stage(kmh: (speed * 10).rounded() / 10, heartRate: hrs.reduce(0, +) / Double(hrs.count),
                                vo2: acsmVO2(kmh: speed)))
        }

        // Peak HR as a 10-point rolling mean, to ignore single spikes.
        let hrPoints = trace.compactMap(\.hr).map(Double.init)
        var peak = 0.0
        if hrPoints.count >= 10 {
            for i in 9..<hrPoints.count { peak = max(peak, hrPoints[(i - 9)...i].reduce(0, +) / 10) }
        }
        // Did heart rate level off before the hard part ended? Slope over its last 2 minutes.
        let coolStart = Double(workout.steps.prefix { $0.label != "Cool down" }.reduce(0) { $0 + $1.duration })
        let hard = trace.filter { $0.t < coolStart && $0.speed > 0.5 && $0.hr != nil }
        let lastT = hard.last?.t ?? 0
        let tail = hard.filter { $0.t >= lastT - 120 }
        var risingPerMin = 0.0
        if tail.count >= 20, let f = linearFit(tail.map(\.t), tail.map { Double($0.hr!) }) { risingPerMin = f.b * 60 }
        let rising = risingPerMin > stillRisingBpmPerMin
        let measured = mode == .maximal && peak >= 0.9 * predicted && !rising
        if let k = knownMaxHR, k > 0 {
            if peak > Double(k) + 2 {
                notes.append("Your heart rate reached \(Int(peak.rounded())) bpm, above the \(k) bpm maximum you entered. Consider raising it.")
            }
        } else if mode == .maximal && rising {
            notes.append("Your heart rate was still rising (about \(Int(risingPerMin.rounded())) bpm a minute) when the test ended, so \(Int(peak.rounded())) bpm isn't your max. The higher of that and the age formula was used. Enter your max heart rate if you know it.")
        } else if mode == .maximal && !measured {
            notes.append("Your peak heart rate (\(Int(peak)) bpm) stayed under 90% of the predicted maximum, so the age formula was used.")
        }
        let fallback = mode == .maximal && rising ? max(peak, predicted) : predicted
        var r = estimate(stages: stages, maxHR: knownMaxHR.map(Double.init) ?? (measured ? peak : fallback),
                         restingHR: restingHR, notes: notes, topKmh: workout.peakKmh)
        r.date = date; r.mode = mode; r.age = age
        r.maxHRMeasured = knownMaxHR == nil && measured
        r.maxHRKnown = knownMaxHR != nil ? true : nil
        r.peakKmh = trace.map(\.speed).max() ?? 0
        return r
    }

    /// The same test worked out again with a max heart rate you know (or nil to drop it and fall
    /// back to the age formula, or the measured peak when the test recorded one).
    public static func reanalysed(_ r: Result, knownMaxHR: Int?, restingHR: Int?) -> Result {
        let keep = r.notes.filter { !$0.contains("VO2max") && !$0.contains("still rising") && !$0.contains("Threshold speed") && !$0.contains("threshold speed")
            && !$0.contains("predicted maximum") && !$0.contains("maximum you entered") }
        let base: Double
        if let k = knownMaxHR, k > 0 { base = Double(k) }
        else if r.maxHRMeasured || r.maxHRKnown != true { base = Double(r.maxHR) }
        else { base = predictedMaxHR(age: r.age) }
        var out = estimate(stages: r.stages, maxHR: base, restingHR: restingHR, notes: keep, topKmh: r.topKmh ?? 12)
        out.date = r.date; out.mode = r.mode; out.age = r.age; out.peakKmh = r.peakKmh
        out.maxHRMeasured = knownMaxHR == nil && r.maxHRMeasured
        out.maxHRKnown = knownMaxHR != nil ? true : nil
        return out
    }

    /// VO2max, threshold speed and zones from stage heart rates and a max heart rate.
    static func estimate(stages: [Stage], maxHR: Double, restingHR: Int?, notes: [String], topKmh: Double) -> Result {
        var notes = notes
        // Regress VO2 on HR using stages in the useful band.
        let used = stages.filter { $0.heartRate >= 0.5 * maxHR && $0.heartRate <= 0.92 * maxHR }
        var vo2max: Double?
        var r2: Double?
        if used.count >= 3, let f = linearFit(used.map(\.heartRate), used.map(\.vo2)), f.b > 0 {
            vo2max = (f.a + f.b * maxHR)
            r2 = f.r2
            if f.r2 < 0.8 { notes.append("Heart rate didn't rise smoothly with speed, so the VO2max estimate is less reliable.") }
        } else {
            notes.append("Not enough stages with steady heart-rate data to estimate VO2max. Wear the strap and complete at least 3 stages above an easy effort.")
        }

        // Threshold speed: where heart rate reaches 88% of max (interpolated or extrapolated from HR vs speed).
        var threshold: Double?
        if stages.count >= 3, let f = linearFit(stages.map(\.kmh), stages.map(\.heartRate)), f.b > 0 {
            let v = (0.88 * maxHR - f.a) / f.b
            threshold = (min(max(v, 3), 20) * 10).rounded() / 10
            if v > (stages.map(\.kmh).max() ?? 0) + 1.5 { notes.append("Threshold speed is extrapolated beyond the speeds you reached.") }
        }
        if let t = threshold, t > topKmh { notes.append(String(format: "Your threshold speed is above the belt's top speed of %.0f km/h, so harder zones can't be reached on it.", topKmh)) }

        return Result(date: Date(), mode: .submaximal, age: 0, restingHR: restingHR, maxHR: Int(maxHR.rounded()),
                      maxHRMeasured: false, maxHRKnown: nil, vo2max: vo2max.map { ($0 * 10).rounded() / 10 }, fitR2: r2,
                      thresholdKmh: threshold, peakKmh: stages.map(\.kmh).max() ?? 0, topKmh: topKmh, stages: stages,
                      hrZones: heartRateZones(maxHR: maxHR, restingHR: restingHR), notes: notes)
    }

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }()
    public static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
