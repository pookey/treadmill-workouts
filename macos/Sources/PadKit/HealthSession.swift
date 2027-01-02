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
    /// Cumulative distance in metres, about every 5 s.
    public var distance: [Point]
    /// Cumulative steps, about every 10 s: the pad's cadence, scaled to its step count. Missing in older files.
    public var stepCount: [Point]?
    public var heartRate: [Point]
    public var laps: [Lap]
    /// True when the Apple Watch app recorded this session as its own workout, so it is already in
    /// Apple Health and the iPhone importer must skip it. Missing in files from older versions.
    public var watchRecorded: Bool?
    /// Metres climbed. Missing without an incline, and in files from older versions.
    public var ascentM: Double?
    /// Done outside. Missing for a treadmill, and in files from older versions.
    public var outdoor: Bool?
    /// The time-in-zone goal it was done with, and how far you got. Missing for one done by the clock.
    public var zoneGoal: ZoneGoal?
    /// The way you went, oldest first. Only outside.
    public var route: [GeoPoint]? {
        get { path?.points }
        set { path = newValue.map(RoutePath.init) }
    }
    private var path: RoutePath?

    private enum CodingKeys: String, CodingKey {
        case id, name, start, end, activeSeconds, distanceM, kcal, steps, distance, stepCount, heartRate, laps
        case watchRecorded, ascentM, outdoor, zoneGoal, path = "route"
    }

    public var averageSpeedKmh: Double { activeSeconds > 0 ? distanceM / activeSeconds * 3.6 : 0 }
    /// Running if the average pace was faster than 7 km/h, otherwise walking.
    public var isRun: Bool { averageSpeedKmh >= 7 }

    public init(activity a: Fit.Activity, name: String, id: UUID = UUID(), watchRecorded: Bool = false) {
        self.id = id
        self.watchRecorded = watchRecorded ? true : nil
        self.name = name
        start = a.start
        end = ([a.start] + a.samples.map(\.time) + a.laps.map(\.end)).max()!
        // Never more than start to end: older versions counted skipped steps as time walked.
        activeSeconds = min(a.timerSeconds ?? .infinity, end.timeIntervalSince(start))
        distanceM = a.samples.last?.distanceM ?? 0
        kcal = Double(a.kcal)
        steps = a.steps
        ascentM = a.ascentM
        outdoor = a.outdoor ? true : nil
        // A reading can last over several samples: keep it once, and only if it's valid.
        var places: [GeoPoint] = []
        for p in a.samples.compactMap(\.place) where p.hAcc >= 0 && places.last.map({ p.t > $0.t }) ?? true { places.append(p) }
        path = places.isEmpty ? nil : RoutePath(places)
        var dist: [Point] = []
        for s in a.samples where dist.last.map({ s.time.timeIntervalSince($0.t) >= 5 }) ?? true {
            dist.append(Point(t: s.time, value: s.distanceM))
        }
        if let last = a.samples.last, dist.last?.t != last.time { dist.append(Point(t: last.time, value: last.distanceM)) }
        distance = dist
        stepCount = Self.cumulativeSteps(a)
        heartRate = a.samples.compactMap { s in s.heartRate.map { Point(t: s.time, value: Double($0)) } }
        laps = a.laps.map { Lap(start: $0.start, end: $0.end) }
    }

    /// "2026-12-21-183000-1A2B3C4D.json": sorts by date, and the same session always gets the same name.
    public var fileName: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return "\(f.string(from: start))-\(id.uuidString.prefix(8)).json"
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
    public var distanceIntervals: [(Date, Date, Double)] { Self.intervals(distance) }

    /// Steps taken between consecutive points: (from, to, steps), skipping zero gaps.
    public var stepIntervals: [(Date, Date, Double)] { Self.intervals(stepCount ?? []) }

    /// Active energy spread over the distance intervals in proportion to distance, so the
    /// calories follow the effort. One interval for the whole session without distance.
    public var energyIntervals: [(Date, Date, Double)] {
        guard kcal > 0 else { return [] }
        let d = distanceIntervals
        let total = d.reduce(0) { $0 + $1.2 }
        guard total > 0 else { return [(start, max(end, start), kcal)] }
        return d.map { ($0.0, $0.1, kcal * $0.2 / total) }
    }

    static func intervals(_ points: [Point]) -> [(Date, Date, Double)] {
        zip(points, points.dropFirst()).compactMap { a, b in
            let d = b.value - a.value
            return d > 0 && b.t > a.t ? (a.t, b.t, d) : nil
        }
    }

    /// Steps over time from the per-second cadence, scaled so they add up to the pad's step count.
    static func cumulativeSteps(_ a: Fit.Activity) -> [Point]? {
        guard a.samples.count >= 2 else { return nil }
        var raw: [(Date, Double)] = [(a.samples[0].time, 0)]
        var total = 0.0
        for (p, s) in zip(a.samples, a.samples.dropFirst()) {
            let dt = min(max(s.time.timeIntervalSince(p.time), 0), 5)  // don't count across pauses
            if s.speedKmh > 0.3 { total += Double(s.cadenceSpm) * dt / 60 }
            raw.append((s.time, total))
        }
        let target = a.steps > 0 ? Double(a.steps) : total
        guard total > 0, target > 0 else { return nil }
        let scale = target / total
        var out: [Point] = []
        for (t, v) in raw where out.last.map({ t.timeIntervalSince($0.t) >= 10 }) ?? true {
            out.append(Point(t: t, value: (v * scale).rounded()))
        }
        if let last = raw.last, out.last?.t != last.0 { out.append(Point(t: last.0, value: target)) }
        return out
    }
}

extension GeoPoint {
    /// As precise as GPS can be (0.1 m, 0.1 s), to keep files small.
    var rounded: GeoPoint {
        func r(_ v: Double, _ k: Double) -> Double { (v * k).rounded() / k }
        return GeoPoint(t: Date(timeIntervalSince1970: r(t.timeIntervalSince1970, 10)), lat: r(lat, 1e6), lon: r(lon, 1e6),
                        alt: r(alt, 10), hAcc: r(hAcc, 10), vAcc: r(vAcc, 10))
    }
}

/// A route in a session file: one string, "time,lat,lon,alt,hAcc,vAcc;…" with the time in seconds since 1970.
/// As JSON objects an hour outside would be over half a megabyte; this is about a third of that.
struct RoutePath: Codable, Equatable, Sendable {
    var points: [GeoPoint]
    init(_ points: [GeoPoint]) { self.points = points.map(\.rounded) }

    init(from d: Decoder) throws {
        // A damaged point is left out, rather than losing the workout.
        points = try d.singleValueContainer().decode(String.self).split(separator: ";").compactMap { s in
            let v = s.split(separator: ",").compactMap { Double($0) }
            guard v.count == 6 else { return nil }
            return GeoPoint(t: Date(timeIntervalSince1970: v[0]), lat: v[1], lon: v[2], alt: v[3], hAcc: v[4], vAcc: v[5])
        }
    }

    func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        // Rounded again: a Date counts from 2001, so its seconds since 1970 can come back as ….0999999.
        try c.encode(points.map { p in
            "\((p.t.timeIntervalSince1970 * 10).rounded() / 10),\(p.lat),\(p.lon),\(p.alt),\(p.hAcc),\(p.vAcc)"
        }.joined(separator: ";"))
    }
}
