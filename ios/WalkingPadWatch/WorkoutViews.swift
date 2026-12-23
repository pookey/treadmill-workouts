import PadKit
import SwiftUI

// A workout under way, laid out like Apple's Workout app: the metrics in large type, the buttons one swipe
// to the left of them, and the speed one swipe to the right (where Apple has the music).

/// A pad workout running on the iPhone or Mac.
struct PadWorkoutView: View {
    @ObservedObject var workout: WorkoutManager
    let status: LiveStatus
    @State private var page = WorkoutPage.metrics
    @State private var confirmEnd = false

    private var located: (index: Int, into: Double) { let l = status.workout.locate(status.clock); return (l.0, l.1) }
    private var steps: [Step] { status.workout.steps }
    private var step: Step? { located.index < steps.count ? steps[located.index] : nil }
    private var next: Step? { located.index + 1 < steps.count ? steps[located.index + 1] : nil }
    private var zoneColour: Color {
        status.target.map { WatchZones.colour(status.workout.zone(at: status.clock, kmh: $0)) } ?? .gray
    }
    private var free: Bool { status.workout.free != nil }
    private var paused: Bool { status.state == "paused" }

    var body: some View {
        TabView(selection: $page) {
            controls.tag(WorkoutPage.controls)
            metrics.tag(WorkoutPage.metrics)
            speed.tag(WorkoutPage.speed)
        }
        .workoutPages($page, running: status.state == "running")
        .confirmationDialog("End and save the workout?", isPresented: $confirmEnd) {
            Button("End & Save", role: .destructive) { workout.end() }
        }
        .overlay(alignment: .bottom) { CommandBanner(state: workout.commandState) }
    }

    // MARK: Metrics

    /// Something to act on.
    private var warning: String? {
        status.warning ?? (status.state == "error" && !status.message.isEmpty ? status.message : nil)
    }

