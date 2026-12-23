import Foundation

/// Byte-level protocol for the KingSmith R3 (BLE name `KS-AP-RQ3`). All but the Supplement channel and the
/// Training Status meanings is FTMS, the Bluetooth standard, and the same for any treadmill that speaks it.
/// Ported from an earlier Python version; see `docs/PROTOCOL.md`.
public enum R3 {
    public static let namePrefix = "KS-AP-"

    public static let ftmsService = "1826"
    public static let feature = "2ACC"
    public static let treadmillData = "2ACD"
    public static let trainingStatus = "2AD3"
    public static let speedRange = "2AD4"
    public static let inclineRange = "2AD5"
    public static let controlPoint = "2AD9"
    public static let machineStatus = "2ADA"

    public static let supplementService = "24E2521C-F63B-48ED-85BE-C5330A00FDF7"
    public static let supplementNotify = "24E2521C-F63B-48ED-85BE-C5330B00FDF7"
    public static let supplementWrite = "24E2521C-F63B-48ED-85BE-C5330D00FDF7"

    /// The full uppercase form of a characteristic's UUID, as `PadTransport` names it.
    public static func uuid(_ s: String) -> String {
        s.count == 4 ? "0000\(s.uppercased())-0000-1000-8000-00805F9B34FB" : s.uppercased()
    }

    // Control Point opcodes
    public static let opRequestControl: UInt8 = 0x00
    public static let opSetTargetSpeed: UInt8 = 0x02
    public static let opSetTargetIncline: UInt8 = 0x03
    public static let opStartResume: UInt8 = 0x07
    public static let opStopPause: UInt8 = 0x08
    public static let opResponse: UInt8 = 0x80
    public static let resultSuccess: UInt8 = 0x01
    public static let resultFailed: UInt8 = 0x04
    public static let resultNoControl: UInt8 = 0x05

    public static func cmdRequestControl() -> Data { Data([opRequestControl]) }
    /// Start or resume: the pad counts down 3-2-1, then runs at 1.0 km/h.
    public static func cmdStart() -> Data { Data([opStartResume]) }
    /// Pause: belt ramps down, session kept. What the remote's stop button does.
    public static func cmdPause() -> Data { Data([opStopPause, 0x02]) }
    /// End the session. Only accepted while paused.
    public static func cmdStop() -> Data { Data([opStopPause, 0x01]) }
    public static func cmdSetSpeed(_ kmh: Double) -> Data {
        let v = UInt16(clamping: Int((kmh * 100).rounded()))
        return Data([opSetTargetSpeed, UInt8(v & 0xFF), UInt8(v >> 8)])
    }
    public static func cmdSetIncline(_ percent: Double) -> Data {
        let v = UInt16(bitPattern: Int16(clamping: Int((percent * 10).rounded())))
        return Data([opSetTargetIncline, UInt8(v & 0xFF), UInt8(v >> 8)])
    }

    public struct ControlResponse: Equatable {
        public let request: UInt8
        public let result: UInt8
        public var ok: Bool { result == R3.resultSuccess }
    }

    public static func parseControlResponse(_ d: Data) -> ControlResponse? {
        let b = [UInt8](d)
        guard b.count >= 3, b[0] == opResponse else { return nil }
        return ControlResponse(request: b[1], result: b[2])
    }

    // Training Status (vendor meanings)
    public static let trainingIdle: UInt8 = 0x01
    public static let trainingRunning: UInt8 = 0x0D
    public static let trainingCountdown: UInt8 = 0x0E
    public static let trainingPaused: UInt8 = 0x0F

    public static func parseTrainingState(_ d: Data) -> UInt8? {
        let b = [UInt8](d)
        return b.count >= 2 ? b[1] : nil
    }

    // Supplement channel
    public static let knownToken: [UInt8] = [0x87, 0xB4, 0x52, 0x51, 0x33]
    public static let getProperties = Data([0x72, 0x00, 0x00, 0x00, 0x72])
    public static let propMaxLimitSpeed: UInt16 = 7

    public static func suppFrame(cmd: UInt8, flags: UInt8, payload: [UInt8]) -> Data {
        var body: [UInt8] = [cmd, flags, UInt8(payload.count)] + payload
        body.append(UInt8(body.reduce(0) { ($0 + Int($1)) } & 0xFF))
        return Data(body)
    }

    public static func cmdHandshake(_ token: [UInt8] = knownToken) -> Data {
        suppFrame(cmd: 0x71, flags: 0x00, payload: token)
    }

    public struct SuppFrame {
        public let cmd: UInt8
        public let flags: UInt8
        public let payload: [UInt8]
    }

    public static func parseSuppFrame(_ d: Data) -> SuppFrame? {
        let b = [UInt8](d)
        guard b.count >= 4 else { return nil }
        let n = Int(b[2])
        guard b.count >= 3 + n else { return nil }
        return SuppFrame(cmd: b[0], flags: b[1], payload: Array(b[3..<(3 + n)]))
    }

