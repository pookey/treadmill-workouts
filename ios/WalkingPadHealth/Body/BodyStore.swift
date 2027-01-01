import Foundation
import PadKit

/// Body check-ins, kept only on this iPhone: in Application Support, not in Documents (which the Files app and
/// a connected computer can open), encrypted while the phone is locked, and never sent to the Mac.
@MainActor
final class BodyStore: ObservableObject {
    @Published private(set) var checkIns: [BodyCheckIn] = []  // newest first
    @Published private(set) var trend = BodyTrend([])
    @Published private(set) var heightCm: Double?
    @Published private(set) var sex: BodySex?
    @Published private(set) var keepPhotos = true
    @Published private(set) var savesToHealth = false
    /// Something to tell the person: a save that failed, a file that couldn't be read.
    @Published var problem: String?

    let health = BodyHealth()

    private struct File: Codable {
        /// 2: left and right, forearms, top of the hips, neck and shoulders.
        var version = 2
        var heightCm: Double?
        var sex: BodySex?
        var keepPhotos = true
        var savesToHealth = false
        var checkIns: [BodyCheckIn] = []
    }

    enum StoreError: LocalizedError {
        case locked, tooNew, damaged
        var errorDescription: String? {
            switch self {
            case .locked: "Your body check-ins can't be opened right now. Unlock the iPhone and try again."
            case .tooNew: "Your body check-ins were saved by a newer version of the app. Update the app to use them."
            case .damaged: "Your earlier body check-ins couldn't be read or put aside, so nothing new can be saved."
            }
        }
    }

    /// Example data in the Simulator: nothing is read or written.
    let isDemo: Bool
    private var loaded = false
    /// Why the file can't be used, when it's something other than a locked phone.
    private var blocked: StoreError?
    private let dir: URL
    private var file: URL { dir.appendingPathComponent("check-ins.json") }
    private var photoDir: URL { dir.appendingPathComponent("Photos", isDirectory: true) }