    private var metrics: some View {
        MetricLines(lines: warning == nil ? 4.9 : 6.3) { unit in
            Text(stateLine.text).font(.system(size: unit * 0.5, weight: .semibold, design: .rounded))
                .foregroundStyle(stateLine.colour).lineLimit(1).minimumScaleFactor(0.7)
                .frame(height: unit * 0.65)
            MetricLine(value: time, size: unit * 1.25, colour: paused ? .orange : .yellow)
            HStack(alignment: .firstTextBaseline, spacing: unit * 0.2) {
                MetricLine(value: String(format: "%.1f", status.speedKmh), unit: "KM/H", size: unit)
                if status.state == "running" || status.state == "starting", let t = status.target, abs(t - status.speedKmh) >= 0.15 {
                    Text("→ " + String(format: "%.1f", t)).font(.system(size: unit * 0.55, weight: .semibold, design: .rounded))
                        .foregroundStyle(zoneColour).lineLimit(1)
                        .accessibilityLabel(String(format: "going to %.1f", t))
                } else if let up = status.inclinePct, abs(up) >= 0.1 {
                    Text(formatIncline(up)).font(.system(size: unit * 0.55, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityLabel("Incline \(formatIncline(up))")
                }
            }
            MetricLine(value: (workout.heartRate ?? status.heartRate).map(String.init) ?? "--", symbol: "heart.fill", size: unit)
            if let w = warning {
                // In full, in place of the distance: it's something to act on.
                Text(w).font(.system(size: 15, weight: .semibold)).foregroundStyle(.yellow)
                    .minimumScaleFactor(0.6).frame(height: unit * 2.4, alignment: .topLeading)
            } else {
                MetricLine(value: String(format: "%.2f", Double(status.distanceM) / 1000), unit: "KM", size: unit)
            }
        }
    }

    /// Time left in the step; on a free walk without a time to reach, the time so far.
    private var time: String {
        switch status.workout.free {
        case let .seconds(s)?: formatDuration(Double(s) - status.clock)
        case .some: formatDuration(status.clock)
        case nil: formatDuration(step.map { Double($0.duration) - located.into } ?? 0)
        }
    }

    private var stateLine: (text: String, colour: Color) {
        switch status.state {
        case "paused": return ("Paused", .orange)
        case "starting": return ("Belt starting…", .green)
        case "finishing": return ("Stopping the belt…", .orange)
        default: break
        }
        switch status.workout.free {
        case .seconds?: return ("Time left", zoneColour)
        case let .metres(m)?: return (String(format: "Goal %.2f km", Double(m) / 1000), zoneColour)
        case .some: return ("Free walk", zoneColour)
        case nil: break
        }
        guard let step else { return ("Finished", .green) }
        let name = step.label.isEmpty ? status.workout.zoneName(at: status.clock, kmh: status.target) : step.label
        return ("\(located.index + 1)/\(steps.count) \(name)", zoneColour)
    }

    // MARK: Controls

    private var controls: some View {
        ControlGrid {
            ControlButton("End", "xmark", .red) { confirmEnd = true }
            if paused || status.state == "error" {
                ControlButton("Resume", "arrow.clockwise", .yellow) { workout.command(.resume) }
            } else {
                ControlButton("Pause", "pause.fill", .yellow) { workout.command(.pause) }
            }
            if !status.isTest, status.workout.canCoolDown(at: status.clock) {
                ControlButton("Cool Down", "wind", .cyan) { workout.command(.coolDown) }
            }
            if status.isTest {
                ControlButton("Stop Test", "flag.checkered", .green) { workout.command(.stopTest) }
            } else if !free {
                ControlButton("Skip Step", "forward.end.fill", .green) { workout.command(.skip) }
            }
        }
        .disabled(status.state == "finishing")
    }

    // MARK: Speed

    private var speed: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    if !status.isTest { SpeedButton(symbol: "minus", label: "Slower") { workout.command(.slower) } }
                    VStack(spacing: 0) {
                        Text(status.target.map { String(format: "%.1f", $0) } ?? "--")
                            .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(zoneColour).lineLimit(1).minimumScaleFactor(0.6)
                        Text("KM/H").font(.system(.caption2, design: .rounded).bold()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine).accessibilityLabel("Target speed")
                    if !status.isTest { SpeedButton(symbol: "plus", label: "Faster") { workout.command(.faster) } }
                }
                .disabled(status.state == "finishing" || status.state == "error")
                if status.canIncline == true {
                    HStack {
                        SpeedButton(symbol: "arrow.down.right", label: "Less incline") { workout.command(.flatter) }
                        VStack(spacing: 0) {
                            Text((status.targetInclinePct ?? status.inclinePct).map(formatIncline) ?? "--")
                                .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.6)
                            Text("INCLINE").font(.system(.caption2, design: .rounded).bold())
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        SpeedButton(symbol: "arrow.up.right", label: "More incline") { workout.command(.steeper) }
                    }
                    .disabled(status.state == "finishing" || status.state == "error")
                }
                if !free {
                    MiniProfile(workout: status.workout, clock: status.clock)
                        .frame(height: 30).clipShape(RoundedRectangle(cornerRadius: 4))
                    if let next {
                        Text(next.label.isEmpty ? "Next step" : "Next: \(next.label)").foregroundStyle(.primary).lineLimit(1)
                        Text(String(format: next.isRamp ? "%.1f–%.1f km/h · " : "%.1f km/h · ", next.speedFrom, next.speedEnd)
                             + (next.incline.map { formatIncline($0) + " · " } ?? "")
                             + formatDuration(Double(next.duration))).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    } else {
                        Text("Last step").foregroundStyle(.primary)
                    }
                    Text("\(formatDuration(status.clock)) of \(formatDuration(Double(status.workout.duration)))").monospacedDigit()
                }
                Text("Running on \(status.device)")
            }
            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .scenePadding(.horizontal).padding(.bottom, 16)  // clear of the page dots
        }
    }
}

/// A walk or run recorded by the Watch alone.
struct RecordView: View {
    @ObservedObject var workout: WorkoutManager
    @State private var page = WorkoutPage.metrics

    var body: some View {
        TabView(selection: $page) {
            ControlGrid {
                ControlButton("End", "xmark", .red) { workout.end() }
                ControlButton(workout.paused ? "Resume" : "Pause", workout.paused ? "arrow.clockwise" : "pause.fill", .yellow) {
                    workout.togglePause()
                }
            }
            .tag(WorkoutPage.controls)
            metrics.tag(WorkoutPage.metrics)
        }
        .workoutPages($page, running: !workout.paused)
    }

