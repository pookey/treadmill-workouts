import Foundation

public enum PadKind: Sendable {
    /// The KingSmith R3: a speed limit that follows its handle, a step count, a remote, and a STOP that it
    /// refuses while the belt moves.
    case r3
    /// Any other treadmill that speaks FTMS, the Bluetooth standard. Nothing is taken for granted.
    case generic
}

/// The speeds a treadmill can be set to (its Supported Speed Range).
public struct SpeedRange: Codable, Equatable, Sendable {
    public var minKmh: Double
    public var maxKmh: Double
    public var stepKmh: Double
    public init(minKmh: Double = 1, maxKmh: Double = 12, stepKmh: Double = 0.1) {
        self.minKmh = minKmh; self.maxKmh = maxKmh; self.stepKmh = stepKmh
    }

    /// The characteristic's bytes: three uint16 LE in 0.01 km/h. Nil if they make no sense.
    public init?(_ d: Data) {
        let b = [UInt8](d)
        guard b.count >= 4 else { return nil }
        func v(_ i: Int) -> Double { Double(Int(b[i]) | Int(b[i + 1]) << 8) / 100 }
        guard v(2) > v(0), v(2) >= 1, v(2) <= 40 else { return nil }
        let step = b.count >= 6 ? v(4) : 0
        self.init(minKmh: v(0), maxKmh: v(2), stepKmh: step > 0 && step <= 1 ? step : 0.1)
    }

    /// The nearest speed the treadmill takes, no faster than `top`.
    public func nearest(_ kmh: Double, top: Double) -> Double {
        let v = min(max(kmh, minKmh), max(top, minKmh))
        guard stepKmh > 0.1 + 1e-9 else { return (v * 10).rounded() / 10 }
        var n = ((v - minKmh) / stepKmh).rounded()
        if minKmh + n * stepKmh > max(top, minKmh) + 1e-6 { n -= 1 }
        return ((minKmh + n * stepKmh) * 100).rounded() / 100
    }
}

/// The inclines a treadmill can be set to, in percent (its Supported Inclination Range).
public struct InclineRange: Codable, Equatable, Sendable {
    public var minPct: Double
    public var maxPct: Double
    public var stepPct: Double
    public init(minPct: Double = 0, maxPct: Double = 15, stepPct: Double = 0.5) {
        self.minPct = minPct; self.maxPct = maxPct; self.stepPct = stepPct
    }

    /// The characteristic's bytes: lowest and highest as sint16 LE, then the step as uint16 LE, all in 0.1 %.
    /// Nil if it has no incline (the R3 sends zeros) or they make no sense.
    public init?(_ d: Data) {
        let b = [UInt8](d)
        guard b.count >= 4 else { return nil }
        func v(_ i: Int) -> Double { Double(Int16(truncatingIfNeeded: Int(b[i]) | Int(b[i + 1]) << 8)) / 10 }
        guard v(2) > v(0), v(2) > 0, v(2) <= 50, v(0) >= -20 else { return nil }
        let step = b.count >= 6 ? v(4) : 0
        self.init(minPct: v(0), maxPct: v(2), stepPct: step > 0 && step <= 5 ? step : 0.5)
    }

    /// The nearest incline the treadmill takes.
    public func nearest(_ pct: Double) -> Double {
        let v = min(max(pct, minPct), maxPct)
        var n = ((v - minPct) / stepPct).rounded()
        if minPct + n * stepPct > maxPct + 1e-6 { n -= 1 }
        return ((minPct + n * stepPct) * 10).rounded() / 10
    }
}

/// How `PadClient` reaches a pad: Bluetooth in the apps (`BluetoothPad`), or `SimulatedPad`.
/// Characteristics are named by the uppercase UUID strings in `R3`.
@MainActor
public protocol PadTransport: AnyObject {
    /// Set by the client before `open()`; tell it about connections and notifications.
    var client: PadClient? { get set }
    /// What it reaches: decides how the belt is stopped, and what else to expect of it.
    var kind: PadKind { get }
    /// Start looking for the pad, and keep reconnecting to it.
    func open()
    func write(_ data: Data, to characteristic: String)
    func read(_ characteristic: String)
    /// True: disconnect and stop looking. False: look again.
    func setHeld(_ held: Bool)
    /// Restart the search now, if there is no connection.
    func lookNow()
    /// Drop the connection and set it up again (the pad isn't sending data).
    func reconnect()
}
