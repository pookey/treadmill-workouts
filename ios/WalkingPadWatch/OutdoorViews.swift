import PadKit
import SwiftUI

/// A workout from the list: outside with the Watch alone, or on the treadmill through the iPhone.
struct WorkoutPageView: View {
    @ObservedObject var workout: WorkoutManager
    let chosen: Workout

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                WorkoutHeading(workout: chosen)
                Button { Task { await OutdoorWorkout.shared.open(chosen) } } label: {
                    Label("Run Outside", systemImage: "figure.run").font(.headline)
                }
                .buttonStyle(.borderedProminent).tint(.green).foregroundStyle(.black)
                Text("On this Watch. Your iPhone can stay at home.").font(.footnote).foregroundStyle(.secondary)
                Button { workout.choose(chosen) } label: {
                    Label("Treadmill", systemImage: "figure.walk").font(.headline)
                }
                .disabled(!workout.phoneReachable).padding(.top, 4)
                Text(workout.phoneReachable ? "Opens on your iPhone, ready to start." : "Open Walking Pad on your iPhone first.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .scenePadding(.horizontal)
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Its name, length and shape.
struct WorkoutHeading: View {
    let workout: Workout

    var body: some View {
        Text(workout.name).font(.headline).lineLimit(2)
        if workout.free == nil {
            Text(formatDuration(Double(workout.duration)))
                .font(.system(.title3, design: .rounded).monospacedDigit()).foregroundStyle(.yellow)
            MiniProfile(workout: workout).frame(height: 28).clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
}

/// Before a run outside: whether there's GPS, and Start, which doesn't wait for it.
struct OutdoorReadyView: View {
    @ObservedObject var outdoor: OutdoorWorkout
    let workout: Workout

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                WorkoutHeading(workout: workout)
                gps
                if !outdoor.message.isEmpty { Text(outdoor.message).font(.footnote).foregroundStyle(.yellow) }
                Button { outdoor.command(.resume) } label: {
                    Label("Start", systemImage: "play.fill").font(.title3.bold())
                }
                .buttonStyle(.borderedProminent).tint(.green).foregroundStyle(.black)
                Text("Counts down 3-2-1.").font(.footnote).foregroundStyle(.secondary)
                VoiceToggle()
                Button("Cancel") { outdoor.close() }
            }
            .scenePadding(.horizontal)
        }
        .navigationTitle("Outside")
        .task {
            while !Task.isCancelled {
                outdoor.checkFix()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    @ViewBuilder private var gps: some View {
        switch outdoor.gps {
        case .ready:
            Label("GPS ready", systemImage: "location.fill").font(.footnote.bold()).foregroundStyle(.green)
        case .finding:
            Label("Finding GPS…", systemImage: "location").font(.footnote.bold()).foregroundStyle(.orange)
            Text("You can start without it. The route begins once it's found.").font(.footnote).foregroundStyle(.secondary)
        case .denied:
            Label("Location is off", systemImage: "location.slash").font(.footnote.bold()).foregroundStyle(.yellow)
            Text("You can still run, without a route. To record it, allow location for Walking Pad in Settings › Privacy & Security.")
                .font(.footnote).foregroundStyle(.secondary)
        case .imprecise:
            Label("Precise Location is off", systemImage: "location.slash").font(.footnote.bold()).foregroundStyle(.yellow)
            Text("You can still run, without a route. To record it, turn on Precise Location for Walking Pad in Settings › Privacy & Security.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
