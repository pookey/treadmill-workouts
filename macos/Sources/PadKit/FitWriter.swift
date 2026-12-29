import Foundation

/// Minimal FIT activity encoder for a run on a treadmill or outside: file_id, timer events, one
/// record per sample, one lap per workout step, a session and an activity.
/// Ported from an earlier Python version.
public enum Fit {
    static let epoch: TimeInterval = 631_065_600  // 1989-12-31T00:00:00Z

    public struct Sample: Equatable {
        public var time: Date
        public var distanceM: Double
        public var speedKmh: Double
        public var cadenceSpm: Int
        public var heartRate: Int?
        /// In percent. Nil without one, or when it isn't known.
        public var inclinePct: Double?
        /// Where you were, on a workout done outside.
        public var place: GeoPoint?
        public init(time: Date, distanceM: Double, speedKmh: Double, cadenceSpm: Int = 0, heartRate: Int? = nil, inclinePct: Double? = nil,
                    place: GeoPoint? = nil) {
            self.place = place
            self.time = time; self.distanceM = distanceM; self.speedKmh = speedKmh
            self.cadenceSpm = cadenceSpm; self.heartRate = heartRate; self.inclinePct = inclinePct
        }
    }

    public struct Lap: Equatable {
        public var start: Date
        public var end: Date
        public var startDistanceM: Double
        public var endDistanceM: Double
        public var kcal: Int
        public var maxSpeedKmh: Double
        public init(start: Date, end: Date, startDistanceM: Double, endDistanceM: Double, kcal: Int = 0, maxSpeedKmh: Double = 0) {
            self.start = start; self.end = end; self.startDistanceM = startDistanceM
            self.endDistanceM = endDistanceM; self.kcal = kcal; self.maxSpeedKmh = maxSpeedKmh
        }
    }

    public struct Activity {
        public var start: Date
        public var samples: [Sample] = []
        public var laps: [Lap] = []
        public var kcal = 0
        public var steps = 0
        public var timerSeconds: Double?
        /// Done outside, not on a treadmill.
        public var outdoor = false
        public init(start: Date) { self.start = start }

        /// Metres climbed, or nil if the treadmill has no incline.
        public var ascentM: Double? { ascent(from: .distantPast, to: .distantFuture) }
        func ascent(from t0: Date, to t1: Date) -> Double? {
            guard samples.contains(where: { $0.inclinePct != nil }) else { return nil }
            return zip(samples, samples.dropFirst()).reduce(0) { sum, p in
                guard p.1.time > t0, p.1.time <= t1 else { return sum }
                return sum + Fit.climb(p.1.distanceM - p.0.distanceM, p.1.inclinePct)
            }
        }
    }

    /// Metres climbed over `distanceM` metres of belt.
    static func climb(_ distanceM: Double, _ inclinePct: Double?) -> Double { max(0, distanceM) * max(0, inclinePct ?? 0) / 100 }

    // base types
    enum Base: UInt8 { case enumT = 0x00, uint8 = 0x02, sint16 = 0x83, uint16 = 0x84, sint32 = 0x85, uint32 = 0x86, uint32z = 0x8C
        var size: Int { switch self { case .enumT, .uint8: 1; case .sint16, .uint16: 2; case .sint32, .uint32, .uint32z: 4 } }
        var invalid: UInt64 { switch self { case .enumT, .uint8: 0xFF; case .sint16: 0x7FFF; case .uint16: 0xFFFF; case .sint32: 0x7FFF_FFFF; case .uint32: 0xFFFF_FFFF; case .uint32z: 0 } }
    }

    typealias Field = (name: String, num: UInt8, base: Base, scale: Double)