    init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Walking Pad/Body", isDirectory: true)
        #if targetEnvironment(simulator)
        isDemo = ProcessInfo.processInfo.environment["WALKINGPAD_BODY_DEMO"] != nil
        if isDemo {
            heightCm = 180
            sex = .male
            loaded = true
            show(BodyDemo.checkIns())
            return
        }
        #else
        isDemo = false
        #endif
        load()
    }

    // MARK: Reading

    /// Reads the file if that hasn't worked yet: iOS keeps it closed while the phone is locked.
    func load() {
        guard !loaded, blocked == nil else { return }
        guard FileManager.default.fileExists(atPath: file.path) else { loaded = true; return }
        guard let data = try? Data(contentsOf: file) else { return }  // locked: tried again when the tab opens
        struct Version: Decodable { var version: Int }
        if let v = try? JSONDecoder().decode(Version.self, from: data), v.version > 2 {
            blocked = .tooNew
            problem = StoreError.tooNew.localizedDescription
            return
        }
        do {
            let f = try JSONDecoder().decode(File.self, from: data)
            heightCm = f.heightCm
            sex = f.sex
            keepPhotos = f.keepPhotos
            savesToHealth = f.savesToHealth
            loaded = true
            show(f.checkIns)
        } catch {
            // Damaged: put it aside before anything new is written.
            do {
                try FileManager.default.moveItem(at: file, to: dir.appendingPathComponent("unreadable-\(Int(Date().timeIntervalSince1970)).json"))
                loaded = true
                problem = "Your earlier body check-ins couldn't be read. The file has been kept, and new check-ins start a fresh one."
            } catch {
                blocked = .damaged
                problem = StoreError.damaged.localizedDescription
            }
        }
    }

    private func show(_ all: [BodyCheckIn]) {
        checkIns = all.sorted { $0.date > $1.date }
        trend = BodyTrend(all)
    }

    // MARK: Writing

    /// Writes everything with the given check-ins, and only then shows them.
    private func save(_ all: [BodyCheckIn]) throws {
        load()
        guard loaded else { throw blocked ?? StoreError.locked }
        if !isDemo {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = File(heightCm: heightCm, sex: sex, keepPhotos: keepPhotos, savesToHealth: savesToHealth, checkIns: all)
            try JSONEncoder().encode(f).write(to: file, options: [.atomic, .completeFileProtection])
        }
        show(all)
    }

    private func attempt(_ work: () throws -> Void) -> Bool {
        do { try work(); return true } catch { problem = error.localizedDescription; return false }
    }

    @discardableResult
    func setProfile(heightCm h: Double, sex s: BodySex) -> Bool {
        load()
        guard loaded else { problem = (blocked ?? StoreError.locked).localizedDescription; return false }
        let old = (heightCm, sex)
        heightCm = h
        sex = s
        if attempt({ try save(checkIns) }) { return true }
        (heightCm, sex) = old
        return false
    }

    func setKeepPhotos(_ on: Bool) {
        guard on != keepPhotos else { return }
        keepPhotos = on
        if !attempt({ try save(checkIns) }) { keepPhotos = !on }
    }

    func setSavesToHealth(_ on: Bool) {
        guard on != savesToHealth else { return }
        savesToHealth = on
        guard attempt({ try save(checkIns) }) else { savesToHealth = !on; return }
        if on { sync(nil, was: nil) }
    }

    /// Adds a check-in, or replaces the one with the same id. True when it was saved.
    @discardableResult
    func add(_ c: BodyCheckIn, photos: [BodyView: Data] = [:]) -> Bool {
        load()
        let level = trend.level(.waist)
        guard attempt({ try save(checkIns.filter { $0.id != c.id } + [c]) }) else { return false }
        if keepPhotos, !isDemo {
            _ = attempt { for (view, data) in photos { try write(data, to: photoURL(c.id, view)) } }
        }
        sync(c, was: level)
        return true
    }

    @discardableResult
    func setTape(_ tape: [BodyPart: Double], for id: UUID) -> Bool {
        guard var c = checkIns.first(where: { $0.id == id }) else { return false }
        c.tape = tape
        return add(c)
    }

    func delete(_ id: UUID) {
        let level = trend.level(.waist)
        guard attempt({ try save(checkIns.filter { $0.id != id }) }) else { return }
        for v in BodyView.allCases { remove(photoURL(id, v)) }
        if !isDemo { Task { await tell(health.remove([id])) } }
        sync(nil, was: level)
    }

    func deletePhotos() {
        remove(photoDir)
        objectWillChange.send()
    }

    /// Every check-in, photo and setting, including files put aside, and what was saved to Apple Health.
    func deleteEverything() {
        let ids = checkIns.map(\.id)
        if !isDemo {
            remove(dir)
            guard !FileManager.default.fileExists(atPath: dir.path) else { return }
            if !ids.isEmpty { Task { await tell(health.remove(ids)) } }
        }
        loaded = true
        blocked = nil
        heightCm = nil
        sex = nil
        keepPhotos = true
        savesToHealth = false
        show([])
    }

    private func remove(_ url: URL) {
        guard !isDemo, FileManager.default.fileExists(atPath: url.path) else { return }
        _ = attempt { try FileManager.default.removeItem(at: url) }
    }

    // MARK: Apple Health

    /// One check-in, or all of them when the tape has moved the level of every waist.
    private func sync(_ c: BodyCheckIn?, was level: Double?) {
        guard savesToHealth, !isDemo else { return }
        let changed = level == trend.level(.waist) ? c.flatMap { trend.checkIn($0.id) }.map { [$0] } ?? [] : trend.checkIns
        guard !changed.isEmpty else { return }
        Task { for c in changed { if let failure = await health.save(c) { tell(failure); return } } }
    }

    private func tell(_ failure: String?) {
        if let failure { problem = failure }
    }

    // MARK: Photos

    var hasPhotos: Bool { !((try? FileManager.default.contentsOfDirectory(atPath: photoDir.path)) ?? []).isEmpty }

    private func photoURL(_ id: UUID, _ view: BodyView) -> URL {
        photoDir.appendingPathComponent("\(id.uuidString)-\(view.rawValue).jpg")
    }

    func photo(_ id: UUID, _ view: BodyView) async -> Data? {
        let url = photoURL(id, view)
        return await Task.detached { try? Data(contentsOf: url) }.value
    }

    /// Photos open only while the phone is unlocked, and stay out of iCloud and computer backups.
    private func write(_ data: Data, to url: URL) throws {
        var folder = photoDir
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
