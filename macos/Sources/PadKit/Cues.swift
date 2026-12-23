import Foundation

/// Something to tell the walker as the workout clock moves on: beeps, a spoken line, a Watch tap.
public enum Cue: Equatable, Sendable {
    /// `n` seconds (3, 2, 1) until the next step starts, or until the workout ends.
    case countdown(Int)
    /// A new step has started (`index`), or the workout has finished (`index == steps.count`).
    case stepStarted(Int)
    /// A line to say aloud, e.g. "Next: 30 seconds at 9 kilometres per hour".
    case say(String)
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

    public static func cues(for workout: Workout, from: Double, to: Double) -> [Cue] {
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
                out.append(.say(announcement(after: i, in: workout)))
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

    /// "Next: 30 seconds at 9 kilometres per hour", "Next: Cool down, 5 minutes at 4 kilometres per hour",
    /// or "Last 10 seconds" before the end.
    public static func announcement(after index: Int, in workout: Workout) -> String {
        guard index + 1 < workout.steps.count else { return "Last \(Int(announceLead)) seconds" }
        return "Next: " + describe(workout.steps[index + 1])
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
