import Foundation
import PadKit

/// Every finished workout, as summaries. Read from the Sessions folder and, for workouts from before that
/// existed, from the FIT files; kept in one small index so the files are only read once.
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var all: [WorkoutSummary] = []

    private struct Index: Codable {
        var summaries: [WorkoutSummary] = []
        /// File names already read.
        var seen: Set<String> = []
        /// 2: files are read once more, to correct the time of workouts with skipped steps.
        var version: Int?
    }
    private var index = Index()
    private let baseDir: URL
    private let indexURL: URL
    private var working = false
    private var again = false
    /// Called when there are workouts the other device may not have.
    var onChange: (() -> Void)?

    init(baseDir: URL) {
        self.baseDir = baseDir
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Walking Pad")
        indexURL = support.appendingPathComponent("history.json")
        if let d = try? Data(contentsOf: indexURL), let i = try? JSONDecoder().decode(Index.self, from: d) { index = i }
        if index.version != 2 { index.seen = []; index.version = 2 }
        all = index.summaries
    }

    /// Reads any files that are new since last time.
    func refresh() {
        guard !working else { again = true; return }
        working = true
        let seen = index.seen, base = baseDir
        Task {
            let (found, names) = await Task.detached(priority: .utility) { Self.read(base, except: seen) }.value
            working = false
            if !names.isEmpty {
                index.seen.formUnion(names)
                store(History.merge(index.summaries, found))
                onChange?()
            }
            if again { again = false; refresh() }
        }
    }

    /// Workouts from the other device.
    func add(_ more: [WorkoutSummary]) {
        let merged = History.merge(index.summaries, more)
        if merged != index.summaries { store(merged) }
    }

    private func store(_ s: [WorkoutSummary]) {
        index.summaries = s
        all = s
        try? FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
    }

    nonisolated private static func read(_ base: URL, except seen: Set<String>) -> ([WorkoutSummary], Set<String>) {
        let fm = FileManager.default
        func files(_ dir: URL, _ ext: String) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == ext && !seen.contains($0.lastPathComponent) }
        }
        var out: [WorkoutSummary] = []
        var names: Set<String> = []
        // Session files first: they have the real id, and the FIT file of the same workout is then skipped.
        for u in files(base.appendingPathComponent("Sessions"), "json") {
            guard let d = try? Data(contentsOf: u) else { continue }
            names.insert(u.lastPathComponent)
            if let s = try? HealthSession.decoder.decode(HealthSession.self, from: d) { out = History.merge(out, [WorkoutSummary(s)]) }
        }
        for u in files(base, "fit") {
            guard let d = try? Data(contentsOf: u) else { continue }
            names.insert(u.lastPathComponent)
            if let a = Fit.decode(d), (a.timerSeconds ?? 0) >= 60 {
                let s = HealthSession(activity: a, name: History.name(fromFit: u.lastPathComponent), id: History.id(forStart: a.start))
                out = History.merge(out, [WorkoutSummary(s)])
            }
        }
        return (out, names)
    }

    /// The full recording, if it's on this device.
    nonisolated static func session(_ s: WorkoutSummary, in base: URL) -> HealthSession? {
        let fm = FileManager.default
        let dir = base.appendingPathComponent("Sessions")
        let id = s.id.uuidString.prefix(8)
        if let f = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.first(where: { $0.lastPathComponent.hasSuffix("-\(id).json") }),
           let d = try? Data(contentsOf: f) {
            return try? HealthSession.decoder.decode(HealthSession.self, from: d)
        }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        let prefix = f.string(from: s.start)
        guard let u = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil))?
            .first(where: { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "fit" }),
              let d = try? Data(contentsOf: u), let a = Fit.decode(d) else { return nil }
        return HealthSession(activity: a, name: s.name, id: s.id)
    }

    func detail(_ s: WorkoutSummary) async -> HealthSession? {
        let base = baseDir
        return await Task.detached { Self.session(s, in: base) }.value
    }
}
