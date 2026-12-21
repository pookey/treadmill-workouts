import Foundation

/// A finished session as the Mac hands it to the iPhone app, which writes it to Apple Health.
/// Saved as JSON in the iCloud Drive folder "Walking pad/Sessions".
public struct HealthSession: Codable, Identifiable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public var t: Date
        public var value: Double
        public init(t: Date, value: Double) { self.t = t; self.value = value }
    }

    public struct Lap: Codable, Equatable, Sendable {
        public var start: Date
        public var end: Date
        public init(start: Date, end: Date) { self.start = start; self.end = end }
    }

    public var id: UUID
    public var name: String
    public var start: Date
    public var end: Date
    public var activeSeconds: Double
    public var distanceM: Double
    public var kcal: Double
    public var steps: Int
    /// Cumulative distance in metres, about every 10 s.
    public var distance: [Point]
    public var heartRate: [Point]
    public var laps: [Lap]
    /// True when the Apple Watch app recorded this session as its own workout, so it is already in
    /// Apple Health and the iPhone importer must skip it. Missing in files from older versions.
    public var watchRecorded: Bool?

    public var averageSpeedKmh: Double { activeSeconds > 0 ? distanceM / activeSeconds * 3.6 : 0 }
    /// Running if the average pace was faster than 7 km/h, otherwise walking.
    public var isRun: Bool { averageSpeedKmh >= 7 }

    public init(activity a: Fit.Activity, name: String, id: UUID = UUID(), watchRecorded: Bool = false) {
        self.id = id
        self.watchRecorded = watchRecorded ? true : nil
        self.name = name
        start = a.start
        end = ([a.start] + a.samples.map(\.time) + a.laps.map(\.end)).max()!
        activeSeconds = a.timerSeconds ?? end.timeIntervalSince(start)
        distanceM = a.samples.last?.distanceM ?? 0
        kcal = Double(a.kcal)
        steps = a.steps
        var dist: [Point] = []
        for s in a.samples where dist.last.map({ s.time.timeIntervalSince($0.t) >= 10 }) ?? true {
            dist.append(Point(t: s.time, value: s.distanceM))
        }
        if let last = a.samples.last, dist.last?.t != last.time { dist.append(Point(t: last.time, value: last.distanceM)) }
        distance = dist
        heartRate = a.samples.compactMap { s in s.heartRate.map { Point(t: s.time, value: Double($0)) } }
        laps = a.laps.map { Lap(start: $0.start, end: $0.end) }
    }

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Distance gained between consecutive points: (from, to, metres), skipping zero gaps.
    public var distanceIntervals: [(Date, Date, Double)] {
        zip(distance, distance.dropFirst()).compactMap { a, b in
            let d = b.value - a.value
            return d > 0 && b.t > a.t ? (a.t, b.t, d) : nil
        }
    }
}
