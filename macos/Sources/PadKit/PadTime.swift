import Foundation

/// The clock the pad client and the workout runner go by. Tests speed it up, so a scenario with a minute
/// of walking and several timeouts takes a second or two; the apps never touch `scale`.
@MainActor
public enum PadTime {
    private static let origin = Date()
    static var scale = 1.0 {
        willSet { base = now; realBase = Date() }
    }
    private static var base = origin
    private static var realBase = origin

    public static var now: Date { base.addingTimeInterval(Date().timeIntervalSince(realBase) * scale) }

    public static func sleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds / scale) * 1e9))
    }

    /// Checks `pred` until it holds or `timeout` seconds pass. Returns whether it held.
    static func wait(_ timeout: Double, _ pred: () -> Bool) async -> Bool {
        let end = now.addingTimeInterval(timeout)
        while now < end {
            if pred() { return true }
            await sleep(0.1)
        }
        return pred()
    }
}
