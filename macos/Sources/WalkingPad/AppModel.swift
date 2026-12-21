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

    @Published var library: [LibraryItem] = []
    @Published var runner: WorkoutRunner?
    @Published var thresholdKmh: Double {
        didSet { UserDefaults.standard.set(thresholdKmh, forKey: "zwoThresholdKmh"); reload() }
    }
    @Published var hrName: String {
        didSet { UserDefaults.standard.set(hrName, forKey: "hrName"); hr.preferredName = hrName }
    }

    let baseDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Walking pad")
    var workoutsDir: URL { baseDir.appendingPathComponent("Workouts") }

    init() {
        let t = UserDefaults.standard.double(forKey: "zwoThresholdKmh")
        thresholdKmh = t > 0 ? t : 6.0
        hrName = UserDefaults.standard.string(forKey: "hrName") ?? ""
        hr.preferredName = hrName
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
            do { return LibraryItem(url: url, workout: try loadWorkout(url, thresholdKmh: thresholdKmh), error: nil) }
            catch { return LibraryItem(url: url, workout: nil, error: error.localizedDescription) }
        }
    }

    func choose(_ w: Workout) {
        runner = WorkoutRunner(workout: w, pad: pad, hr: hr, outDir: baseDir)
    }

    func back() {
        guard let r = runner, [.ready, .done, .error].contains(r.state) else { return }
        pad.onData = nil
        pad.onDisconnect = nil
        runner = nil
        reload()
    }

    func openWorkoutsFolder() { NSWorkspace.shared.open(workoutsDir) }
    func openFitFolder() { NSWorkspace.shared.open(baseDir) }
}
