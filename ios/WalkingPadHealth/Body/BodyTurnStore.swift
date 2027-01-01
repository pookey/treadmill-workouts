import Foundation
import PadKit

/// The video test's rounds and their videos, kept only on this iPhone beside the check-ins: encrypted while the phone
/// is locked, and out of backups. The videos stay so they can be measured again as the measuring gets better.
@MainActor
final class BodyTurnStore: ObservableObject {
    @Published private(set) var rounds: [BodyTurnRound] = []  // newest first
    @Published var problem: String?

    private let isDemo: Bool
    private var loaded = false
    private let dir: URL
    private var file: URL { dir.appendingPathComponent("turns.json") }

    init(demo: [BodyTurnRound]? = nil) {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Walking Pad/Body/Turns", isDirectory: true)
        isDemo = demo != nil
        if let demo { rounds = demo; loaded = true }
        load()
    }

    /// Tried again whenever it's needed: iOS keeps the file closed while the phone is locked.
    func load() {
        guard !loaded else { return }
        guard FileManager.default.fileExists(atPath: file.path) else { loaded = true; return }
        guard let data = try? Data(contentsOf: file) else { return }
        do {
            rounds = try JSONDecoder().decode([BodyTurnRound].self, from: data).sorted { $0.date > $1.date }
            loaded = true
        } catch {
            problem = "The video test's list couldn't be read. The videos are still there."
        }
    }

    func video(_ id: UUID) -> URL { dir.appendingPathComponent("\(id.uuidString).mov") }

    /// Where to film to. The folder is ready when this returns.
    func newVideo(_ id: UUID) throws -> URL {
        var folder = dir
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return video(id)
    }

    /// Adds a round, or replaces the one with the same id.
    func save(_ r: BodyTurnRound) {
        load()
        guard loaded else { problem = problem ?? "The video test can't be opened right now. Unlock the iPhone and try again."; return }
        if !isDemo, FileManager.default.fileExists(atPath: video(r.id).path) {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: video(r.id).path)
        }
        write((rounds.filter { $0.id != r.id } + [r]).sorted { $0.date > $1.date })
    }

    func delete(_ id: UUID) {
        if write(rounds.filter { $0.id != id }) { discard(id) }
    }

    func deleteAll() {
        if !isDemo, FileManager.default.fileExists(atPath: dir.path) {
            do { try FileManager.default.removeItem(at: dir) } catch { problem = error.localizedDescription; return }
        }
        rounds = []
        loaded = true
    }

    /// A video that isn't in any round.
    func discard(_ id: UUID) {
        guard !isDemo else { return }
        try? FileManager.default.removeItem(at: video(id))
    }

    @discardableResult
    private func write(_ all: [BodyTurnRound]) -> Bool {
        do {
            if !isDemo {
                _ = try newVideo(UUID())
                try JSONEncoder().encode(all).write(to: file, options: [.atomic, .completeFileProtection])
            }
            rounds = all
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }
}
