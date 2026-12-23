import Foundation

extension Fit {
    /// Reads back a FIT file this app wrote (`encode`), for workouts from before the history was kept.
    /// Nil for anything else, or a damaged file.
    public static func decode(_ d: Data) -> Activity? {
        let b = [UInt8](d)
        guard b.count > 16, b[0] == 14, Array(b[8..<12]) == Array(".FIT".utf8), crc16(b) == 0 else { return nil }
        let end = b.count - 2
        var defs: [UInt8: (global: Int, fields: [(num: UInt8, size: Int)])] = [:]
        var records: [[UInt8: UInt64]] = []
        var lapMsgs: [[UInt8: UInt64]] = []
        var total: [UInt8: UInt64] = [:]
        var i = 14
        while i < end {
            let h = b[i]; i += 1
            if h & 0x40 != 0 {
                guard i + 5 <= end else { return nil }
                let global = Int(b[i + 2]) | Int(b[i + 3]) << 8
                let n = Int(b[i + 4])
                i += 5
                guard i + 3 * n <= end else { return nil }
                defs[h & 0x0F] = (global, (0..<n).map { (b[i + 3 * $0], Int(b[i + 3 * $0 + 1])) })
                i += 3 * n
            } else {
                guard let def = defs[h & 0x0F] else { return nil }
                var v: [UInt8: UInt64] = [:]
                for f in def.fields {
                    guard i + f.size <= end, f.size <= 8 else { return nil }
                    var x: UInt64 = 0
                    for k in 0..<f.size { x |= UInt64(b[i + k]) << (8 * UInt64(k)) }
                    // All ones: no value.
                    if x != (f.size == 8 ? .max : (1 << (8 * UInt64(f.size))) - 1) { v[f.num] = x }
                    i += f.size
                }
                switch def.global {
                case record: records.append(v)
                case lap: lapMsgs.append(v)
                case session: total = v
                default: break
                }
            }
        }
        func num(_ global: Int, _ name: String) -> UInt8 { layouts[global]!.first { $0.name == name }!.num }
        func date(_ x: UInt64?) -> Date? { x.map { Date(timeIntervalSince1970: epoch + Double($0)) } }
        guard let start = date(total[num(session, "start_time")]) else { return nil }
        var a = Activity(start: start)
        a.samples = records.compactMap { r in
            guard let t = date(r[253]) else { return nil }
            return Sample(time: t, distanceM: Double(r[num(record, "distance")] ?? 0) / 100,
                          speedKmh: Double(r[num(record, "speed")] ?? 0) / 1000 * 3.6,
                          cadenceSpm: Int(r[num(record, "cadence")] ?? 0) * 2,
                          heartRate: r[num(record, "heart_rate")].map(Int.init),
                          inclinePct: r[num(record, "grade")].flatMap { $0 == 0x7FFF ? nil : Double(Int16(truncatingIfNeeded: $0)) / 100 })
        }
        a.laps = lapMsgs.compactMap { l in
            guard let s = date(l[num(lap, "start_time")]), let e = date(l[253]) else { return nil }
            return Lap(start: s, end: e, startDistanceM: 0, endDistanceM: Double(l[num(lap, "total_distance")] ?? 0) / 100)
        }
        a.kcal = Int(total[num(session, "total_calories")] ?? 0)
        a.steps = Int(total[num(session, "total_strides")] ?? 0) * 2
        a.timerSeconds = total[num(session, "total_timer_time")].map { Double($0) / 1000 }
        return a
    }
}
