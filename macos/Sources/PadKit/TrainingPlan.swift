import Foundation

/// A 4 to 8 week treadmill plan built from a fitness test: flat ground, up to the top speed you allow.
///
/// Every speed comes from the test's threshold speed (where heart rate reaches ~88% of max) and,
/// when the test has one, the speed at VO2max (ACSM running equation solved for speed):
/// - Easy / long: ~72% / ~68% of threshold (zone 2).
/// - Threshold intervals: 100% of threshold.
/// - Norwegian 4×4: ~92% of vVO2max, at least 4% above threshold (90–95% of max HR by the 3rd minute).
/// - 30/15s: ~100% of vVO2max, at least 15% above threshold.
/// Hard speeds that would pass the pad's maximum are held at the maximum.
///
/// Each week has a 4×4 day, an easy day and a third key day (30/15s or threshold, alternating),
/// plus a long easy day when 4 sessions a week are chosen. Key sessions get longer week by week,
/// week 4 is an easier week when the plan has 6 or more weeks, and the last week tapers and ends
/// with a retest.
public struct TrainingPlan: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case norwegian4x4, thirtyFifteen, threshold, easy, long, retest
        public var title: String {
            switch self {
            case .norwegian4x4: "Norwegian 4×4"
            case .thirtyFifteen: "30/15s"
            case .threshold: "Threshold intervals"
            case .easy: "Easy"
            case .long: "Long easy"
            case .retest: "Fitness retest"
            }
        }
        public var isKey: Bool { [.norwegian4x4, .thirtyFifteen, .threshold].contains(self) }

        /// The heart-rate zone (1–5) the zone matcher can keep this session in. Nil for the short intervals, where
        /// heart rate is still catching up when the rep ends, and for the retest, which needs its exact speeds.
        public var matcherZone: Int? {
            switch self {
            case .easy, .long: 2
            case .threshold: 4
            case .norwegian4x4, .thirtyFifteen, .retest: nil
            }
        }
        /// On for the easy sessions, where the effort is the point. Off for threshold, where the speed is:
        /// heart rate drifts up in a long rep, and holding it down would take the training out of it.
        public var matcherDefault: Bool { matcherZone == 2 }
        /// Can be done by time in zone instead of by the clock: the steady sessions, where time in zone 2 is the whole point.
        public var suitsZoneGoal: Bool { matcherZone == 2 }
        public static let matchable: [Kind] = [.easy, .long, .threshold]
    }

    public struct Session: Codable, Equatable, Identifiable, Sendable {
        /// "w2s1": week 2, first session of the week.
        public var id: String
        public var week: Int
        public var index: Int
        public var kind: Kind
        /// Days after the plan's start date.
        public var day: Int
        /// The workout to run (for a retest, the fitness test protocol, shown only for its length).
        public var workout: Workout
        public var detail: String
    }

    public enum Outcome: String, Codable, Sendable { case done, partial, skipped }

    public struct Completion: Codable, Equatable, Sendable {
        public var sessionID: String
        public var date: Date
        public var outcome: Outcome
        public var activeSeconds: Double
        public var distanceM: Double
        public var averageHR: Int?
        /// Time in the goal's zone, when it was done that way.
        public var zone: Int?
        public var zoneSeconds: Double?
        public init(sessionID: String, date: Date, outcome: Outcome, activeSeconds: Double = 0, distanceM: Double = 0, averageHR: Int? = nil) {
            self.sessionID = sessionID; self.date = date; self.outcome = outcome
            self.activeSeconds = activeSeconds; self.distanceM = distanceM; self.averageHR = averageHR
        }
    }

    /// The speeds the plan uses, from the test.
    public struct Paces: Codable, Equatable, Sendable {
        public var thresholdKmh: Double
        public var vo2maxKmh: Double?
        public var recoveryKmh: Double
        public var easyKmh: Double
        public var longKmh: Double
        public var fourByFourKmh: Double
        public var thirtyKmh: Double
        public var capped: Bool
    }

    public var created: Date
    /// Midnight of the first session's day.
    public var start: Date
    public var weeks: Int
    public var sessionsPerWeek: Int
    public var maxKmh: Double
    public var baselineVO2max: Double?
    public var baselineThresholdKmh: Double
    public var baselineTestDate: Date
    /// How that test was done, so the retest is done the same way. Missing in older plans.
    public var testMode: FitnessTest.Mode?
    public var paces: Paces
    public var sessions: [Session]
    public var completions: [Completion] = []
    /// When a session's result was cleared, so the other device doesn't bring it back.
    public var cleared: [String: Date]?
    /// Zone matcher choices that differ from each session type's default, by its raw value.
    public var zoneMatcher: [String: Bool]?
    /// Session types that start as time in zone, by raw value. The others go by the clock.
    public var zoneGoals: [String: Bool]?

    public static let weekRange = 4...8
    public static let sessionsPerWeekRange = 3...4
    public static let workoutPrefix = "Plan "

    public enum PlanError: Error, LocalizedError, Equatable {
        case noThreshold
        public var errorDescription: String? { "This fitness test has no threshold speed. Do the test with a heart-rate strap first." }
    }

    // MARK: - Building

    /// Speed at VO2max (km/h) from the ACSM running equation (VO2 = 0.2·S + 3.5, S in m/min).
    public static func vo2maxSpeed(_ vo2max: Double) -> Double { (vo2max - 3.5) / 0.2 * 0.06 }

    static func r1(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    public static func paces(thresholdKmh t: Double, vo2max: Double?, maxKmh: Double = 12, minKmh: Double = 1) -> Paces {
        let vmax = vo2max.map(vo2maxSpeed)
        func clamp(_ v: Double) -> Double { r1(min(max(v, minKmh), maxKmh)) }
        var easy = 0.72 * t
        // Steady easy speeds between a brisk walk and a jog feel awkward: walk instead.
        if easy > 6.2 && easy < 7.0 { easy = 6.2 }
        let fourRaw = max((vmax ?? 1.08 * t) * 0.92, 1.04 * t)
        let thirtyRaw = max(vmax ?? 1.18 * t, 1.15 * t)
        return Paces(thresholdKmh: clamp(t), vo2maxKmh: vmax.map(r1), recoveryKmh: clamp(min(0.6 * t, 4.5)),
                     easyKmh: clamp(easy), longKmh: clamp(min(easy, 0.68 * t)),
                     fourByFourKmh: clamp(fourRaw), thirtyKmh: clamp(thirtyRaw),
                     capped: fourRaw > maxKmh || thirtyRaw > maxKmh)
    }

    public init(test: FitnessTest.Result, weeks: Int, sessionsPerWeek: Int, start: Date, maxKmh: Double = 12,
                created: Date = Date(), calendar: Calendar = .current) throws {
        guard let t = test.thresholdKmh else { throw PlanError.noThreshold }
        let weeks = min(max(weeks, Self.weekRange.lowerBound), Self.weekRange.upperBound)
        let perWeek = min(max(sessionsPerWeek, Self.sessionsPerWeekRange.lowerBound), Self.sessionsPerWeekRange.upperBound)
        self.created = created
        self.start = calendar.startOfDay(for: start)
        self.weeks = weeks
        self.sessionsPerWeek = perWeek
        self.maxKmh = maxKmh
        baselineVO2max = test.vo2max
        baselineThresholdKmh = t
        baselineTestDate = test.date
        testMode = test.mode
        let p = Self.paces(thresholdKmh: t, vo2max: test.vo2max, maxKmh: maxKmh)
        paces = p
        sessions = Self.build(weeks: weeks, perWeek: perWeek, paces: p, maxKmh: maxKmh)
    }

    /// The first day to offer for a new plan: a full rest day after the test, because the plan opens with
    /// a hard session. Today when the test is older than that.
    public static func suggestedStart(afterTest test: Date, now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        let rested = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: test)) ?? today
        return max(today, rested)
    }

    static func build(weeks: Int, perWeek: Int, paces p: Paces, maxKmh: Double) -> [Session] {
        let days = perWeek == 3 ? [0, 2, 4] : [0, 1, 3, 5]
        let deloadWeek = weeks >= 6 ? 4 : nil
        var out: [Session] = []
        var level = 0
        var thirdIsThirty = true
        for w in 1...weeks {
            let taper = w == weeks
            let deload = w == deloadWeek
            var kinds: [Kind]
            if taper {
                kinds = perWeek == 3 ? [.norwegian4x4, .easy, .retest] : [.norwegian4x4, .easy, .easy, .retest]
            } else {
                kinds = [.norwegian4x4, .easy, thirdIsThirty || deload ? .thirtyFifteen : .threshold]
                if perWeek == 4 { kinds.append(.long) }
                if !deload { thirdIsThirty.toggle() }
            }
            let l = deload || taper ? max(level - 1, 0) : level
            for (i, k) in kinds.enumerated() {
                let id = "w\(w)s\(i + 1)"
                let name = "\(workoutPrefix)W\(w)·\(i + 1) \(k.title)"
                let (steps, detail) = Self.steps(k, level: l, easier: deload || taper, paces: p)
                var wk = Workout(name: name, steps: steps, thresholdKmh: p.thresholdKmh)
                if k == .retest { wk = FitnessTest.protocolWorkout(maxKmh: maxKmh); wk.thresholdKmh = p.thresholdKmh }
                out.append(Session(id: id, week: w, index: i + 1, kind: k, day: (w - 1) * 7 + days[i], workout: wk, detail: detail))
            }
            if !deload && !taper { level += 1 }
        }
        return out
    }

    static func f(_ v: Double) -> String { String(format: "%.1f", v) }

    /// Steps and a one-line explanation for a session at progression `level` (0 = first week).
    static func steps(_ k: Kind, level l: Int, easier: Bool, paces p: Paces) -> ([Step], String) {
        let warm = Step(600, r1(max(p.recoveryKmh, 0.55 * p.thresholdKmh)), p.easyKmh, "Warm up")
        let cool = Step(300, p.easyKmh, p.recoveryKmh, "Cool down")
        let li = min(l, 4)
        switch k {
        case .norwegian4x4:
            let v = r1(min(p.fourByFourKmh * (1 + 0.01 * Double(li)), p.thirtyKmh))
            // When the pad can't go any faster, later weeks add a rep instead.
            let stuck = li >= 2 && v < r1(p.fourByFourKmh * (1 + 0.01 * Double(li)))
            let reps = easier || l == 0 ? 3 : (stuck ? 5 : 4)
            var s = [warm]
            for r in 1...reps {
                s.append(Step(240, v, nil, "Hard \(r)/\(reps)"))
                if r < reps { s.append(Step(180, p.recoveryKmh, nil, "Easy")) }
            }
            s.append(Step(180, p.recoveryKmh, nil, "Easy"))
            s.append(cool)
            return (s, "\(reps) × 4 min at \(f(v)) km/h with 3 min easy. Aim for 90–95% of max heart rate by the end of each rep.")
        case .thirtyFifteen:
            let (sets, reps) = easier ? (2, 6) : [(2, 8), (2, 10), (3, 10), (3, 12), (3, 13)][li]
            var s = [warm]
            for set in 1...sets {
                for _ in 0..<reps { s += [Step(30, p.thirtyKmh, nil, "Hard"), Step(15, p.recoveryKmh, nil, "Easy")] }
                s.append(Step(set < sets ? 180 : 120, p.recoveryKmh, nil, set < sets ? "Recover" : "Easy"))
            }
            s.append(cool)
            return (s, "\(sets) sets of \(reps) × 30 s at \(f(p.thirtyKmh)) km/h, 15 s at \(f(p.recoveryKmh)). Heart rate climbs rep by rep.")
        case .threshold:
            let (reps, mins) = [(3, 8), (3, 10), (2, 15), (3, 12), (2, 20)][li]
            var s = [warm]
            for r in 1...reps {
                s.append(Step(mins * 60, p.thresholdKmh, nil, "Threshold \(r)/\(reps)"))
                if r < reps { s.append(Step(120, p.recoveryKmh, nil, "Easy")) }
            }
            s.append(cool)
            return (s, "\(reps) × \(mins) min at \(f(p.thresholdKmh)) km/h with 2 min easy: comfortably hard, about 85–90% of max heart rate.")
        case .easy:
            let mins = easier ? 25 : min(30 + 5 * l, 50)
            return ([Step(180, p.recoveryKmh, p.easyKmh, "Warm up"), Step((mins - 5) * 60, p.easyKmh, nil, "Easy"),
                     Step(120, p.easyKmh, p.recoveryKmh, "Cool down")],
                    "\(mins) min at \(f(p.easyKmh)) km/h, zone 2: you could hold a conversation.")
        case .long:
            let mins = easier ? 40 : min(45 + 5 * l, 70)
            return ([Step(300, p.recoveryKmh, p.longKmh, "Warm up"), Step((mins - 8) * 60, p.longKmh, nil, "Steady"),
                     Step(180, p.longKmh, p.recoveryKmh, "Cool down")],
                    "\(mins) min at \(f(p.longKmh)) km/h. Builds the aerobic base the intervals sit on.")
        case .retest:
            return ([], "The same fitness test as at the start, to measure your progress. Rest well the day before.")
        }
    }

    // MARK: - Zone matcher

    /// Whether sessions of this type start with the zone matcher on.
    public func usesZoneMatcher(_ k: Kind) -> Bool { k.matcherZone != nil && (zoneMatcher?[k.rawValue] ?? k.matcherDefault) }

    public mutating func setZoneMatcher(_ k: Kind, _ on: Bool) {
        guard k.matcherZone != nil else { return }
        var m = zoneMatcher ?? [:]
        m[k.rawValue] = on == k.matcherDefault ? nil : on
        zoneMatcher = m.isEmpty ? nil : m
    }

    /// How the zone matcher runs a session, with today's heart-rate zones. Nil when it doesn't suit it.
    public func matcher(for s: Session, zones: [FitnessTest.Zone], maxHR: Int?) -> WorkoutRunner.ZoneMatcher? {
        guard let z = s.kind.matcherZone, zones.indices.contains(z - 1) else { return nil }
        let main = s.workout.steps.indices.filter {
            let l = s.workout.steps[$0].label
            return s.kind == .threshold ? l.hasPrefix("Threshold") : l == "Easy" || l == "Steady"
        }
        guard !main.isEmpty else { return nil }
        return .init(zone: z, low: zones[z - 1].low, high: zones[z - 1].high, steps: Set(main), minKmh: paces.recoveryKmh,
                     maxHR: maxHR, easeOffOnly: s.kind == .threshold)
    }

    // MARK: - Time in zone

    /// Whether sessions of this type start as time in zone, rather than by the clock.
    public func usesZoneGoal(_ k: Kind) -> Bool { k.suitsZoneGoal && zoneGoals?[k.rawValue] == true }

    public mutating func setZoneGoal(_ k: Kind, _ on: Bool) {
        guard k.suitsZoneGoal else { return }
        var g = zoneGoals ?? [:]
        g[k.rawValue] = on ? true : nil
        zoneGoals = g.isEmpty ? nil : g
    }

    /// The time-in-zone goal a session can be done by, with today's heart-rate zones. Nil when it doesn't suit one.
    public func zoneGoal(for s: Session, zones: [FitnessTest.Zone]) -> ZoneGoal? {
        guard s.kind.suitsZoneGoal, let m = matcher(for: s, zones: zones, maxHR: nil), let i = m.steps.first else { return nil }
        return ZoneGoal(zone: m.zone, low: m.low, high: m.high, step: i, plannedSeconds: s.workout.steps[i].duration)
    }

    // MARK: - Progress

    public func date(of s: Session, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: s.day, to: start) ?? start
    }

    /// The day of the last session.
    public func end(calendar: Calendar = .current) -> Date {
        sessions.map { date(of: $0, calendar: calendar) }.max() ?? start
    }

    /// Moves the next session to `date`, and every other unfinished one by the same number of days.
    /// Finished sessions keep their dates. Does nothing when the plan is complete.
    public mutating func reschedule(nextTo date: Date, calendar: Calendar = .current) {
        guard let n = next else { return }
        let shift = calendar.dateComponents([.day], from: self.date(of: n, calendar: calendar), to: calendar.startOfDay(for: date)).day ?? 0
        if completions.isEmpty {
            start = calendar.date(byAdding: .day, value: shift, to: start) ?? start
        } else {
            for i in sessions.indices where !isFinished(sessions[i].id) { sessions[i].day += shift }
        }
    }

    public func completion(_ id: String) -> Completion? { completions.last { $0.sessionID == id } }

    /// Done, partly done or skipped: the plan moves on past it.
    public func isFinished(_ id: String) -> Bool { completion(id) != nil }

    /// The session to do next: the first one not yet done or skipped. Nil when the plan is complete.
    public var next: Session? { sessions.first { !isFinished($0.id) } }

    public enum Due: Equatable, Sendable {
        /// Planned for today.
        case today
        /// Planned for an earlier day.
        case overdue(days: Int)
        /// Planned for a later day; `doneToday` when a plan session was already done today.
        case upcoming(days: Int, doneToday: Bool)
    }

    public func due(_ s: Session, now: Date = Date(), calendar: Calendar = .current) -> Due {
        let today = calendar.startOfDay(for: now)
        let d = calendar.dateComponents([.day], from: today, to: date(of: s, calendar: calendar)).day ?? 0
        if d == 0 { return .today }
        if d < 0 { return .overdue(days: -d) }
        let doneToday = completions.contains { $0.outcome != .skipped && calendar.isDate($0.date, inSameDayAs: now) }
        return .upcoming(days: d, doneToday: doneToday)
    }

    public var doneCount: Int { sessions.filter { [.done, .partial].contains(completion($0.id)?.outcome) }.count }
    public var progress: Double { sessions.isEmpty ? 0 : Double(sessions.filter { isFinished($0.id) }.count) / Double(sessions.count) }
    public var isComplete: Bool { next == nil }
    public var activeMinutes: Double { completions.filter { $0.outcome != .skipped }.reduce(0) { $0 + $1.activeSeconds } / 60 }
    public var distanceKm: Double { completions.filter { $0.outcome != .skipped }.reduce(0) { $0 + $1.distanceM } / 1000 }

    /// The session a finished workout belongs to, by its name (plan workouts are named "Plan W2·1 …").
    public func session(named name: String) -> Session? {
        guard name.hasPrefix(Self.workoutPrefix) else { return nil }
        return sessions.first { $0.workout.name == name }
    }

    /// Records a finished workout: done at 80% of the planned time or more, or of its time-in-zone goal, otherwise partly done.
    @discardableResult
    public mutating func record(_ s: HealthSession) -> Session? {
        guard let p = session(named: s.name) else { return nil }
        let hr = s.heartRate.isEmpty ? nil : Int((s.heartRate.map(\.value).reduce(0, +) / Double(s.heartRate.count)).rounded())
        let full = s.activeSeconds >= 0.8 * Double(p.workout.duration)
            || s.zoneGoal.map { $0.inZone >= 0.8 * Double($0.seconds) } == true
        completions.removeAll { $0.sessionID == p.id && $0.outcome == .skipped }
        // The same session can arrive twice (here, and from the other device): keep the longer one.
        if let old = completion(p.id), old.outcome != .skipped, old.activeSeconds >= s.activeSeconds { return p }
        completions.removeAll { $0.sessionID == p.id }
        var c = Completion(sessionID: p.id, date: s.end, outcome: full ? .done : .partial,
                           activeSeconds: s.activeSeconds, distanceM: s.distanceM, averageHR: hr)
        c.zone = s.zoneGoal?.zone
        c.zoneSeconds = s.zoneGoal?.inZone
        completions.append(c)
        return p
    }

    /// Records a retest result against the plan's retest session (the next one, if it's due within a week).
    @discardableResult
    public mutating func record(test r: FitnessTest.Result) -> Session? {
        guard r.date > created, let s = sessions.first(where: { $0.kind == .retest && !isFinished($0.id) }) else { return nil }
        guard next?.kind == .retest || r.date >= date(of: s).addingTimeInterval(-7 * 86400) else { return nil }
        completions.append(Completion(sessionID: s.id, date: r.date, outcome: .done,
                                      activeSeconds: Double(FitnessTest.warmupSeconds + r.stages.reduce(0) { $0 + FitnessTest.stageLength($1.kmh) })))
        return s
    }

    public mutating func mark(_ id: String, _ outcome: Outcome, at date: Date = Date()) {
        completions.removeAll { $0.sessionID == id }
        completions.append(Completion(sessionID: id, date: date, outcome: outcome))
    }

    public mutating func unmark(_ id: String, at date: Date = Date()) {
        completions.removeAll { $0.sessionID == id }
        cleared = (cleared ?? [:]).merging([id: date]) { _, new in new }
    }

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }()
    public static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
