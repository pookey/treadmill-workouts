import PadKit
import SwiftUI

/// The workouts to choose from, as cards.
struct StartView: View {
    @ObservedObject var workout: WorkoutManager

    var body: some View {
        List {
            if !workout.phoneReachable {
                Label("Open Walking Pad on your iPhone", systemImage: "iphone.slash")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            if !workout.message.isEmpty {
                Text(workout.message).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            Section {
                ForEach(workout.library) { w in
                    Button { workout.choose(w) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(w.name).font(.headline).lineLimit(2)
                            Text(formatDuration(Double(w.duration)))
                                .font(.system(.body, design: .rounded).monospacedDigit()).foregroundStyle(.yellow)
                            MiniProfile(workout: w).frame(height: 24).clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .padding(.vertical, 6)
                    }
                    .disabled(!workout.phoneReachable)
                }
            } footer: {
                if workout.library.isEmpty { Text("Your workouts appear here once the iPhone app has been opened.") }
            }
            Section("Record without the pad") {
                Button { Task { await workout.start(run: false) } } label: { Label("Walk", systemImage: "figure.walk") }
                Button { Task { await workout.start(run: true) } } label: { Label("Run", systemImage: "figure.run") }
            }
            Section { HapticsToggle() }
        }
        .navigationTitle("Walking Pad")
        .task { await workout.requestAuthorization() }
    }
}

/// A pad workout open on the iPhone or Mac, waiting for Start.
struct ReadyView: View {
    @ObservedObject var workout: WorkoutManager
    let status: LiveStatus

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(status.workout.name).font(.headline).lineLimit(2)
                if status.workout.free == nil {
                    Text(formatDuration(Double(status.workout.duration)))
                        .font(.system(.title3, design: .rounded).monospacedDigit()).foregroundStyle(.yellow)
                    MiniProfile(workout: status.workout).frame(height: 28).clipShape(RoundedRectangle(cornerRadius: 4))
                }
                if let w = status.warning { Text(w).font(.footnote).foregroundStyle(.yellow) }
                Button { workout.command(.resume) } label: {
                    Label("Start", systemImage: "play.fill").font(.title3.bold())
                }
                .buttonStyle(.borderedProminent).tint(.green).foregroundStyle(.black)
                Text("The belt counts down 3-2-1.").font(.footnote).foregroundStyle(.secondary)
            }
            .scenePadding(.horizontal)
        }
        .navigationTitle("Ready")
        .overlay(alignment: .bottom) { CommandBanner(state: workout.commandState) }
    }
}

/// Taps on the wrist before and at each step change of a pad workout.
struct HapticsToggle: View {
    @AppStorage(WorkoutManager.hapticsKey) private var haptics = true

    var body: some View {
        Toggle("Step taps", isOn: $haptics).font(.footnote)
    }
}
