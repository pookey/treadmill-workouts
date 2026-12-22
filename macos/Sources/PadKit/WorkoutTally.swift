import Foundation

/// Adds up a pad workout from the status updates an onlooker (the Watch) gets, for its summary at the end.
/// The updates carry the workout's clock, which jumps when a step is skipped, so the time actually spent
/// moving is counted here: the clock can't have moved on by more than the time that passed.
public struct WorkoutTally: Equatable, Sendable {
    public private(set) var last: LiveStatus
    /// What had been walked before the first update counts as moving time, as there's no way to tell.
    public private(set) var movingSeconds: Double
    private var seen: Date
    private var beats = 0.0
    private var beatSeconds = 0.0

    public init(_ status: LiveStatus, at now: Date) {
        last = status
        movingSeconds = max(0, status.clock)
        seen = now
    }

    public var sessionID: UUID { last.sessionID }

    /// Updates for another workout are ignored.
    public mutating func add(_ status: LiveStatus, at now: Date) {
        guard status.sessionID == sessionID else { return }
        let moved = max(0, min(status.clock - last.clock, now.timeIntervalSince(seen)))
        movingSeconds += moved
        if let bpm = status.heartRate {
            beats += Double(bpm) * moved
            beatSeconds += moved
        }
        last = status
        seen = now
    }

    /// Nil unless there were readings for most of the workout: half a workout's average would mislead.
    public var averageHeartRate: Int? {
        guard beatSeconds > 0, beatSeconds >= movingSeconds * 0.8 else { return nil }
        return Int((beats / beatSeconds).rounded())
    }
}
