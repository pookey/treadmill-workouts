import Foundation

/// What the Mac and iPhone apps share when they're linked: your settings, fitness tests, training plan,
/// workout files and workout history. Each side sends everything it has; `merge…` works out what's new.
/// Whatever was changed last wins, and a deletion counts as a change.
public struct SyncPacket: Codable, Equatable, Sendable {
    public struct Setting: Codable, Equatable, Sendable {
        public var value: Double
        public var at: Date
        public init(value: Double, at: Date) { self.value = value; self.at = at }
    }
    public struct Plan: Codable, Equatable, Sendable {
        /// Nil when the plan was deleted.
        public var plan: TrainingPlan?
        public var at: Date
        public init(plan: TrainingPlan?, at: Date) { self.plan = plan; self.at = at }
    }
    public struct File: Codable, Equatable, Sendable {
        /// Nil when the file was deleted.
        public var text: String?
        public var at: Date
        public init(text: String?, at: Date) { self.text = text; self.at = at }
    }

    public var settings: [String: Setting] = [:]
    public var tests: [FitnessTest.Result] = []
    public var plan: Plan?
    public var files: [String: File] = [:]
    public var history: [WorkoutSummary] = []
    public init() {}
}

public enum Sync {
    /// The other side's settings to take over: changed later there, or never set here.
    public static func newer(_ theirs: [String: SyncPacket.Setting], than mine: [String: SyncPacket.Setting]) -> [String: SyncPacket.Setting] {
        theirs.filter { k, t in
            guard let m = mine[k] else { return true }
            guard t.value != m.value else { return false }
            return later(t.at, m.at) || (!later(m.at, t.at) && m.value == 0)
        }
    }

    /// The other side's workout files to write (or, with nil text, delete) here.
    public static func newer(_ theirs: [String: SyncPacket.File], than mine: [String: SyncPacket.File]) -> [String: SyncPacket.File] {
        theirs.filter { k, t in
            guard safe(k) else { return false }
            guard let m = mine[k] else { return t.text != nil }
            return t.text != m.text && later(t.at, m.at)
        }
    }

    /// A plain workout file name: nothing that could point outside the workouts folder.
    static func safe(_ name: String) -> Bool {
        !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") && !name.contains(":") && name.count < 200
            && ["txt", "zwo"].contains((name as NSString).pathExtension.lowercased())
    }

    /// Notes what's changed in the workouts folder since last time: new and edited files, and ones that are gone.
    public static func track(_ known: [String: SyncPacket.File], folder: [String: SyncPacket.File], now: Date = Date()) -> [String: SyncPacket.File] {
        var out = known
        for (k, f) in folder where known[k]?.text != f.text {
            // First seen: its own date. Edited: at least later than what was known.
            out[k] = .init(text: f.text, at: known[k] == nil ? f.at : max(f.at, known[k]!.at.addingTimeInterval(0.01)))
        }
        for (k, f) in known where f.text != nil && folder[k] == nil { out[k] = .init(text: nil, at: now) }
        return out
    }

    /// Tests the other side has and this one doesn't.
    public static func missing(_ theirs: [FitnessTest.Result], from mine: [FitnessTest.Result]) -> [FitnessTest.Result] {
        theirs.filter { t in !mine.contains { abs($0.date.timeIntervalSince(t.date)) < 2 } }
    }

    /// The plan to use. The same plan on both sides keeps the sessions done on either; otherwise the later one.
    public static func merge(_ mine: SyncPacket.Plan?, _ theirs: SyncPacket.Plan?) -> SyncPacket.Plan? {
        guard let a = mine else { return theirs }
        guard let b = theirs else { return a }
        var out = later(b.at, a.at) ? b : a
        let other = later(b.at, a.at) ? a : b
        guard var p = out.plan, let q = other.plan, abs(p.created.timeIntervalSince(q.created)) < 2 else { return out }
        for (id, at) in q.cleared ?? [:] where later(at, p.cleared?[id] ?? .distantPast) {
            p.cleared = (p.cleared ?? [:]).merging([id: at]) { _, n in n }
            p.completions.removeAll { $0.sessionID == id && !later($0.date, at) }
        }
        for c in q.completions where !p.isFinished(c.sessionID) && later(c.date, p.cleared?[c.sessionID] ?? .distantPast) {
            p.completions.append(c)
        }
        out.plan = p
        return out
    }

    /// Dates lose their fractions on the way through a file, so a second either way is the same time.
    private static func later(_ a: Date, _ b: Date) -> Bool { a.timeIntervalSince(b) > 1 }
}
