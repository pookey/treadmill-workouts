import PadKit
import SwiftUI

/// The workouts to choose from, as cards.
struct StartView: View {
    @ObservedObject var workout: WorkoutManager

    var body: some View {
        List {
            if !workout.message.isEmpty {
                Text(workout.message).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            Section {
                ForEach(workout.library) { w in
                    NavigationLink(value: w.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(w.name).font(.headline).lineLimit(2)
                            Text(formatDuration(Double(w.duration)))
                                .font(.system(.body, design: .rounded).monospacedDigit()).foregroundStyle(.yellow)
                            MiniProfile(workout: w).frame(height: 24).clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .padding(.vertical, 6)
                    }
                }
            } footer: {
                if workout.library.isEmpty { Text("Your workouts appear here once the iPhone app has been opened.") }
            }
            Section("Record without the pad") {
                Button { Task { await workout.start(run: false) } } label: { Label("Walk", systemImage: "figure.walk") }
                Button { Task { await workout.start(run: true) } } label: { Label("Run", systemImage: "figure.run") }
            }
            Section {
                HapticsToggle()
                VoiceToggle()
            }
        }
        .navigationTitle("Walking Pad")
        .navigationDestination(for: String.self) { id in
            if let w = workout.library.first(where: { $0.id == id }) { WorkoutPageView(workout: workout, chosen: w) }
        }
        .task { await workout.requestAuthorization() }
    }
}

/// A workout open on the iPhone or Mac, waiting for Start.
struct ReadyView: View {
    @ObservedObject var workout: WorkoutManager
    let status: LiveStatus

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                WorkoutHeading(workout: status.workout)
                if let w = status.warning { Text(w).font(.footnote).foregroundStyle(.yellow) }
                Button { workout.command(.resume) } label: {
                    Label("Start", systemImage: "play.fill").font(.title3.bold())
                }
                .buttonStyle(.borderedProminent).tint(.green).foregroundStyle(.black)
                Text(status.outdoor == true ? "Counts down 3-2-1." : "The belt counts down 3-2-1.").font(.footnote).foregroundStyle(.secondary)
            }
            .scenePadding(.horizontal)
        }
        .navigationTitle("Ready")
        .overlay(alignment: .bottom) { CommandBanner(state: workout.commandState, outdoor: status.outdoor == true) }
    }
}

/// Taps on the wrist before and at each step change, and outside to speed up or ease off.
struct HapticsToggle: View {
    @AppStorage(WorkoutManager.hapticsKey) private var haptics = true

    var body: some View {
        Toggle("Step taps", isOn: $haptics).font(.footnote)
    }
}