    /// Property-list payload: repeated (uint16 LE id, uint16 LE value).
    public static func parseProperties(_ p: [UInt8]) -> [UInt16: UInt16] {
        var out: [UInt16: UInt16] = [:]
        var i = 0
        while i + 3 < p.count {
            out[UInt16(p[i]) | UInt16(p[i + 1]) << 8] = UInt16(p[i + 2]) | UInt16(p[i + 3]) << 8
            i += 4
        }
        return out
    }
}

/// One FTMS Treadmill Data notification (~1 Hz). Distance, kcal and steps only
/// count while the foot sensor detects walking.
public struct TreadmillData: Equatable {
    public var speedKmh: Double = 0
    public var distanceM: Int = 0
    public var kcal: Int = 0
    public var elapsedS: Int = 0
    public var steps: Int = 0
    public var moving: Bool { speedKmh > 0 }
    /// Which totals the treadmill sends. Some leave out the distance, and most don't count steps.
    public var hasDistance = false
    public var hasSteps = false
    /// In percent: 5 is 5 m up over 100 m. Only means something with `hasIncline`.
    public var inclinePct: Double = 0
    public var hasIncline = false

    public init(speedKmh: Double = 0, distanceM: Int = 0, kcal: Int = 0, elapsedS: Int = 0, steps: Int = 0) {
        self.speedKmh = speedKmh
        self.distanceM = distanceM
        self.kcal = kcal
        self.elapsedS = elapsedS
        self.steps = steps
    }

    /// Parses FTMS Treadmill Data including KingSmith's bit-13 step count (the R3 sends flags 0x2484).
    /// A treadmill may split a reading over several notifications, all but the last marked More Data and
    /// without a speed, so what this one leaves out is kept from `last`.
    public static func parse(_ d: Data, after last: TreadmillData = TreadmillData()) -> TreadmillData? {
        let b = [UInt8](d)
        guard b.count >= 2 else { return nil }
        let flags = Int(b[0]) | Int(b[1]) << 8
        var o = 2
        var td = last
        func u16() -> Int? { guard o + 2 <= b.count else { return nil }; defer { o += 2 }; return Int(b[o]) | Int(b[o + 1]) << 8 }
        func u24() -> Int? { guard o + 3 <= b.count else { return nil }; defer { o += 3 }; return Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 }
        if flags & 0x0001 == 0 { guard let v = u16() else { return nil }; td.speedKmh = Double(v) / 100 }
        if flags & 0x0002 != 0 { o += 2 }
        if flags & 0x0004 != 0 { guard let v = u24() else { return nil }; td.distanceM = v; td.hasDistance = true }
        if flags & 0x0008 != 0 {
            guard let v = u16() else { return nil }
            if v != 0x7FFF { td.inclinePct = Double(Int16(truncatingIfNeeded: v)) / 10; td.hasIncline = true }  // 0x7FFF: not available
            o += 2  // the ramp's angle
        }
        if flags & 0x0010 != 0 { o += 4 }
        if flags & 0x0020 != 0 { o += 1 }
        if flags & 0x0040 != 0 { o += 1 }
        if flags & 0x0080 != 0 { guard let v = u16() else { return nil }; if v != 0xFFFF { td.kcal = v }; o += 3 }  // 0xFFFF: not available
        if flags & 0x0100 != 0 { o += 1 }
        if flags & 0x0200 != 0 { o += 1 }
        if flags & 0x0400 != 0 { guard let v = u16() else { return nil }; td.elapsedS = v }
        if flags & 0x0800 != 0 { o += 2 }
        if flags & 0x1000 != 0 { o += 4 }
        if flags & 0x2000 != 0 { guard let v = u24() else { return nil }; td.steps = v; td.hasSteps = true }
        return td
    }

    /// More notifications of the same reading are on their way, the speed among them.
    public static func isPartial(_ d: Data) -> Bool { d.first.map { $0 & 0x01 != 0 } ?? false }
}

/// Heart Rate Measurement (0x2A37): beats per minute.
public func parseHeartRate(_ d: Data) -> Int? {
    let b = [UInt8](d)
    guard b.count >= 2 else { return nil }
    if b[0] & 0x01 != 0 {
        guard b.count >= 3 else { return nil }
        return Int(b[1]) | Int(b[2]) << 8
    }
    return Int(b[1])
}

/// Steps per minute from a cumulative step counter, over a sliding window.
public struct CadenceEstimator {
    public var window: TimeInterval = 10
    private var samples: [(TimeInterval, Int)] = []
    public init() {}

    public mutating func update(t: TimeInterval, steps: Int, moving: Bool) -> Int {
        guard moving else { samples.removeAll(); return 0 }
        if let last = samples.last, steps < last.1 { samples.removeAll() }
        samples.append((t, steps))
        while let first = samples.first, t - first.0 > window { samples.removeFirst() }
        guard samples.count >= 2, let a = samples.first, let b = samples.last, b.0 > a.0 else { return 0 }
        return Int((Double(b.1 - a.1) * 60 / (b.0 - a.0)).rounded())
    }
}
