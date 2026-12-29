import Foundation

/// Outside, works out when to say "Speed up" or "Ease off". Pure, so it can be tested.
///
/// It would rather say too little: GPS speed runs several seconds behind, so a step's start is left alone, and
/// so are short steps, the end of a step (the next one is announced then) and standing still at a crossing.
/// Easy steps are for recovering, so nothing hurries those.
public struct PaceGuide: Sendable {
    public struct Input: Sendable {
        /// Seconds that only ever go forward, unlike the workout's clock, which can be sent back.
        public var time: Double
        public var step: Int
        /// Seconds into the step.
        public var into: Double
        public var duration: Double
        /// Km/h. Nil on a free run.
        public var target: Double?
        /// Smoothed, in km/h. Nil when it isn't known.
        public var speed: Double?
        /// Only ever "Ease off" (see `Workout.isEasy`).
        public var easy: Bool
        public init(time: Double, step: Int, into: Double, duration: Double, target: Double?, speed: Double?, easy: Bool) {
            self.time = time; self.step = step; self.into = into; self.duration = duration
            self.target = target; self.speed = speed; self.easy = easy
        }
    }

    public struct Output: Equatable, Sendable {
        /// To show.
        public var hint: PaceHint?
        /// To say and tap now.
        public var nudge: PaceHint?
        public init(hint: PaceHint? = nil, nudge: PaceHint? = nil) { self.hint = hint; self.nudge = nudge }
    }

    /// Steps shorter than this get no guidance.
    public static let shortestStep = 45.0
    /// Quiet for this long at the start of a step, and for longer after a big change of speed.
    public static let settle = 20.0
    /// Off the target for this long before anything is said.
    public static let hold = 8.0
    public static let repeatAfter = 40.0
    /// Sooner than a repeat when it's the other way round, having overdone it.
    public static let reverseAfter = 20.0
    /// Quiet at the end of a step.
    public static let tail = 12.0
    /// Slower than this is standing at a crossing, not running too slowly.
    static let standing = 2.0

    private var step: Int?
    private var into = 0.0
    private var target: Double?
    private var quietUntil = 0.0
    private var off: PaceHint?
    private var offSince = 0.0
    private var backSince: Double?
    private var last: (hint: PaceHint, at: Double)?
    /// Something was said and you aren't back on pace yet.
    private var owed = false
    private var praisedAt: Double?

    public init() {}

    /// How far off the target is still fine, in km/h.
    public static func tolerance(_ target: Double, easy: Bool) -> Double {
        easy ? max(0.10 * target, 0.8) : max(0.05 * target, 0.4)
    }

    /// Off again after a pause: gives the speed time to settle.
    public mutating func resume(at time: Double) {
        quiet(until: time + Self.settle)
    }

    private mutating func quiet(until t: Double) {
        quietUntil = max(quietUntil, t)
        off = nil
        backSince = nil
        praisedAt = nil
        owed = false
    }

    public mutating func update(_ i: Input) -> Output {
        guard let want = i.target, want > 0 else { step = nil; target = nil; quiet(until: i.time); return Output() }
        if step != i.step || i.into < into - 1 {
            // A big change takes the legs and the GPS longer: from 7 to 13 km/h, 15 s more.
            let change = target.map { abs(want - $0) } ?? 0
            quietUntil = 0
            quiet(until: i.time - min(i.into, 1) + Self.settle + min(change * 2.5, 15))
        } else if let t = target, abs(want - t) > max(0.03 * t, 0.15) {
            quiet(until: i.time + 15)  // turned up or down
        }
        step = i.step
        into = i.into
        target = want

        guard i.duration >= Self.shortestStep, let v = i.speed else {
            off = nil
            backSince = nil
            praisedAt = nil
            quietUntil = max(quietUntil, i.time + 5)  // the first readings after a tunnel aren't the best
            return Output()
        }
        if v < Self.standing {
            off = nil
            backSince = nil
            praisedAt = nil
            quietUntil = max(quietUntil, i.time + 15)  // and time to get going again
        }
        guard i.time >= quietUntil else { return Output() }

        let tolerance = Self.tolerance(want, easy: i.easy)
        // Once off, properly back before it's called that, so it doesn't flicker at the edge.
        func edge(_ h: PaceHint) -> Double { off == h ? tolerance * 0.7 : tolerance }
        var now: PaceHint?
        if v > want + edge(.slower) { now = .slower } else if !i.easy, v < want - edge(.faster) { now = .faster }
        if now != off { off = now; offSince = i.time }
        let ending = i.duration - i.into <= Self.tail

        if let now {
            backSince = nil
            praisedAt = nil
            var out = Output(hint: now)
            let gap = last.map { i.time - $0.at >= ($0.hint == now ? Self.repeatAfter : Self.reverseAfter) } ?? true
            if !ending, i.time - offSince >= Self.hold, gap {
                last = (now, i.time)
                owed = true
                out.nudge = now
            }
            return out
        }
        if owed, v >= want - tolerance {  // on an easy step you may be walking, which isn't "on pace"
            if backSince == nil { backSince = i.time }
            if !ending, let b = backSince, i.time - b >= 4 {
                owed = false
                praisedAt = i.time
                return Output(hint: .onPace, nudge: .onPace)
            }
        } else {
            backSince = nil
        }
        if let p = praisedAt, i.time - p < 5 { return Output(hint: .onPace) }
        praisedAt = nil
        return Output()
    }
}

extension Workout {
    /// A step to take it easy in: warm-ups, cool-downs, ramps, and anything up to the "Steady" speed band.
    public func isEasy(step i: Int) -> Bool {
        guard steps.indices.contains(i) else { return true }
        let s = steps[i], label = s.label.lowercased()
        if s.isRamp || label.hasPrefix("warm") || label.hasPrefix("cool") { return true }
        return zone(s.speedFrom, step: i) <= 3
    }

    /// Every speed turned up or down: 1.05 is 5% faster.
    func scaled(by f: Double) -> Workout {
        guard f != 1 else { return self }
        var w = self
        for i in w.steps.indices {
            w.steps[i].speedFrom *= f
            w.steps[i].speedTo = w.steps[i].speedTo.map { $0 * f }
        }
        return w
    }
}