    static let fileId = 0, session = 18, lap = 19, record = 20, event = 21, activity = 34
    static let layouts: [Int: [Field]] = [
        fileId: [("type", 0, .enumT, 1), ("manufacturer", 1, .uint16, 1), ("product", 2, .uint16, 1),
                 ("serial_number", 3, .uint32z, 1), ("time_created", 4, .uint32, 1)],
        event: [("timestamp", 253, .uint32, 1), ("event", 0, .enumT, 1), ("event_type", 1, .enumT, 1)],
        record: [("timestamp", 253, .uint32, 1), ("distance", 5, .uint32, 100), ("speed", 6, .uint16, 1000),
                 ("cadence", 4, .uint8, 1), ("heart_rate", 3, .uint8, 1), ("grade", 9, .sint16, 100)],
        lap: [("timestamp", 253, .uint32, 1), ("message_index", 254, .uint16, 1), ("event", 0, .enumT, 1),
              ("event_type", 1, .enumT, 1), ("start_time", 2, .uint32, 1), ("total_elapsed_time", 7, .uint32, 1000),
              ("total_timer_time", 8, .uint32, 1000), ("total_distance", 9, .uint32, 100),
              ("total_calories", 11, .uint16, 1), ("avg_speed", 13, .uint16, 1000), ("max_speed", 14, .uint16, 1000),
              ("avg_heart_rate", 15, .uint8, 1), ("max_heart_rate", 16, .uint8, 1), ("sport", 25, .enumT, 1),
              ("sub_sport", 39, .enumT, 1), ("total_ascent", 21, .uint16, 1)],
        session: [("timestamp", 253, .uint32, 1), ("message_index", 254, .uint16, 1), ("event", 0, .enumT, 1),
                  ("event_type", 1, .enumT, 1), ("start_time", 2, .uint32, 1), ("sport", 5, .enumT, 1),
                  ("sub_sport", 6, .enumT, 1), ("total_elapsed_time", 7, .uint32, 1000),
                  ("total_timer_time", 8, .uint32, 1000), ("total_distance", 9, .uint32, 100),
                  ("total_strides", 10, .uint32, 1), ("total_calories", 11, .uint16, 1),
                  ("avg_speed", 14, .uint16, 1000), ("max_speed", 15, .uint16, 1000),
                  ("avg_heart_rate", 16, .uint8, 1), ("max_heart_rate", 17, .uint8, 1),
                  ("first_lap_index", 25, .uint16, 1), ("num_laps", 26, .uint16, 1), ("total_ascent", 22, .uint16, 1)],
        activity: [("timestamp", 253, .uint32, 1), ("total_timer_time", 0, .uint32, 1000), ("num_sessions", 1, .uint16, 1),
                   ("type", 2, .enumT, 1), ("event", 3, .enumT, 1), ("event_type", 4, .enumT, 1),
                   ("local_timestamp", 5, .uint32, 1)],
    ]

    /// A record outside: where you were instead of a gradient. Not in treadmill files.
    static let outdoorRecord: [Field] = layouts[record]!.filter { $0.name != "grade" }
        + [("position_lat", 0, .sint32, semicircles), ("position_long", 1, .sint32, semicircles), ("altitude", 2, .uint16, 5)]
    /// FIT's unit for coordinates: 2^31 to 180 degrees.
    static let semicircles = 2_147_483_648.0 / 180
    /// FIT heights count from 500 m below sea level.
    static let altitudeOffset = 500.0

    static func crc16(_ data: [UInt8], _ start: UInt16 = 0) -> UInt16 {
        let table: [UInt16] = [0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
                               0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400]
        var crc = start
        for byte in data {
            var tmp = table[Int(crc & 0xF)]
            crc = (crc >> 4) & 0x0FFF
            crc = crc ^ tmp ^ table[Int(byte & 0xF)]
            tmp = table[Int(crc & 0xF)]
            crc = (crc >> 4) & 0x0FFF
            crc = crc ^ tmp ^ table[Int((byte >> 4) & 0xF)]
        }
        return crc
    }

    static func ts(_ d: Date) -> Double { (d.timeIntervalSince1970 - epoch).rounded(.down) }

    struct Encoder {
        var buf: [UInt8] = []
        var local: [Int: UInt8] = [:]

        mutating func put(_ v: UInt64, _ size: Int) { for i in 0..<size { buf.append(UInt8((v >> (8 * UInt64(i))) & 0xFF)) } }

        mutating func message(_ global: Int, _ values: [String: Double?], layout: [Field]? = nil) {
            let layout = layout ?? Fit.layouts[global]!
            if local[global] == nil {
                let l = UInt8(local.count)
                local[global] = l
                buf += [0x40 | l, 0, 0]
                put(UInt64(global), 2)
                buf.append(UInt8(layout.count))
                for f in layout { buf += [f.num, UInt8(f.base.size), f.base.rawValue] }
            }
            buf.append(local[global]!)
            for f in layout {
                var raw = f.base.invalid
                if let maybe = values[f.name], let v = maybe, f.base == .sint16 {
                    raw = UInt64(UInt16(bitPattern: Int16(max(-32768, min(32766, (v * f.scale).rounded())))))
                } else if let maybe = values[f.name], let v = maybe, f.base == .sint32 {
                    raw = UInt64(UInt32(bitPattern: Int32(max(-2_147_483_648, min(2_147_483_646, (v * f.scale).rounded())))))
                } else if let maybe = values[f.name], let v = maybe {
                    let maxValid = f.base == .uint32z ? f.base.invalid : f.base.invalid - 1
                    let hi = f.base == .uint32z ? UInt64(0xFFFF_FFFF) : maxValid
                    raw = UInt64(max(0, min(Double(hi), (v * f.scale).rounded())))
                }
                put(raw, f.base.size)
            }
        }

