import Foundation

/// One finished workout, boiled down for the history: small enough to keep them all in memory and to sync.
public struct WorkoutSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var start: Date
    public var activeSeconds: Double
    public var distanceM: Double
    public var kcal: Double
    public var steps: Int
    /// Metres climbed. Missing without an incline.
    public var ascentM: Double?
    /// Done outside. Missing for a treadmill.
    public var outdoor: Bool?
    /// Seconds spent at each heart rate (bpm), so time in zone can be worked out again when the zones change.
    public var secondsAtBpm: [Int: Double]

    public var averageSpeedKmh: Double { activeSeconds > 0 ? distanceM / activeSeconds * 3.6 : 0 }
    public var averageHR: Int? {
        let total = secondsAtBpm.values.reduce(0, +)
        guard total > 0 else { return nil }
        return Int((secondsAtBpm.reduce(0) { $0 + Double($1.key) * $1.value } / total).rounded())
    }
    public var maxHR: Int? { secondsAtBpm.keys.max() }

    public init(_ s: HealthSession) {
        id = s.id; name = s.name; start = s.start
        activeSeconds = min(s.activeSeconds, s.end.timeIntervalSince(s.start))  // older versions counted skipped steps
        distanceM = s.distanceM; kcal = s.kcal; steps = s.steps; ascentM = s.ascentM; outdoor = s.outdoor
        secondsAtBpm = [:]
        for (i, p) in s.heartRate.enumerated() where p.value > 0 {
            // Each reading lasts until the next one; a gap (paused, strap off) counts for no more than 5 s.
            let next = i + 1 < s.heartRate.count ? s.heartRate[i + 1].t.timeIntervalSince(p.t) : 1
            secondsAtBpm[Int(p.value.rounded()), default: 0] += min(max(next, 0), 5)
        }
    }

    /// Seconds in each of the five zones. Below zone 1 isn't counted.
    public func secondsInZones(_ zones: [FitnessTest.Zone]) -> [Double] {
        var out = [Double](repeating: 0, count: zones.count)
        for (bpm, s) in secondsAtBpm {
            if let z = zones.lastIndex(where: { bpm >= $0.low }) { out[z] += s }
        }
        return out
    }

    /// The same workout as `other`: the same id, or (for one read back from its FIT file) the same start.
    public func isSame(as other: WorkoutSummary) -> Bool {
        id == other.id || (abs(start.timeIntervalSince(other.start)) < 30 && abs(activeSeconds - other.activeSeconds) < 30)
    }
}

public enum History {
    public struct Week: Equatable, Identifiable, Sendable {
        public var start: Date
        public var workouts = 0
        public var seconds = 0.0
        public var distanceM = 0.0
        public var id: Date { start }
    }

    /// The last `count` weeks up to the one with `now`, oldest first, with empty weeks included.
    public static func weeks(_ all: [WorkoutSummary], count: Int, now: Date = Date(), calendar: Calendar = .current) -> [Week] {
        guard let this = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return [] }
        var out = (0..<count).reversed().compactMap { calendar.date(byAdding: .weekOfYear, value: -$0, to: this).map { Week(start: $0) } }
        for s in all {
            guard let w = calendar.dateInterval(of: .weekOfYear, for: s.start)?.start,
                  let i = out.firstIndex(where: { $0.start == w }) else { continue }
            out[i].workouts += 1
            out[i].seconds += s.activeSeconds
            out[i].distanceM += s.distanceM
        }
        return out
    }

    /// Both lists together, newest first, each workout once.
    public static func merge(_ a: [WorkoutSummary], _ b: [WorkoutSummary]) -> [WorkoutSummary] {
        var out = a
        for s in b {
            guard let i = out.firstIndex(where: { $0.isSame(as: s) }) else { out.append(s); continue }
            // The same workout with less time is the corrected one (older versions counted skipped steps).
            if out[i].id == s.id { out[i].activeSeconds = min(out[i].activeSeconds, s.activeSeconds) }
            // An older version on the other device doesn't know about outside.
            if out[i].outdoor == nil { out[i].outdoor = s.outdoor }
        }
        return out.sorted { $0.start > $1.start }
    }

    public static func seconds(inZones zones: [FitnessTest.Zone], _ all: [WorkoutSummary]) -> [Double] {
        all.reduce(into: [Double](repeating: 0, count: zones.count)) { t, s in
            for (i, v) in s.secondsInZones(zones).enumerated() { t[i] += v }
        }
    }

    /// An id for a workout read back from its FIT file, which has none: the same one each time.
    public static func id(forStart d: Date) -> UUID {
        let t = UInt64(max(0, d.timeIntervalSince1970))
        var b: [UInt8] = Array("PADKITFI".utf8)
        for i in 0..<8 { b.append(UInt8((t >> (8 * UInt64(i))) & 0xFF)) }
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// "2026-12-21-1624-Fitness-test.fit" → "Fitness test".
    public static func name(fromFit file: String) -> String {
        let parts = file.replacingOccurrences(of: ".fit", with: "").split(separator: "-", omittingEmptySubsequences: true)
        let n = parts.dropFirst(4).joined(separator: " ")
        return n.isEmpty ? "Workout" : n
    }
}
