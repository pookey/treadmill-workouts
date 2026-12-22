import Foundation

/// What the iPhone still has to tell the Watch app while it waits for it to open and join a pad workout.
///
/// Opening the Watch app takes a few seconds, and a short workout can be over by then. The Watch would then
/// record a workout nobody ends, so it's told about the start and the end when it does join.
public struct WatchHandoff: Sendable {
    /// How long after a workout has ended the Watch app may still turn up because of it.
    public static let grace: TimeInterval = 60

    private var started: LiveMessage?
    private var ended: (message: LiveMessage, at: Date)?
    private var opening = false

    public init() {}

    /// A pad workout started and the Watch hasn't joined it. `opening`: its app has been asked to open.
    public mutating func workoutStarted(_ m: LiveMessage, opening: Bool) {
        started = m
        ended = nil
        self.opening = opening
    }

    /// The pad workout ended before the Watch joined.
    public mutating func workoutEnded(_ m: LiveMessage, at now: Date) {
        if opening, started != nil { ended = (m, now) } else { self = .init() }
    }

    /// The Watch's workout has joined: what to send it, in order.
    public mutating func joined(at now: Date) -> [LiveMessage] {
        defer { self = .init() }
        guard let started else { return [] }
        guard let ended else { return [started] }
        // Later than this it's a workout of its own, which must not be ended.
        return now.timeIntervalSince(ended.at) <= Self.grace ? [started, ended.message] : []
    }
}
