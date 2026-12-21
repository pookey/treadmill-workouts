import HealthKit
import PadKit
import SwiftUI
import WatchKit

/// Opens a workout when the iPhone app starts us for a pad workout the Mac began (`startWatchApp`).
final class WatchDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in await WorkoutManager.shared.start(workoutConfiguration) }
    }
}

@main
struct WalkingPadWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView(workout: WorkoutManager.shared)
        }
    }
}

struct RootView: View {
    @ObservedObject var workout: WorkoutManager

    var body: some View {
        if workout.running {
            LiveView(workout: workout)
        } else {
            StartView(workout: workout)
        }
    }
}

struct StartView: View {
    @ObservedObject var workout: WorkoutManager

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Text("Walking Pad").font(.headline)
                Button { Task { await workout.start(run: false) } } label: {
                    Label("Walk", systemImage: "figure.walk")
                }
                .tint(.green)
                Button { Task { await workout.start(run: true) } } label: {
                    Label("Run", systemImage: "figure.run")
                }
                .tint(.orange)
                Text("Starts by itself when a workout starts on the Mac while the iPhone app is open.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if !workout.message.isEmpty {
                    Text(workout.message).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .task { await workout.requestAuthorization() }
    }
}

struct LiveView: View {
    @ObservedObject var workout: WorkoutManager

    var body: some View {
        TabView {
            metrics
            controls
        }
        .tabViewStyle(.verticalPage)
    }

    private var metrics: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 2) {
                if let name = workout.workoutName {
                    Text(name).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(formatDuration(workout.started.map { ctx.date.timeIntervalSince($0) } ?? 0))
                    .font(.system(.title, design: .rounded).monospacedDigit()).foregroundStyle(.yellow)
                Label(workout.heartRate.map(String.init) ?? "–", systemImage: "heart.fill")
                    .font(.system(.title2, design: .rounded).monospacedDigit()).foregroundStyle(.red)
                Text(workout.padSpeedKmh.map { String(format: "%.1f km/h", $0) } ?? "Pad: –")
                    .font(.system(.title3, design: .rounded).monospacedDigit())
                Text(String(format: "%.2f km · %.0f kcal", workout.padDistanceM / 1000, workout.activeKcal))
                    .font(.footnote.monospacedDigit())
                Label(workout.phoneLinked ? "Linked to iPhone" : "iPhone not linked",
                      systemImage: workout.phoneLinked ? "iphone" : "iphone.slash")
                    .font(.footnote).foregroundStyle(.secondary)
                if workout.paused { Text("Paused").font(.footnote).foregroundStyle(.orange) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Button { workout.togglePause() } label: {
                Label(workout.paused ? "Resume" : "Pause", systemImage: workout.paused ? "play.fill" : "pause.fill")
            }
            .tint(.yellow)
            Button(role: .destructive) { workout.end() } label: { Label("End", systemImage: "xmark") }
            Text("Ending a workout on the Mac ends it here too.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
