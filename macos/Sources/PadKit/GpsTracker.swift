import Foundation

/// Turns GPS readings into distance and speed. Pure, so it can be tested.
///
/// The receiver's own speed (Doppler) is far steadier than the difference between two positions, so the distance
/// is that speed over time where there is one. Otherwise it's how far the average of the last few positions has
/// moved, once that's more than the GPS wanders by itself. A gap, such as a tunnel, counts as a straight line.
struct GpsTracker {
    static let routeAccuracy = 50.0
    /// Worse than this isn't used for the distance while there have been better ones.
    static let goodAccuracy = 25.0
    /// Metres per second. Nobody runs faster, so it's a bad reading.
    static let topSpeed = 12.0
    static let speedWindow = 8.0
    /// Between readings with a speed no further apart than this, you were going at their average.
    static let bridge = 15.0
    /// The speed isn't known any more this long after the last reading.
    static let stale = 8.0

    private(set) var distanceM = 0.0
    private var seen = Date.distantPast
    private var last: GeoPoint?
    /// The last reading with a speed, and the distance up to it.
    private var moving: (t: Date, v: Double, distanceM: Double)?
    private var goodAt = Date.distantPast
    /// Counted up to here.
    private var anchor: GeoPoint?
    /// Positions of the last 10 s that had to do without a speed.
    private var recent: [GeoPoint] = []
    private var speeds: [(t: Date, v: Double)] = []
    /// Readings somewhere else entirely. If they keep agreeing, it was the earlier ones that were wrong.
    private var strays: (count: Int, last: GeoPoint)?

    /// After a pause: nothing is counted from before it.
    mutating func restart() {
        let d = distanceM
        self = GpsTracker()
        distanceM = d
    }

    private static func tooFast(_ a: GeoPoint, _ b: GeoPoint) -> Bool {
        let dt = max(b.t.timeIntervalSince(a.t), 0.1)
        return a.distance(to: b) - a.hAcc - b.hAcc > topSpeed * dt
    }

    /// Whether the reading is good enough for the route.
    mutating func add(_ p: GeoPoint, speed: Double?) -> Bool {
        guard p.hAcc >= 0, p.hAcc <= Self.routeAccuracy, p.lat.isFinite, p.lon.isFinite, p.t > seen else { return false }
        seen = p.t
        if let l = last, Self.tooFast(l, p) {
            let agrees = strays.map { !Self.tooFast($0.last, p) } ?? false
            strays = (agrees ? strays!.count + 1 : 1, p)
            guard strays!.count >= 5 else { return false }
            anchor = nil
            recent = []
        }
        strays = nil

        let v = speed.flatMap { $0 >= 0 && $0 <= Self.topSpeed ? $0 : nil }
        if let v { speeds.append((p.t, v)) }
        speeds.removeAll { p.t.timeIntervalSince($0.t) > Self.speedWindow }
        last = p
        let vague = p.hAcc > Self.goodAccuracy && p.t.timeIntervalSince(goodAt) < 30
        if p.hAcc <= Self.goodAccuracy { goodAt = p.t }

        // The speed is good even where the position is vague.
        if let v {
            let moved = anchor.map { ($0.distance(to: p), max($0.hAcc, p.hAcc)) }
            if let m = moving, p.t.timeIntervalSince(m.t) <= Self.bridge {
                distanceM = max(distanceM, m.distanceM + (v + m.v) / 2 * p.t.timeIntervalSince(m.t))
            } else if let (d, acc) = moved, v >= 0.5 || d >= max(10, 2.5 * acc) {
                distanceM += d
            }
            moving = (p.t, v, distanceM)
            anchor = p
            recent = [p]
            return true
        }
        guard !vague else { return true }
        guard let from = anchor else { anchor = p; recent = [p]; return true }
        recent.append(p)
        recent.removeAll { p.t.timeIntervalSince($0.t) > 10 }
        let few = recent.filter { p.t.timeIntervalSince($0.t) < 5 }
        var mean = p
        mean.lat = few.reduce(0) { $0 + $1.lat } / Double(few.count)
        mean.lon = few.reduce(0) { $0 + $1.lon } / Double(few.count)
        let moved = from.distance(to: mean)
        if moved >= max(10, 2.5 * max(p.hAcc, from.hAcc) / Double(few.count).squareRoot()) {
            distanceM += moved
            anchor = mean
        }
        return true
    }

    /// Metres per second, smoothed. Nil when it isn't known.
    func speed(at now: Date) -> (v: Double, doppler: Bool)? {
        if let l = speeds.last, now.timeIntervalSince(l.t) < Self.stale {
            return (speeds.reduce(0) { $0 + $1.v } / Double(speeds.count), true)
        }
        // A straight line through the last positions against time: its slope is the speed.
        guard recent.count >= 4, let a = recent.first, let b = recent.last, b.t.timeIntervalSince(a.t) >= 5,
              now.timeIntervalSince(b.t) < Self.stale else { return nil }
        let ts = recent.map { $0.t.timeIntervalSince(a.t) }
        let mid = ts.reduce(0, +) / Double(ts.count)
        let spread = ts.reduce(0) { $0 + ($1 - mid) * ($1 - mid) }
        func slope(_ x: (GeoPoint) -> Double) -> Double { zip(ts, recent).reduce(0) { $0 + ($1.0 - mid) * x($1.1) } / spread }
        let north = slope { ($0.lat - a.lat) * 111_195 }
        let east = slope { ($0.lon - a.lon) * 111_195 * cos(a.lat * .pi / 180) }
        let v = (north * north + east * east).squareRoot()
        return (v < 0.4 ? 0 : min(v, Self.topSpeed), false)
    }
}
