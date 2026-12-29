import HealthKit
import PadKit
import SwiftUI
import WatchKit

/// Opens a workout when the iPhone app starts us for a pad workout begun there or on the Mac
/// (`startWatchApp`). The app is then in front when you raise your wrist, for as long as the workout runs.
final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        Task { @MainActor in await OutdoorWorkout.shared.recover() }
    }

    /// Opened again after a crash mid-workout. Only a run outside leaves something to put right here.
    func handleActiveWorkoutRecovery() {
        Task { @MainActor in await OutdoorWorkout.shared.recover() }
    }

    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in await WorkoutManager.shared.openedForPad(workoutConfiguration) }
    }
}

@main
struct WalkingPadWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView(workout: WorkoutManager.shared, outdoor: OutdoorWorkout.shared)
        }
    }
}

struct RootView: View {
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var outdoor: OutdoorWorkout
    /// The workout page opened from the list.
    @State private var path: [String] = []

    /// Showing the list, with nothing under way.
    private var home: Bool {
        outdoor.result == nil && outdoor.workout == nil && workout.summary == nil && !workout.padLinked && !workout.running
    }

    var body: some View {
        NavigationStack(path: $path) {
            // A run outside keeps the screen, whatever the iPhone or Mac is doing.
            if let r = outdoor.result {
                SummaryView(result: r) { outdoor.closeResult() }
            } else if let w = outdoor.workout {
                if let s = outdoor.status, s.state != "ready" {
                    PadWorkoutView(status: s, heartRate: s.heartRate, hold: { outdoor.hold($0) }, command: { outdoor.command($0) })
                } else {
                    OutdoorReadyView(outdoor: outdoor, workout: w)
                }
            } else if let r = workout.summary {
                SummaryView(result: r) { workout.closeSummary() }
            } else if let s = workout.status, workout.padLinked {
                if s.state == "ready" {
                    ReadyView(workout: workout, status: s)
                } else {
                    PadWorkoutView(status: s, heartRate: workout.heartRate ?? s.heartRate, commandState: workout.commandState,
                                   command: { if $0 == .end { workout.end() } else { workout.command($0) } })
                }
            } else if workout.running {
                RecordView(workout: workout)
            } else {
                StartView(workout: workout)
            }
        }
        .onChange(of: home) { _, now in if !now { path = [] } }  // or its page would stay on top
        .onAppear { workout.hello() }
    }
}

enum WatchZones {
    static let colours: [Color] = [
        Color(red: 0.56, green: 0.56, blue: 0.58), Color(red: 0.18, green: 0.55, blue: 1.00),
        Color(red: 0.20, green: 0.78, blue: 0.35), Color(red: 1.00, green: 0.84, blue: 0.04),
        Color(red: 1.00, green: 0.62, blue: 0.04), Color(red: 1.00, green: 0.23, blue: 0.19),
    ]
    static func colour(_ zone: Int) -> Color { colours[max(1, min(6, zone)) - 1] }
}

/// The workout's shape: one block per step, height = speed, colour = zone, with a slope where the speed changes.
struct MiniProfile: View {
    let workout: Workout
    var clock: Double? = nil

    var body: some View {
        Canvas { ctx, size in
            let total = max(1, Double(workout.duration))
            let top = max(workout.peakKmh, 1) * 1.1
            var t = 0.0
            for (i, st) in workout.steps.enumerated() {
                let x = CGFloat(t / total) * size.width
                let w = max(1, CGFloat(Double(st.duration) / total) * size.width)
                let v = max(st.speedFrom, st.speedEnd)
                func y(_ v: Double) -> CGFloat { size.height - CGFloat(v / top) * size.height }
                var p = Path()
                p.addLines([CGPoint(x: x, y: size.height), CGPoint(x: x, y: y(st.speedFrom)),
                            CGPoint(x: x + w, y: y(st.speedEnd)), CGPoint(x: x + w, y: size.height)])
                p.closeSubpath()
                ctx.fill(p, with: .color(WatchZones.colour(workout.zone(v, step: i))))
                t += Double(st.duration)
            }
            if let c = clock {
                let x = CGFloat(min(c, total) / total) * size.width
                ctx.fill(Path(CGRect(x: 0, y: 0, width: x, height: size.height)), with: .color(.black.opacity(0.45)))
                ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
            }
        }
    }
}
