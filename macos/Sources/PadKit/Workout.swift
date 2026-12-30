import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// One workout step: a steady speed, or a linear ramp from `speedFrom` to `speedTo`.
public struct Step: Equatable, Hashable, Codable, Sendable {
    public var duration: Int
    public var speedFrom: Double
    public var speedTo: Double?
    public var label: String
    /// How steep, in percent. Nil is flat, and what files and messages from older versions have.
    public var incline: Double?

    public init(_ duration: Int, _ speedFrom: Double, _ speedTo: Double? = nil, _ label: String = "", incline: Double? = nil) {
        self.duration = duration
        self.speedFrom = speedFrom
        self.speedTo = speedTo
        self.label = label
        self.incline = incline == 0 ? nil : incline
    }

    public var isRamp: Bool { speedTo != nil && speedTo != speedFrom }
    public var speedEnd: Double { speedTo ?? speedFrom }

    public func speed(at t: Double) -> Double {
        guard isRamp, duration > 0, let to = speedTo else { return speedFrom }
        let f = min(max(t / Double(duration), 0), 1)
        return speedFrom + (to - speedFrom) * f
    }

    public var summary: String {
        let sp = isRamp ? String(format: "%.1f–%.1f", speedFrom, speedEnd) : String(format: "%.1f", speedFrom)
        return "\(formatDuration(Double(duration))) @ \(sp) km/h" + (incline.map { ", \(formatIncline($0))" } ?? "") + (label.isEmpty ? "" : " \(label)")
    }
}

/// 5 → "5%", 2.5 → "2.5%".
public func formatIncline(_ pct: Double) -> String {
    let r = (pct * 10).rounded() / 10
    return (r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)) + "%"
}

