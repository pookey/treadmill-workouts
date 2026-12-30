import PadKit
import SwiftUI
#if os(iOS)
import UIKit

/// A workout run outside with this iPhone.
struct OutdoorRunView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var runner: OutdoorRunner
    @ObservedObject var hr: HeartRateMonitor
    @ObservedObject var location = LocationSource.shared

    /// Until you start, so it doesn't lock while you wait for the GPS. Then it may: the cues go on in your
    /// pocket, unless there's no location to keep the app awake.
    private var stayAwake: Bool { runner.state == .ready || (runner.active && [.denied, .reduced].contains(location.access)) }

    var body: some View {
        OutdoorScreen(model: model, status: runner.liveStatus, trace: runner.trace, runner: runner) { c in
            Task { await runner.perform(c) }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = stayAwake }
        .onChange(of: stayAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

/// Whether there's a good position to go by, and what to do if there isn't.
private struct GPSStatus: View {
    @ObservedObject var runner: OutdoorRunner
    @ObservedObject var location = LocationSource.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch location.access {
        case .denied:
            WarningLine(text: "Walking Pad can't use your location, so there's no pace or distance, and the cues stop when the screen locks. Allow it in Settings, under Location.")
            settings
        case .reduced:
            WarningLine(text: "Walking Pad only gets your rough location, which isn't enough for a pace or distance.")
            HStack(spacing: 10) {
                Button("Use Precise Location") { location.askForPrecise() }.buttonStyle(.bordered)
                settings
            }
        case .asking, .allowed:
            if runner.state == .ready { signal }
        }
    }

    private var settings: some View {
        Button("Open Settings") { URL(string: UIApplication.openSettingsURLString).map { openURL($0) } }.buttonStyle(.bordered)
    }

    private var signal: some View {
        let good = runner.accuracyM.map { $0 <= 20 } ?? false
        return Label {
            Text(runner.accuracyM.map { m in
                good ? "GPS ready, to within \(Int(m.rounded(.up))) m" : "GPS is weak, to within \(Int(m.rounded(.up))) m. Give it a moment."
            } ?? "Looking for GPS. It needs a clear view of the sky.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: good ? "location.fill" : "location") }
            .font(.callout.weight(.semibold))
            .foregroundStyle(good ? Color.green : .orange)
    }
}
#endif

/// The screen of a workout run outside: the same for one run here (`runner`) and one mirrored from the iPhone.
/// Read at arm's length and in the sun, so what to do now is big and in plain colours.
struct OutdoorScreen: View {
    @ObservedObject var model: AppModel
    let status: LiveStatus
    let trace: [(t: Double, speed: Double, hr: Int?)]
    let runner: OutdoorRunner?
    let send: (LiveCommand) -> Void
    @State private var confirmEnd = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var height

    private var workout: Workout { status.workout }
    private var located: (index: Int, into: Double) { let l = workout.locate(status.clock); return (l.0, l.1) }
    private var step: Step? { workout.steps.indices.contains(located.index) ? workout.steps[located.index] : nil }
    private var next: Step? { workout.steps.indices.contains(located.index + 1) ? workout.steps[located.index + 1] : nil }
    private var state: OutdoorRunner.State { .init(rawValue: status.state) ?? .running }
    private var scale: Double { status.speedScale ?? 1 }
    private var landscape: Bool { compactLayout && height == .compact }
    private var bandColour: Color { status.target.map { Zones.colour(workout.zone(at: status.clock, kmh: $0)) } ?? Zones.colour(1) }

    var body: some View {
        Group {
            if state == .done {
                ScrollView { OutdoorFinishedView(model: model, status: status, trace: trace, runner: runner) }
            } else {
                running
            }
        }
        .confirmationDialog("End the workout and save it?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End & Save", role: .destructive) { send(.end) }
            Button("Keep Going", role: .cancel) {}
        }
        .onChange(of: confirmEnd) { _, open in runner?.holdClock = open }
        // Locked or put away with the question open: that's no answer, and the workout has to move on.
        .onChange(of: phase) { _, p in
            guard let runner, p != .active else { return }
            confirmEnd = false
            runner.holdClock = false
        }
    }

    private var running: some View {
        VStack(spacing: 0) {
            ScrollView { content.padding(.horizontal, compactLayout ? 16 : 24).padding(.top, compactLayout ? 8 : 24).padding(.bottom, 12) }
            controls
                .padding(.horizontal, compactLayout ? 16 : 24).padding(.top, 10).padding(.bottom, compactLayout ? 8 : 20)
                .background(.bar)
        }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: landscape ? 8 : 12) {
            header
            // Before the start, the header says how the GPS is doing.
            if let w = status.warning, runner == nil || state != .ready { WarningLine(text: w) }
            if landscape {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 8) { mainTile; guidance }
                    VStack(spacing: 8) { paceRow; bodyRow; totals }
                }
                .dynamicTypeSize(...DynamicTypeSize.large)
            } else {
                mainTile
                guidance
                paceRow
                bodyRow
                chart.frame(height: compactLayout ? 110 : 220)
                totals
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(workout.name).font(compactLayout ? .title2.bold() : .title.bold()).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                if runner == nil {
                    Label("Outside with \(status.device)", systemImage: "figure.run").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                } else if state == .ready {
                    Button("Close") { model.closeOutside() }
                }
            }
            #if os(iOS)
            if let runner { GPSStatus(runner: runner) }
            #endif
            if !stateText.isEmpty {
                HStack(spacing: 6) {
                    if state == .finishing { ProgressView().controlSize(.small) }
                    if state == .paused { Image(systemName: "pause.circle.fill") }
                    Text(stateText).fixedSize(horizontal: false, vertical: true)
                }
                .font(state == .paused ? .headline : .callout)
                .foregroundStyle(state == .paused ? Color.orange : .secondary)
            }
        }
    }

    private var stateText: String {
        if !status.message.isEmpty { return status.message }
        switch state {
        case .ready: return "It counts down 3-2-1 when you press Start. The iPhone can then go in your pocket: the cues carry on with the screen locked."
        case .paused: return "Paused"
        default: return ""
        }
    }

    // MARK: Tiles

    private var mainTile: some View {
        Tile(title: mainTitle, value: mainValue, size: landscape ? 44 : 76, accent: bandColour,
             valueColour: state == .paused ? .orange : MetricColour.time) {
            VStack(alignment: .leading, spacing: 3) {
                if workout.free != nil {
                    if let goal { ProgressView(value: goal).tint(bandColour).accessibilityLabel("Goal") }
                } else if let step {
                    HStack(spacing: 8) {
                        Text(step.label.isEmpty ? step.paceText(scale) : step.label).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.7)
                        BandLabel(text: workout.zoneName(at: status.clock, kmh: status.target), colour: bandColour)
                    }
                    Text(next.map { "Next: \($0.paceSummary(scale))" } ?? "Last step").font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
    }

    private var goal: Double? {
        switch workout.free {
        case let .seconds(s)?: min(1, status.clock / Double(max(s, 1)))
        case let .metres(m)?: min(1, Double(status.distanceM) / Double(max(m, 1)))
        default: nil
        }
    }

    private var mainTitle: String {
        switch workout.free {
        case .none?: "Time"
        case .seconds?: "Time left"
        case let .metres(m)?: "Time · goal \(km(m))"
        case nil: "Time left · step \(min(located.index + 1, workout.steps.count)) of \(workout.steps.count)"
        }
    }

    private var mainValue: String {
        if let free = workout.free {
            if case let .seconds(s) = free { return formatDuration(max(0, Double(s) - status.clock)) }
            return formatDuration(status.clock)
        }
        return formatDuration(step.map { Double($0.duration) - located.into } ?? 0)
    }

    /// What to do about your pace, in a word. Always there with a target, so the figures below stay put.
    @ViewBuilder private var guidance: some View {
        if let target = status.target {
            let hint = state == .running ? status.paceHint : nil
            Label(hint?.words ?? "Aim for \(Pace.text(target)) /km", systemImage: hint?.symbol ?? "target")
                .font(.system(size: landscape ? 24 : 32, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5)
                .foregroundStyle(hint == nil ? Color.primary : .black)
                .frame(maxWidth: .infinity, minHeight: landscape ? 44 : 60)
                .background(RoundedRectangle(cornerRadius: 14).fill(hint?.colour ?? Color.white.opacity(0.12)))
        }
    }

    private var paceRow: some View {
        HStack(alignment: .top, spacing: 10) {
            pace("Pace now", status.speedKmh, hintColour)
            if workout.free == nil || status.target != nil {
                pace(status.speedScale.map { String(format: "Target %+.0f%%", ($0 - 1) * 100) } ?? "Target", status.target, bandColour)
            }
        }
    }

    private var hintColour: Color {
        guard state == .running, let h = status.paceHint, h != .onPace else { return .primary }
        return h.colour
    }

    /// Minutes a kilometre, with km/h small below.
    private func pace(_ title: String, _ kmh: Double?, _ colour: Color) -> some View {
        Tile(title: "\(title) /km", value: kmh.map(Pace.text) ?? "–", size: landscape ? 32 : 50, valueColour: colour) {
            Text(kmh.map { String(format: "%.1f km/h", $0) } ?? " ").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var bodyRow: some View {
        let bpm = runner != nil ? model.hr.current : status.heartRate
        let zone = bpm.flatMap { b in model.hrZones?.lastIndex { b >= $0.low } }
        return HStack(spacing: 10) {
            Tile(title: zone.map { "Heart · Z\($0 + 1)" } ?? "Heart", value: bpm.map(String.init) ?? "–", size: landscape ? 26 : 36,
                 valueColour: zone.map { Zones.heart($0) } ?? Zones.heartRed)
            Tile(title: "Distance", value: km(status.distanceM), size: landscape ? 26 : 36, valueColour: MetricColour.distance)
        }
    }

    private var chart: some View {
        ProfileChart(workout: workout.free == nil ? workout : Workout(name: workout.name, steps: [Step(max(600, Int(status.clock * 1.15)), 0)]),
                     clock: status.clock, trace: trace, showAxes: true, pace: true)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
    }

    private var totals: some View {
        HStack(alignment: .top, spacing: 10) {
            SmallStat(title: "Elapsed", value: formatDuration(status.clock) + (workout.free == nil ? " / \(formatDuration(Double(workout.duration)))" : ""))
            SmallStat(title: "kcal", value: "\(status.kcal)")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }

    // MARK: Controls

    private var going: Bool { state == .running || state == .starting }
    private var canAdjust: Bool { workout.free == nil && [.running, .paused, .starting].contains(state) }

    private var controls: some View {
        let stack = landscape || !compactLayout ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
        return stack {
            HStack(spacing: 10) {
                if canAdjust { adjust(.slower, "minus", "5% slower", .downArrow) }
                Button { send(going ? .pause : .resume) } label: {
                    wide(going ? "Pause" : state == .ready ? "Start" : "Resume",
                         going ? "pause.fill" : state == .ready ? "play.fill" : "arrow.clockwise").font(.title3.bold())
                }
                .buttonStyle(WorkoutButtonStyle(state == .ready ? .green : .yellow, filled: true))
                .keyboardShortcut(.space, modifiers: [])
                if canAdjust { adjust(.faster, "plus", "5% faster", .upArrow) }
            }
            if state != .ready {
                HStack(spacing: 10) {
                    Button { confirmEnd = true } label: { wide("End", "xmark") }
                        .buttonStyle(WorkoutButtonStyle(.red))
                        .accessibilityLabel("End and save")
                    if workout.free == nil {
                        Button { send(.skip) } label: { wide("Skip Step", "forward.end.fill") }
                            .buttonStyle(WorkoutButtonStyle(.green))
                        Menu {
                            Button { send(.repeatStep) } label: { Label("Start This Step Again", systemImage: "arrow.counterclockwise") }
                            Button { send(.coolDown) } label: { Label("Cool Down Now", systemImage: "wind") }
                                .disabled(!workout.canCoolDown(at: status.clock))
                        } label: { wide("More", "ellipsis") }
                            .menuIndicator(.hidden)
                            .menuStyle(.button)
                            .buttonStyle(WorkoutButtonStyle(.white))
                            #if os(macOS)
                            .fixedSize()
                            #endif
                    }
                }
            }
        }
        .disabled(state == .finishing)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)  // as on the treadmill's screen
    }

    private func wide(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: compactLayout ? .infinity : nil)
    }

    private func adjust(_ c: LiveCommand, _ symbol: String, _ label: String, _ key: KeyEquivalent) -> some View {
        Button { send(c) } label: { Image(systemName: symbol).font(.title2.bold()).frame(width: 40) }
            .buttonStyle(WorkoutButtonStyle(.white))
            .keyboardShortcut(key, modifiers: [])
            .accessibilityLabel(label)
            .help(label)
    }
}

/// After a run outside: what you did.
private struct OutdoorFinishedView: View {
    @ObservedObject var model: AppModel
    let status: LiveStatus
    let trace: [(t: Double, speed: Double, hr: Int?)]
    let runner: OutdoorRunner?

    var body: some View {
        let hrs = trace.compactMap(\.hr)
        VStack(alignment: .leading, spacing: 14) {
            Label(runner == nil ? "Finished on \(status.device)" : "Workout done", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.green)
            Text(status.workout.name).font(.title.bold())
            if !status.message.isEmpty { WarningLine(text: status.message) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compactLayout ? 150 : 200), spacing: 12)], spacing: 12) {
                Tile(title: "Distance", value: km(status.distanceM), size: 34, valueColour: MetricColour.distance)
                Tile(title: "Total Time", value: formatDuration(movingSeconds), size: 34, valueColour: MetricColour.time)
                Tile(title: "Avg. Pace", value: "\(Pace.text(averageKmh)) /km", size: 34)
                Tile(title: "Active Energy", value: "\(status.kcal) kcal", size: 34, valueColour: MetricColour.energy)
                if let top = hrs.max() {
                    Tile(title: "Heart Rate", value: "\(hrs.reduce(0, +) / hrs.count) avg · \(top) max", size: 26, valueColour: Zones.heartRed)
                }
                if let up = status.ascentM, up >= 1 { Tile(title: "Climbed", value: "\(Int(up.rounded())) m", size: 34) }
            }
            if let zones = model.hrZones, !hrs.isEmpty { ZoneBars(zones: zones, seconds: zoneSeconds(zones, trace)) }
            ProfileChart(workout: status.workout.free == nil ? status.workout : Workout(name: "", steps: [Step(max(1, Int(status.clock)), 0)]),
                         clock: status.clock, trace: trace, showAxes: true, pace: true)
                .frame(height: compactLayout ? 150 : 220).padding(10)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
            if let note = runner?.healthNote { Label(note, systemImage: "heart.text.square").foregroundStyle(.secondary) }
            HStack(spacing: 10) {
                Button { if runner != nil { model.closeOutside() } else { model.dismissRemote() } } label: {
                    Text("Done").frame(maxWidth: compactLayout ? .infinity : nil)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                if let url = runner?.savedURL {
                    ShareLink(item: url) { Label("FIT File", systemImage: "square.and.arrow.up") }.buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
        }
        .padding(compactLayout ? 16 : 24)
        .frame(maxWidth: 900)
    }

    private var movingSeconds: Double {
        if let runner { return runner.movingSeconds }
        return model.remoteTally.flatMap { $0.sessionID == status.sessionID ? $0.movingSeconds : nil } ?? status.clock
    }

    private var averageKmh: Double { movingSeconds > 0 ? Double(status.distanceM) / movingSeconds * 3.6 : 0 }
}

// MARK: - Pieces

extension PaceHint {
    var words: String {
        switch self {
        case .faster: "Speed up"
        case .slower: "Ease off"
        case .onPace: "On pace"
        }
    }
    var symbol: String {
        switch self {
        case .faster: "arrow.up"
        case .slower: "arrow.down"
        case .onPace: "checkmark"
        }
    }
    var colour: Color {
        switch self {
        case .faster: .orange
        case .slower: .cyan
        case .onPace: .green
        }
    }
}

extension Step {
    /// "5:05 /km", or "7:30–5:00 /km" for a ramp. `scale` is the adjustment made on the way.
    func paceText(_ scale: Double = 1) -> String {
        Pace.text(speedFrom * scale) + (isRamp ? "–\(Pace.text(speedEnd * scale))" : "") + " /km"
    }
    /// "4:00 @ 5:05 /km Hard".
    func paceSummary(_ scale: Double = 1) -> String {
        "\(formatDuration(Double(duration))) @ \(paceText(scale))" + (label.isEmpty ? "" : " \(label)")
    }
}
