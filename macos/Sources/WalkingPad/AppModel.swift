import AppKit
import Foundation
import PadKit

struct LibraryItem: Identifiable {
    let url: URL
    let workout: Workout?
    let error: String?
    var id: String { url.path }
    var title: String { workout?.name ?? url.deletingPathExtension().lastPathComponent }
}

@MainActor
final class AppModel: ObservableObject {
    let pad = PadClient()
    let hr = HeartRateMonitor()
    let watch = WatchLink()

    @Published var library: [LibraryItem] = []
    @Published var runner: WorkoutRunner?
    @Published var thresholdKmh: Double {
        didSet { UserDefaults.standard.set(thresholdKmh, forKey: "zwoThresholdKmh"); reload() }
    }
    @Published var age: Int { didSet { UserDefaults.standard.set(age, forKey: "age") } }
    @Published var restingHR: Int { didSet { UserDefaults.standard.set(restingHR, forKey: "restingHR") } }
    /// Personal threshold speed from a fitness test; when set, every workout's zones use it.
    @Published var personalThresholdKmh: Double? {
        didSet { UserDefaults.standard.set(personalThresholdKmh ?? 0, forKey: "personalThresholdKmh"); reload() }
    }
    @Published var latestTest: FitnessTest.Result?
    @Published var hrName: String {
        didSet { UserDefaults.standard.set(hrName, forKey: "hrName"); hr.preferredName = hrName }
    }

    let baseDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Walking pad")
    var workoutsDir: URL { baseDir.appendingPathComponent("Workouts") }

    init() {
        let t = UserDefaults.standard.double(forKey: "zwoThresholdKmh")
        thresholdKmh = t > 0 ? t : 6.0
        hrName = UserDefaults.standard.string(forKey: "hrName") ?? ""
        age = UserDefaults.standard.integer(forKey: "age")
        restingHR = UserDefaults.standard.integer(forKey: "restingHR")
        let p = UserDefaults.standard.double(forKey: "personalThresholdKmh")
        personalThresholdKmh = p > 0 ? p : nil
        latestTest = loadTests().first
        hr.preferredName = hrName
        watch.onHeartRate = { [weak hr] bpm in hr?.watchReading(bpm) }
        seedWorkouts()
        reload()
    }

    /// First launch: copy the starter workouts into the workouts folder, where they can be edited.
    private func seedWorkouts() {
        let fm = FileManager.default
        try? fm.createDirectory(at: workoutsDir, withIntermediateDirectories: true)
        let existing = (try? fm.contentsOfDirectory(atPath: workoutsDir.path)) ?? []
        guard !existing.contains(where: { $0.hasSuffix(".txt") || $0.hasSuffix(".zwo") }) else { return }
        for (name, text) in BuiltinWorkouts.files {
            try? text.write(to: workoutsDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    func reload() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: workoutsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["txt", "zwo"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        library = files.map { url in
            do {
                var w = try loadWorkout(url, thresholdKmh: thresholdKmh)
                if w.thresholdKmh == nil, let p = personalThresholdKmh { w.thresholdKmh = p }
                return LibraryItem(url: url, workout: w, error: nil)
            }
            catch { return LibraryItem(url: url, workout: nil, error: error.localizedDescription) }
        }
    }

    func choose(_ w: Workout) {
        runner = WorkoutRunner(workout: w, pad: pad, hr: hr, watch: watch, outDir: baseDir)
    }

    var testsDir: URL { baseDir.appendingPathComponent("Fitness tests") }

    func startFitnessTest(mode: FitnessTest.Mode) {
        var w = FitnessTest.protocolWorkout(maxKmh: pad.maxSpeedKmh)
        w.thresholdKmh = personalThresholdKmh
        let r = WorkoutRunner(workout: w, pad: pad, hr: hr, watch: watch, outDir: baseDir)
        r.test = .init(mode: mode, age: age, restingHR: restingHR > 0 ? restingHR : nil)
        r.onTestResult = { [weak self] result in self?.saveTest(result) }
        runner = r
    }

    private func saveTest(_ r: FitnessTest.Result) {
        latestTest = r
        try? FileManager.default.createDirectory(at: testsDir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmm"
        try? FitnessTest.encoder.encode(r).write(to: testsDir.appendingPathComponent("\(f.string(from: r.date)).json"))
    }

    func loadTests() -> [FitnessTest.Result] {
        let files = (try? FileManager.default.contentsOfDirectory(at: testsDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? FitnessTest.decoder.decode(FitnessTest.Result.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    /// Use a test's threshold speed for every workout's zones (and for .zwo 100%).
    func applyZones(from r: FitnessTest.Result) {
        guard let t = r.thresholdKmh else { return }
        personalThresholdKmh = t
        thresholdKmh = t
    }

    func back() {
        guard let r = runner, [.ready, .done, .error].contains(r.state) else { return }
        watch.workoutEnded(sessionID: r.sessionID)
        pad.onData = nil
        pad.onDisconnect = nil
        runner = nil
        reload()
    }

    func openWorkoutsFolder() { NSWorkspace.shared.open(workoutsDir) }
    func openFitFolder() { NSWorkspace.shared.open(baseDir) }
}