public func formatDuration(_ s: Double) -> String {
    let t = max(0, Int(s.rounded()))
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

public struct Workout: Equatable, Identifiable, Codable, Sendable {
    public var id: String { name + "#\(steps.count)#\(duration)" }
    public var name: String
    public var steps: [Step]
    /// What 100% means (Zwift .zwo files). Without it, zones are relative to the fastest step.
    public var thresholdKmh: Double?
    /// Heart-rate mode workouts: the heart-rate zone (1–5) its "Heart rate" step holds. Zones then follow
    /// heart rate, not speed: that step shows this zone and the warm-up and cool-down show zone 1.
    public var heartRateZone: Int?
    /// A free walk or run: you set the speed as you go, and it ends when you end it or reach the goal.
    public var free: FreeGoal?

    public init(name: String, steps: [Step], thresholdKmh: Double? = nil, heartRateZone: Int? = nil, free: FreeGoal? = nil) {
        self.name = name
        self.steps = steps
        self.thresholdKmh = thresholdKmh
        self.heartRateZone = heartRateZone
        self.free = free
    }

    /// What ends a free walk by itself.
    public enum FreeGoal: Equatable, Codable, Sendable {
        case none, seconds(Int), metres(Int)
    }

    /// Without a time goal a free walk stops by itself after this long.
    public static let freeMaxSeconds = 4 * 3600

    public static func freeWalk(startKmh: Double, goal: FreeGoal = .none) -> Workout {
        var seconds = freeMaxSeconds
        if case let .seconds(s) = goal { seconds = max(60, s) }
        var w = Workout(name: "Free walk", steps: [Step(seconds, startKmh, nil, "Free walk")], free: goal)
        w.thresholdKmh = defaultThresholdKmh  // without one, any speed would count as the peak, and look very hard
        return w
    }

    public var duration: Int { steps.reduce(0) { $0 + $1.duration } }
    /// Time-weighted mean target speed.
    public var meanSpeedKmh: Double {
        duration > 0 ? steps.reduce(0) { $0 + Double($1.duration) * ($1.speedFrom + $1.speedEnd) / 2 } / Double(duration) : 0
    }
    public var peakKmh: Double { steps.map { max($0.speedFrom, $0.speedEnd) }.max() ?? 0 }

    public var hasIncline: Bool { steps.contains { $0.incline != nil } }
    /// The same without its hills, as a treadmill with no incline runs it.
    public var level: Workout {
        guard hasIncline else { return self }
        var w = self
        for i in w.steps.indices { w.steps[i].incline = nil }
        return w
    }

    /// (step index, seconds into that step). Past the end: (steps.count, 0).
    public func locate(_ t: Double) -> (Int, Double) {
        var rest = t
        for (i, s) in steps.enumerated() {
            if rest < Double(s.duration) { return (i, rest) }
            rest -= Double(s.duration)
        }
        return (steps.count, 0)
    }

    public func target(at t: Double) -> Double? {
        let (i, into) = locate(t)
        guard i < steps.count else { return nil }
        return (steps[i].speed(at: into) * 10).rounded() / 10
    }

    /// The step the cool-down starts at: one called that, or an easy last step.
    public var coolDownIndex: Int? {
        if let i = steps.lastIndex(where: { ["cool down", "cooldown", "cool-down"].contains($0.label.lowercased()) }) { return i }
        guard steps.count > 1, let last = steps.last, last.speedEnd <= peakKmh * 0.7 else { return nil }
        return steps.count - 1
    }
    public func canCoolDown(at t: Double) -> Bool { free == nil && (coolDownIndex.map { locate(t).0 < $0 } ?? false) }

    /// Speeds limited to what the pad can do (1.0–6.0 km/h handle down, up to 12.0 handle up).
    public func clamped(min lo: Double, max hi: Double) -> Workout {
        func c(_ v: Double) -> Double { (Swift.min(Swift.max(v, lo), hi) * 10).rounded() / 10 }
        return Workout(name: name,
                       steps: steps.map { Step($0.duration, c($0.speedFrom), $0.speedTo.map(c), $0.label, incline: $0.incline) },
                       thresholdKmh: thresholdKmh, heartRateZone: heartRateZone, free: free)
    }

    // Zones, easiest to hardest: grey, blue, green, yellow, orange, red.
    static let boundsThreshold = [0.60, 0.76, 0.90, 1.05, 1.19]
    static let boundsPeak = [0.50, 0.65, 0.80, 0.90, 0.97]

    /// What the speed colours mean, so they aren't confused with heart-rate zones (Z1 to Z5).
    public static let speedBands = ["Recovery", "Easy", "Steady", "Threshold", "Hard", "Very hard"]

    /// The name for `zone(at:kmh:)`: "Z2" when heart rate decides, else the speed band.
    public func zoneName(at t: Double, kmh: Double? = nil) -> String {
        let z = zone(at: t, kmh: kmh)
        return heartRateZone != nil ? "Z\(z)" : Self.speedBands[min(max(z, 1), 6) - 1]
    }

    /// Zone 1–6 for a speed in step `step`: uphill, by the speed on the flat that's as hard. Heart-rate mode workouts go by the step, not the speed.
    public func zone(_ kmh: Double, step: Int) -> Int {
        if let z = heartRateZone {
            return steps.indices.contains(step) && steps[step].label == HeartRateWorkout.stepLabel ? z : 1
        }
        let up = steps.indices.contains(step) ? steps[step].incline ?? 0 : 0
        return zone(FitnessTest.flatKmh(kmh, inclinePct: up))
    }

    /// Zone 1–6 at workout time `t` (for a heart-rate mode workout, whatever speed heart rate has set).
    public func zone(at t: Double, kmh: Double? = nil) -> Int {
        zone(kmh ?? target(at: t) ?? 0, step: locate(t).0)
    }

    /// Without a threshold, by the fastest step. A workout that's all walking goes by the default threshold, or its fastest step would look very hard.
    public func zone(_ kmh: Double) -> Int {
        if let z = heartRateZone { return z }
        let threshold = thresholdKmh ?? (peakKmh > defaultThresholdKmh ? nil : defaultThresholdKmh)
        let (ref, bounds) = threshold.map { ($0, Self.boundsThreshold) } ?? (peakKmh, Self.boundsPeak)
        guard ref > 0 else { return 1 }
        let f = kmh / ref
        return 1 + bounds.filter { f >= $0 }.count
    }
}

public enum WorkoutError: Error, LocalizedError, Equatable {
    case parse(String)
    public var errorDescription: String? { if case let .parse(m) = self { return m }; return nil }
}

// MARK: - Text format

/// Parses `90`, `90s`, `4m`, `1m30s` or `1:30`.
public func parseDuration(_ tok: String) throws -> Int {
    let s = tok.lowercased()
    if s.contains(":") {
        let parts = s.split(separator: ":")
        guard parts.count == 2, let m = Int(parts[0]), let sec = Int(parts[1]) else { throw WorkoutError.parse("bad duration '\(tok)'") }
        return m * 60 + sec
    }
    var total = 0, num = "", sawAny = false
    for ch in s {
        if ch.isNumber { num.append(ch); continue }
        guard let v = Int(num) else { throw WorkoutError.parse("bad duration '\(tok)'") }
        switch ch {
        case "m": total += v * 60
        case "s": total += v
        default: throw WorkoutError.parse("bad duration '\(tok)'")
        }
        num = ""; sawAny = true
    }
    if !num.isEmpty { total += Int(num)!; sawAny = true }
    guard sawAny else { throw WorkoutError.parse("bad duration '\(tok)'") }
    return total
}

/// One step per line: `<duration> <speed or a-b> [@incline] [label]`; `Nx` repeats the indented lines below; `#` comments; `name: …`.
/// A speed is in km/h, or a percentage of your threshold speed: `4m 105% Hard`, `5m 50-70% Warm up`.
/// An incline is in percent, after an @: `4m 5.0 @6% Hill`.
public func parseWorkoutText(_ text: String, defaultName: String = "Workout", thresholdKmh: Double = defaultThresholdKmh) throws -> Workout {
    var name = defaultName
    var relative = false
    func speeds(_ tok: String) -> (Double, Double?)? {
        let percent = tok.hasSuffix("%")
        let parts = tok.split(separator: "-", maxSplits: 1).map { $0.hasSuffix("%") ? $0.dropLast() : $0 }
        let v = parts.compactMap { Double($0) }
        guard !v.isEmpty, v.count == parts.count, v.allSatisfy({ $0 > 0 }), percent || !tok.contains("%") else { return nil }
        guard percent else { return (v[0], v.count == 2 ? v[1] : nil) }
        relative = true
        func kmh(_ p: Double) -> Double { (p / 100 * thresholdKmh * 10).rounded() / 10 }
        return (kmh(v[0]), v.count == 2 ? kmh(v[1]) : nil)
    }
    var lines: [(indent: Int, text: String, n: Int)] = []
    for (idx, raw) in text.components(separatedBy: .newlines).enumerated() {
        var content = raw
        if let hash = content.firstIndex(of: "#") { content = String(content[..<hash]) }
        while content.last?.isWhitespace == true { content.removeLast() }
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { continue }
        if trimmed.lowercased().hasPrefix("name:") {
            let v = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { name = v }
            continue
        }
        let indent = content.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        lines.append((indent, trimmed, idx + 1))
    }
    guard !lines.isEmpty else { throw WorkoutError.parse("workout has no steps") }

    func block(_ start: Int, _ indent: Int) throws -> ([Step], Int) {
        var out: [Step] = []
        var i = start
        while i < lines.count, lines[i].indent >= indent {
            let (ind, content, n) = lines[i]
            if ind > indent { throw WorkoutError.parse("line \(n): unexpected indent") }
            let lower = content.lowercased().replacingOccurrences(of: " ", with: "")
            if lower.hasSuffix("x"), let reps = Int(lower.dropLast()) {
                guard i + 1 < lines.count, lines[i + 1].indent > ind else {
                    throw WorkoutError.parse("line \(n): repeat with no indented steps below it")
                }
                let (inner, next) = try block(i + 1, lines[i + 1].indent)
                for _ in 0..<reps { out += inner }
                i = next
                continue
            }
            let parts = content.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else { throw WorkoutError.parse("line \(n): expected '<duration> <speed> [label]'") }
            let dur: Int
            do { dur = try parseDuration(parts[0]) } catch { throw WorkoutError.parse("line \(n): bad duration '\(parts[0])'") }
            guard dur > 0 else { throw WorkoutError.parse("line \(n): duration must be positive") }
            guard let (a, b) = speeds(parts[1]) else { throw WorkoutError.parse("line \(n): bad speed '\(parts[1])'") }
            var label = parts.count > 2 ? parts[2] : "", incline: Double?
            if label.hasPrefix("@"), let c = label.dropFirst().first, c.isNumber || "+-.".contains(c) {
                let tok = label.prefix { $0 != " " }
                let num = tok.dropFirst()
                guard let v = Double(num.hasSuffix("%") ? num.dropLast() : num), abs(v) <= 40 else {
                    throw WorkoutError.parse("line \(n): bad incline '\(tok)'")
                }
                incline = v
                label = label.dropFirst(tok.count).trimmingCharacters(in: .whitespaces)
            }
            out.append(Step(dur, a, b, label, incline: incline))
            i += 1
        }
        return (out, i)
    }

    let (steps, end) = try block(0, lines[0].indent)
    if end != lines.count { throw WorkoutError.parse("line \(lines[end].n): indentation doesn't match any block above it") }
    guard !steps.isEmpty else { throw WorkoutError.parse("workout has no steps") }
    return Workout(name: name, steps: steps, thresholdKmh: relative ? thresholdKmh : nil)
}

/// 100% in a workout file, until a fitness test or you say otherwise.
public let defaultThresholdKmh = 6.0

// MARK: - Zwift .zwo

private final class ZwoDelegate: NSObject, XMLParserDelegate {
    var name = "Zwift workout"
    var steps: [Step] = []
    var inWorkout = false
    var text = ""
    var error: String?
    let threshold: Double
    init(threshold: Double) { self.threshold = threshold }

    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        text = ""
        if el == "workout" { inWorkout = true; return }
        guard inWorkout else { return }
        func v(_ k: String, _ def: Double? = nil) -> Double? {
            if let s = a[k] ?? a[k.lowercased()], let d = Double(s) { return d }
            return def
        }
        func sp(_ f: Double?) -> Double { ((f ?? 0) * threshold * 100).rounded() / 100 }
        // Not from Zwift, but other apps write it for treadmills, as a fraction (0.05) or in percent (5).
        let up = v("Incline").map { abs($0) <= 0.4 ? $0 * 100 : $0 }.map { min(max(($0 * 10).rounded() / 10, -40), 40) }
        switch el {
        case "Warmup", "Cooldown", "Ramp":
            steps.append(Step(Int(v("Duration") ?? 0), sp(v("PowerLow")), sp(v("PowerHigh")), el, incline: up))
        case "SteadyState":
            steps.append(Step(Int(v("Duration") ?? 0), sp(v("Power")), incline: up))
        case "IntervalsT":
            let on = Step(Int(v("OnDuration") ?? 0), sp(v("OnPower")), nil, "On", incline: up)
            let off = Step(Int(v("OffDuration") ?? 0), sp(v("OffPower")), nil, "Off", incline: up)
            for _ in 0..<Int(v("Repeat", 1) ?? 1) { steps += [on, off] }
        case "FreeRide":
            steps.append(Step(Int(v("Duration") ?? 0), sp(v("Power", 0.6)), nil, "Free", incline: up))
        case "MaxEffort":
            steps.append(Step(Int(v("Duration") ?? 0), sp(2.0), nil, "Max", incline: up))
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
        if el == "name" && !inWorkout {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { name = t }
        }
        if el == "workout" { inWorkout = false }
    }
}

public func parseZwo(_ data: Data, thresholdKmh: Double) throws -> Workout {
    let p = XMLParser(data: data)
    let d = ZwoDelegate(threshold: thresholdKmh)
    p.delegate = d
    guard p.parse() else { throw WorkoutError.parse("not a valid .zwo file") }
    let steps = d.steps.filter { $0.duration > 0 }
    guard !steps.isEmpty else { throw WorkoutError.parse("workout has no steps") }
    return Workout(name: d.name, steps: steps, thresholdKmh: thresholdKmh)
}

public func loadWorkout(_ url: URL, thresholdKmh: Double) throws -> Workout {
    let data = try Data(contentsOf: url)
    if url.pathExtension.lowercased() == "zwo" { return try parseZwo(data, thresholdKmh: thresholdKmh) }
    guard let text = String(data: data, encoding: .utf8) else { throw WorkoutError.parse("file isn't UTF-8 text") }
    return try parseWorkoutText(text, defaultName: url.deletingPathExtension().lastPathComponent, thresholdKmh: thresholdKmh)
}