        func finish() -> Data {
            var header: [UInt8] = [14, 0x20]
            header += [UInt8(2132 & 0xFF), UInt8(2132 >> 8)]
            let n = UInt32(buf.count)
            header += [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8(n >> 24)]
            header += Array(".FIT".utf8)
            let hc = Fit.crc16(header)
            header += [UInt8(hc & 0xFF), UInt8(hc >> 8)]
            let body = header + buf
            let c = Fit.crc16(body)
            return Data(body + [UInt8(c & 0xFF), UInt8(c >> 8)])
        }
    }

    public static func encode(_ a: Activity) -> Data {
        let end = ([a.start] + a.samples.map(\.time) + a.laps.map(\.end)).max()!
        let elapsed = end.timeIntervalSince(a.start)
        let timer = a.timerSeconds ?? elapsed
        let distance = a.samples.last?.distanceM ?? 0
        let maxSpeed = a.samples.map(\.speedKmh).max() ?? 0
        let laps = a.laps.isEmpty ? [Lap(start: a.start, end: end, startDistanceM: 0, endDistanceM: distance, kcal: a.kcal, maxSpeedKmh: maxSpeed)] : a.laps

        func hrStats(_ t0: Date, _ t1: Date) -> (Double?, Double?) {
            let hrs = a.samples.filter { $0.time >= t0 && $0.time <= t1 }.compactMap(\.heartRate).filter { $0 > 0 }
            guard !hrs.isEmpty else { return (nil, nil) }
            return (Double(hrs.reduce(0, +)) / Double(hrs.count), Double(hrs.max()!))
        }

        var e = Encoder()
        e.message(fileId, ["type": 4, "manufacturer": 255, "product": 1, "serial_number": 1, "time_created": ts(a.start)])
        e.message(event, ["timestamp": ts(a.start), "event": 0, "event_type": 0])
        let subSport: Double = a.outdoor ? 0 : 1  // generic, treadmill
        for s in a.samples {
            let place = s.place.flatMap { $0.hAcc >= 0 ? $0 : nil }
            e.message(record, ["timestamp": ts(s.time), "distance": s.distanceM, "speed": s.speedKmh / 3.6,
                               "cadence": s.cadenceSpm > 0 ? Double(s.cadenceSpm) / 2 : nil,  // FIT running cadence: strides/min
                               "heart_rate": s.heartRate.map(Double.init), "grade": s.inclinePct,
                               "position_lat": place?.lat, "position_long": place?.lon,
                               "altitude": place.flatMap { $0.vAcc >= 0 ? $0.alt + altitudeOffset : nil }],
                      layout: a.outdoor ? outdoorRecord : nil)
        }
        e.message(event, ["timestamp": ts(end), "event": 0, "event_type": 4])
        for (i, lap) in laps.enumerated() {
            let dur = lap.end.timeIntervalSince(lap.start)
            let dist = lap.endDistanceM - lap.startDistanceM
            let (avgHr, maxHr) = hrStats(lap.start, lap.end)
            e.message(Fit.lap, ["timestamp": ts(lap.end), "message_index": Double(i), "event": 9, "event_type": 1,
                                "start_time": ts(lap.start), "total_elapsed_time": dur, "total_timer_time": dur,
                                "total_distance": dist, "total_calories": Double(lap.kcal),
                                "avg_speed": dur > 0 ? dist / dur : 0, "max_speed": lap.maxSpeedKmh / 3.6,
                                "avg_heart_rate": avgHr, "max_heart_rate": maxHr, "sport": 1, "sub_sport": subSport,
                                "total_ascent": a.ascent(from: lap.start, to: lap.end)])
        }
        let (avgHr, maxHr) = hrStats(a.start, end)
        e.message(session, ["timestamp": ts(end), "message_index": 0, "event": 8, "event_type": 1,
                            "start_time": ts(a.start), "sport": 1, "sub_sport": subSport, "total_elapsed_time": elapsed,
                            "total_timer_time": timer, "total_distance": distance,
                            "total_strides": a.steps >= 2 ? Double(a.steps / 2) : nil, "total_calories": Double(a.kcal),
                            "avg_speed": timer > 0 ? distance / timer : 0, "max_speed": maxSpeed / 3.6,
                            "avg_heart_rate": avgHr, "max_heart_rate": maxHr, "first_lap_index": 0,
                            "num_laps": Double(laps.count), "total_ascent": a.ascentM])
        let offset = Double(TimeZone.current.secondsFromGMT(for: end))
        e.message(activity, ["timestamp": ts(end), "total_timer_time": timer, "num_sessions": 1, "type": 0,
                             "event": 26, "event_type": 1, "local_timestamp": ts(end) + offset])
        return e.finish()
    }

    /// Writes `<dir>/<yyyy-MM-dd-HHmm>-<name>.fit` and returns its URL.
    public static func save(_ a: Activity, to dir: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        let safe = String(name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let url = dir.appendingPathComponent("\(f.string(from: a.start))-\(safe.isEmpty ? "walk" : safe).fit")
        try encode(a).write(to: url)
        return url
    }
}
