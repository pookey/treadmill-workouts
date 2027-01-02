import Foundation

/// A session that's done by time in a heart-rate zone instead of by the clock: its main step lasts until your
/// heart rate has been in the zone for `seconds`.
///
/// Only time in the zone counts, so the time left waits while you're below or above it. Two things keep that fair:
/// - It never goes on for ever: the step ends at `maxSeconds`, however little of it was in the zone.
/// - Time with no heart-rate reading runs the step down as in a fixed-time session, without counting as time in
///   the zone. Otherwise a flat strap would keep you there until the limit.
public struct ZoneGoal: Codable, Equatable, Sendable {
    /// Heart-rate zone, 1–5, and its range in bpm.
    public var zone: Int
    public var low: Int
    public var high: Int
    /// The step it applies to.
    public var step: Int
    /// How long that step is when the session runs by the clock.
    public var plannedSeconds: Int
    /// The time in the zone to reach.
    public var seconds: Int { didSet { left = Double(seconds) } }

    public private(set) var inZone = 0.0
    /// Time in the step without a heart-rate reading.
    public private(set) var unread = 0.0
    /// What's left of the step if you're in the zone from here on.
    public private(set) var left: Double
    /// The time left is running down: you're in the zone, there's no reading to tell, or the limit is near.
    public private(set) var counting = false

    public static let minutesRange = 10...90

    public init(zone: Int, low: Int, high: Int, step: Int, plannedSeconds: Int, seconds: Int? = nil) {
        self.zone = zone; self.low = low; self.high = high; self.step = step
        self.plannedSeconds = plannedSeconds
        let s = seconds ?? Self.suggested(plannedSeconds)
        self.seconds = s
        left = Double(s)
    }

    /// The session's own main part, to the nearest 5 minutes.
    static func suggested(_ planned: Int) -> Int {
        let m = Int((Double(planned) / 300).rounded()) * 5
        return min(max(m, minutesRange.lowerBound), minutesRange.upperBound) * 60
    }

    /// The longest the step can take: half as long again, and at least 15 minutes more, as heart rate can need
    /// that long to come up.
    public var maxSeconds: Int { max(seconds * 3 / 2, seconds + 900) }

    public func contains(_ bpm: Int) -> Bool { bpm >= low && bpm <= high }

    /// `dt` more seconds in the step, which is now `into` seconds in. `hr` is nil without a reading.
    public mutating func advance(_ dt: Double, into: Double, hr: Int?) {
        if let hr { if contains(hr) { inZone += dt } } else { unread += dt }
        let before = left
        left = max(0, min(Double(seconds) - inZone - unread, Double(maxSeconds) - into))
        counting = left < before - 1e-6
    }

    public mutating func restart() {
        inZone = 0; unread = 0; counting = false
        left = Double(seconds)
    }
}

public extension LiveStatus {
    /// The time-in-zone goal, while its step is under way.
    var goalNow: ZoneGoal? {
        guard let g = zoneGoal, workout.locate(clock).0 == g.step else { return nil }
        return g
    }

    /// Out of the zone with a time-in-zone goal, so the time left is waiting.
    var waitingForZone: Bool { state == "running" && goalNow?.counting == false }

    /// Seconds left in this step.
    var stepLeft: Double {
        if let g = goalNow { return g.left }
        let (i, into) = workout.locate(clock)
        return i < workout.steps.count ? max(0, Double(workout.steps[i].duration) - into) : 0
    }
}
