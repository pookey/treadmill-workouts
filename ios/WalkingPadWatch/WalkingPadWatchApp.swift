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
        Group {
            if let s = workout.status, workout.padLinked {
                PadWorkoutView(workout: workout, status: s)
            } else if workout.running {
                LiveView(workout: workout)
            } else {
                StartView(workout: workout)
            }
        }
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

/// The workout's shape: one bar per step, height = speed, colour = zone.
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
                let h = CGFloat(v / top) * size.height
                ctx.fill(Path(CGRect(x: x, y: size.height - h, width: w, height: h)),
                         with: .color(WatchZones.colour(workout.zone(v, step: i))))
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

struct StartView: View {
    @ObservedObject var workout: WorkoutManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Label(workout.phoneReachable ? "Linked to iPhone" : "Open Walking Pad on your iPhone",
                      systemImage: workout.phoneReachable ? "iphone" : "iphone.slash")
                    .font(.footnote).foregroundStyle(.secondary)
                if workout.library.isEmpty {
                    Text("Your workouts appear here once the iPhone app has been opened.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(workout.library) { w in
                    Button { workout.choose(w) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(w.name).font(.headline).lineLimit(1)
                            Text(formatDuration(Double(w.duration))).font(.caption2).foregroundStyle(.secondary)
                            MiniProfile(workout: w).frame(height: 22).clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                    }
                    .disabled(!workout.phoneReachable)
                }
                Text("Record only (no pad)").font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
                HStack {
                    Button { Task { await workout.start(run: false) } } label: { Image(systemName: "figure.walk") }
                        .tint(.green)
                    Button { Task { await workout.start(run: true) } } label: { Image(systemName: "figure.run") }
                        .tint(.orange)
                }
                if !workout.message.isEmpty {
                    Text(workout.message).font(.footnote).foregroundStyle(.secondary)
                }
                HapticsToggle().padding(.top, 6)
            }
        }
        .navigationTitle("Walking Pad")
        .task { await workout.requestAuthorization() }
    }
}

/// A pad workout running (or ready) on the iPhone or Mac: what to do now, and the controls.
struct PadWorkoutView: View {
    @ObservedObject var workout: WorkoutManager
    let status: LiveStatus
    @State private var confirmEnd = false

    private var located: (Int, Double) { status.workout.locate(status.clock) }
    private var step: Step? { located.0 < status.workout.steps.count ? status.workout.steps[located.0] : nil }
    private var target: Double? { status.workout.target(at: status.clock) }
    private var zoneColour: Color { target.map { WatchZones.colour(status.workout.zone(at: status.clock, kmh: $0)) } ?? .gray }
    private var hr: Int? { workout.heartRate ?? status.heartRate }

    var body: some View {
        TabView {
            now
            controls
        }
        .tabViewStyle(.verticalPage)
        .confirmationDialog("End and save the workout?", isPresented: $confirmEnd) {
            Button("End & Save", role: .destructive) { workout.end() }
        }
    }

    private var now: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(step.map { "\(located.0 + 1)/\(status.workout.steps.count) \($0.label.isEmpty ? "" : $0.label)" } ?? "Finished")
                    .font(.footnote).lineLimit(1)
                Spacer()
                if let t = target {
                    Text("Z\(status.workout.zone(at: status.clock, kmh: t))").font(.caption2.bold()).padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 4).fill(zoneColour)).foregroundStyle(.black)
                }
            }
            Text(formatDuration(step.map { Double($0.duration) - located.1 } ?? 0))
                .font(.system(size: 40, weight: .heavy, design: .rounded).monospacedDigit()).foregroundStyle(zoneColour)
            HStack(alignment: .firstTextBaseline) {
                Text(target.map { String(format: "%.1f", $0) } ?? "–").font(.title3.bold().monospacedDigit())
                Text(String(format: "belt %.1f km/h", status.speedKmh)).font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                Label(hr.map(String.init) ?? "–", systemImage: "heart.fill").foregroundStyle(.red)
                Spacer()
                Text(String(format: "%.2f km", Double(status.distanceM) / 1000)).font(.footnote.monospacedDigit())
            }
            MiniProfile(workout: status.workout, clock: status.clock).frame(height: 16).clipShape(RoundedRectangle(cornerRadius: 3))
            Text(stateLine).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stateLine: String {
        switch status.state {
        case "ready": "Ready on \(status.device). Swipe up to start."
        case "paused": "Paused · \(status.device)"
        case "starting": "Belt starting…"
        default: "\(formatDuration(status.clock)) / \(formatDuration(Double(status.workout.duration))) · \(status.device)"
        }
    }

    private var controls: some View {
        ScrollView {
            VStack(spacing: 8) {
                if status.state == "ready" || status.state == "paused" {
                    Button { workout.command(.resume) } label: {
                        Label(status.state == "ready" ? "Start (3-2-1)" : "Resume", systemImage: "play.fill")
                    }
                    .tint(.green)
                } else {
                    Button { workout.command(.pause) } label: { Label("Pause", systemImage: "pause.fill") }
                        .tint(.yellow)
                }
                if status.state != "ready" {
                    Button { workout.command(status.isTest ? .stopTest : .skip) } label: {
                        Label(status.isTest ? "Stop Test" : "Skip Step", systemImage: "forward.end.fill")
                    }
                    Button(role: .destructive) { confirmEnd = true } label: { Label("End", systemImage: "xmark") }
                }
                HapticsToggle()
            }
        }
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
            Text("Ending a pad workout on the iPhone or Mac ends it here too.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// Taps on the wrist before and at each step change of a pad workout.
struct HapticsToggle: View {
    @AppStorage(WorkoutManager.hapticsKey) private var haptics = true

    var body: some View {
        Toggle("Step taps", isOn: $haptics).font(.footnote)
    }
}
