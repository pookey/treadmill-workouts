import Foundation

/// Something to tell the walker as the workout clock moves on: beeps, a spoken line, a Watch tap.
public enum Cue: Equatable, Sendable {
    /// `n` seconds (3, 2, 1) until the next step starts, or until the workout ends.
    case countdown(Int)
    /// A new step has started (`index`), or the workout has finished (`index == steps.count`).
    case stepStarted(Int)
    /// A line to say aloud, e.g. "Next: 30 seconds at 9 kilometres per hour".
    case say(String)
    /// Outside: speed up, ease off, or back on pace. Said as `CuePlanner.spoken(_:)`, with a tap on the Watch.
    case nudge(PaceHint)
}

/// Works out which cues fall between two readings of the workout clock. Pure, so it can be tested.
///
/// Per step boundary: the next step is announced 10 s before it (or as the current step starts, if that
/// step is shorter), then 3-2-1 countdown beeps, then `stepStarted` when it begins. A jump in the clock
/// (Skip Step, Stop Test) gives only `stepStarted`, no countdown or announcement for the time skipped.
public enum CuePlanner {
    public static let announceLead = 10.0
    public static let countdownFrom = 3
    /// A clock change bigger than this is a jump, not normal progress.
    public static let jumpThreshold = 5.0

    /// `outdoor`: speeds are said as pace.
    public static func cues(for workout: Workout, from: Double, to: Double, outdoor: Bool = false) -> [Cue] {
        guard to > from else { return [] }
        let (before, _) = workout.locate(from)
        let (after, _) = workout.locate(to)
        if to - from > jumpThreshold {
            return after != before ? [.stepStarted(after)] : []
        }
        var out: [Cue] = []
        var start = 0.0
        for (i, step) in workout.steps.enumerated() {
            let end = start + Double(step.duration)
            defer { start = end }
            // Announce what comes after step i.
            let announceAt = max(end - announceLead, start + 0.5)
            if step.duration >= 2, from < announceAt, announceAt <= to {
                out.append(.say(announcement(after: i, in: workout, outdoor: outdoor)))
            }
            for n in stride(from: countdownFrom, through: 1, by: -1) {
                let at = end - Double(n)
                // Skip beeps that would land before (or right on) this step's own start.
                if at > start + 0.5, from < at, at <= to { out.append(.countdown(n)) }
            }
            if from < end, end <= to { out.append(.stepStarted(i + 1)) }
        }
        return out
    }

    /// The same from one status to the next, for a device that follows along. With a time-in-zone goal the step's end
    /// moves, so its cues go by the time left.
    public static func cues(from a: LiveStatus, to b: LiveStatus) -> [Cue] {
        guard let g = a.goalNow, b.goalNow != nil else { return cues(for: b.workout, from: a.clock, to: b.clock) }
        return cues(for: b.workout, goal: g.step, left: g.left, to: b.stepLeft)
    }

    /// In the step a time-in-zone goal decides the length of: for its time left going from `left` to `to`.
    static func cues(for workout: Workout, goal step: Int, left: Double, to: Double) -> [Cue] {
        let end = Double(workout.steps[...step].reduce(0) { $0 + $1.duration })
        return cues(for: workout, from: end - left, to: end - to)
    }

    /// "Next: 30 seconds at 9 kilometres per hour", "Next: Cool down, 5 minutes at 4 kilometres per hour",
    /// or "Last 10 seconds" before the end.
    public static func announcement(after index: Int, in workout: Workout, outdoor: Bool = false) -> String {
        guard index + 1 < workout.steps.count else { return "Last \(Int(announceLead)) seconds" }
        return "Next: " + (outdoor ? describeOutside(workout.steps[index + 1], in: workout) : describe(workout.steps[index + 1]))
    }

    public static func spoken(_ hint: PaceHint) -> String {
        switch hint {
        case .faster: "Speed up"
        case .slower: "Ease off"
        case .onPace: "On pace"
        }
    }

    /// "Hard, 4 minutes at 5 minutes 27 per kilometre", "Easy, 15 seconds, walk or jog",
    /// "Warm up, 10 minutes, building from a walk or jog to 6 minutes per kilometre".
    ///
    /// Nobody recovers to the second, so an easy speed under 7 km/h is just a walk or jog.
    public static func describeOutside(_ s: Step, in workout: Workout) -> String {
        let label = s.label.isEmpty || s.label.hasPrefix("Stage") ? "" : "\(s.label), "
        func loose(_ v: Double) -> Bool { v < 7 && workout.zone(v) <= 2 }
        let time = label + spokenDuration(s.duration)
        guard s.isRamp else { return time + (loose(s.speedFrom) ? ", walk or jog" : " at \(Pace.spoken(s.speedFrom))") }
        if loose(s.speedFrom), loose(s.speedEnd) { return time + ", walk or jog" }
        let up = s.speedEnd > s.speedFrom
        let from = loose(s.speedFrom) ? "a walk or jog" : Pace.spokenMinutes(s.speedFrom)
        let to = loose(s.speedEnd) ? "a walk or jog" : Pace.spoken(s.speedEnd)
        return time + (up ? ", building from \(from) to \(to)" : ", easing from \(from) to \(to)")
    }

    /// "30 seconds at 9 kilometres per hour", "Cool down, 5 minutes at 4 kilometres per hour".
    public static func describe(_ s: Step) -> String {
        let label = s.label.isEmpty || s.label.hasPrefix("Stage") ? "" : "\(s.label), "
        let speed = s.isRamp
            ? "rising from \(spoken(s.speedFrom)) to \(spoken(s.speedEnd)) kilometres per hour"
            : "at \(spoken(s.speedFrom)) kilometres per hour"
        let up = s.incline.map { ", \(spoken(abs($0))) percent \($0 < 0 ? "downhill" : "incline")" } ?? ""
        return "\(label)\(spokenDuration(s.duration)) \(speed)\(up)"
    }

    /// 9.0 → "9", 5.5 → "5.5".
    static func spoken(_ kmh: Double) -> String {
        let r = (kmh * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
    }

    /// 30 → "30 seconds", 60 → "1 minute", 90 → "1 minute 30 seconds".
    public static func spokenDuration(_ s: Int) -> String {
        let m = s / 60, sec = s % 60
        func unit(_ n: Int, _ w: String) -> String { "\(n) \(w)\(n == 1 ? "" : "s")" }
        switch (m, sec) {
        case (0, _): return unit(sec, "second")
        case (_, 0): return unit(m, "minute")
        default: return unit(m, "minute") + " " + unit(sec, "second")
        }
    }
}