    private var metrics: some View {
        TimelineView(.periodic(from: workout.started ?? .now, by: 1)) { ctx in
            MetricLines(lines: 4.9) { unit in
                Text(workout.paused ? "Paused" : workout.phoneLinked ? "Linked to iPhone" : "Watch only")
                    .font(.system(size: unit * 0.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(workout.paused ? .orange : .green).lineLimit(1).frame(height: unit * 0.65)
                MetricLine(value: formatDuration(workout.elapsed(at: ctx.date)), size: unit * 1.25,
                           colour: workout.paused ? .orange : .yellow)
                MetricLine(value: workout.heartRate.map(String.init) ?? "--", symbol: "heart.fill", size: unit)
                MetricLine(value: String(format: "%.0f", workout.activeKcal), unit: "KCAL", size: unit)
                if let v = workout.padSpeedKmh {
                    MetricLine(value: String(format: "%.1f", v), unit: "KM/H", size: unit)
                }
            }
        }
    }
}

/// What you did, once it's over.
struct SummaryView: View {
    let result: WorkoutResult
    let done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(result.name).font(.headline).lineLimit(2)
                if !result.warning.isEmpty { Text(result.warning).font(.footnote.bold()).foregroundStyle(.yellow) }
                line("Total Time", formatDuration(result.seconds), "", .yellow)
                if let d = result.distanceM { line("Distance", String(format: "%.2f", Double(d) / 1000), "KM", .cyan) }
                if let k = result.kcal { line("Active Energy", "\(k)", "KCAL", .pink) }
                if let h = result.averageHR { line("Avg. Heart Rate", "\(h)", "BPM", .red) }
                if let s = result.steps, s > 0 { line("Steps", "\(s)", "", .green) }
                if !result.note.isEmpty { Text(result.note).font(.footnote).foregroundStyle(.secondary) }
                Button("Done", action: done).padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scenePadding(.horizontal)
        }
        .navigationTitle("Summary")
    }

    private func line(_ title: String, _ value: String, _ unit: String, _ colour: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.footnote)
            MetricLine(value: value, unit: unit, size: 32, colour: colour)
            Divider()
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Parts

enum WorkoutPage { case controls, metrics, speed }

extension View {
    /// Side-by-side pages that go back to the metrics when the workout resumes and when the wrist goes down.
    func workoutPages(_ page: Binding<WorkoutPage>, running: Bool) -> some View {
        modifier(WorkoutPagesStyle(page: page, running: running))
    }
}

private struct WorkoutPagesStyle: ViewModifier {
    @Binding var page: WorkoutPage
    let running: Bool
    @Environment(\.isLuminanceReduced) private var wristDown

    func body(content: Content) -> some View {
        content
            .tabViewStyle(.page(indexDisplayMode: wristDown ? .never : .automatic))
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: running) { _, now in if now { withAnimation { page = .metrics } } }
            .onChange(of: wristDown) { _, down in if down { page = .metrics } }
    }
}

/// Lines of figures that fill the screen, whatever the Watch's size. `lines` is their total height, in
/// normal lines; `content` gets the height of one. They run down beside the page dots, like Apple's.
struct MetricLines<Content: View>: View {
    let lines: Double
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 0) { content(geo.size.height / lines) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .scenePadding(.horizontal)
        .padding(.bottom, 14)
        .ignoresSafeArea(edges: .bottom)
    }
}

/// One figure, with its unit or symbol in small type after it.
struct MetricLine: View {
    let value: String
    var unit = ""
    var symbol: String?
    /// The height of the line.
    let size: CGFloat
    var colour = Color.white

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.08) {
            Text(value).font(.system(size: size * 0.88, weight: .medium, design: .rounded).monospacedDigit())
            if !unit.isEmpty { Text(unit).font(.system(size: size * 0.45, weight: .semibold, design: .rounded)) }
            if let symbol { Image(systemName: symbol).font(.system(size: size * 0.5)).foregroundStyle(.red) }
        }
        .foregroundStyle(colour).lineLimit(1).minimumScaleFactor(0.6)
        .frame(height: size)
        .accessibilityElement(children: .combine)
    }
}

/// Two large buttons a row.
struct ControlGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) { content }
                .scenePadding(.horizontal)
        }
    }
}

struct ControlButton: View {
    let title: String
    let symbol: String
    let tint: Color
    let action: () -> Void

    init(_ title: String, _ symbol: String, _ tint: Color, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.action = action
    }

    var body: some View {
        VStack(spacing: 2) {
            Button(action: action) { Image(systemName: symbol).font(.title2.bold()) }
                .tint(tint).accessibilityLabel(title)
            Text(title).font(.footnote).lineLimit(1).minimumScaleFactor(0.7).accessibilityHidden(true)
        }
    }
}

private struct SpeedButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.title3.bold()) }
            .buttonStyle(.bordered).buttonBorderShape(.circle).accessibilityLabel(label)
    }
}

/// What became of the last button press: a pause that didn't arrive must not look like one that did.
struct CommandBanner: View {
    let state: WorkoutManager.CommandState?

    var body: some View {
        if let state {
            Label(text(state), systemImage: state == .failed ? "exclamationmark.triangle.fill" : state == .sent ? "checkmark" : "arrow.up")
                .font(.footnote.bold())
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(state == .failed ? Color.red : Color.gray.opacity(0.9)))
        }
    }

    private func text(_ s: WorkoutManager.CommandState) -> String {
        switch s {
        case .sending: "Sending…"
        case .sent: "Sent"
        case .failed: "Not reached. Use the pad's remote"
        }
    }
}
