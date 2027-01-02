import PadKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A workout running here.
struct RunView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var runner: WorkoutRunner
    @ObservedObject var pad: PadClient
    @ObservedObject var hr: HeartRateMonitor
    #if os(macOS)
    @State private var awake: NSObjectProtocol?
    #endif

    var body: some View {
        RunScreen(model: model, status: runner.liveStatus, trace: runner.trace, runner: runner) { c in
            Task { await runner.perform(c) }
        }
        .sheet(item: Binding(get: { runner.testResult.map(ResultBox.init) }, set: { _ in })) { box in
            FitnessTestResultView(model: model, result: box.result) { model.back() }
        }
        #if os(iOS)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #else
        // As on the iPhone: the numbers stay readable, and the Mac doesn't lock itself with the belt running.
        .onAppear { awake = awake ?? ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "A workout is open") }
        .onDisappear { awake.map(ProcessInfo.processInfo.endActivity); awake = nil }
        #endif
    }
}

/// A workout running on the other device (Mac or iPhone). The buttons act on it there.
struct MirrorView: View {
    @ObservedObject var model: AppModel
    let status: LiveStatus

    var body: some View {
        if status.outdoor == true {
            OutdoorScreen(model: model, status: status, trace: model.remoteTrace, runner: nil) { model.sendCommand($0) }
        } else {
            RunScreen(model: model, status: status, trace: model.remoteTrace, runner: nil) { model.sendCommand($0) }
        }
    }
}

/// The workout screen, the same for one running here (`runner`) and one mirrored from the other device.
struct RunScreen: View {
    @ObservedObject var model: AppModel
    let status: LiveStatus
    let trace: [(t: Double, speed: Double, hr: Int?)]
    let runner: WorkoutRunner?
    let send: (LiveCommand) -> Void
    @State private var confirmEnd = false
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var textSize

    private var workout: Workout { status.workout }
    private var located: (index: Int, into: Double) { let l = workout.locate(status.clock); return (l.0, l.1) }
    private var step: Step? { workout.steps.indices.contains(located.index) ? workout.steps[located.index] : nil }
    private var next: Step? { workout.steps.indices.contains(located.index + 1) ? workout.steps[located.index + 1] : nil }
    private var state: WorkoutRunner.State { .init(rawValue: status.state) ?? .running }
    private var landscape: Bool { compactLayout && height == .compact }
    private var bandColour: Color { status.target.map { Zones.colour(workout.zone(at: status.clock, kmh: $0)) } ?? Zones.colour(1) }

    var body: some View {
        Group {
            if state == .done {
                ScrollView { FinishedView(model: model, status: status, trace: trace, runner: runner) }
            } else {
                running
            }
        }
        .confirmationDialog(status.isTest ? "End the test and save it?" : "End the workout and save it?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End & Save", role: .destructive) { send(.end) }
            Button("Keep Going", role: .cancel) {}
        }
        // The workout clock waits while you decide (the belt keeps its speed).
        .onChange(of: confirmEnd) { _, open in runner?.holdClock = open }
    }

    // MARK: Running

    private var running: some View {
        VStack(spacing: 0) {
            if compactLayout {
                ScrollView { content.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12) }
                controls
                    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
                    .background(.bar)
            } else {
                content.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 14)
                controls.padding(.horizontal, 24).padding(.bottom, 20)
            }
        }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: landscape ? 8 : 12) {
            header
            if let w = status.warning { WarningLine(text: w) }
            if landscape {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 8) { mainTile; speedRow }
                    VStack(spacing: 8) { chart.frame(height: showIncline ? 64 : 104); inclineRow; totals }
                }
                .dynamicTypeSize(...DynamicTypeSize.large)  // so the belt speed stays above the buttons
            } else if compactLayout {
                mainTile
                speedRow
                inclineRow
                chart.frame(height: 130)
                totals
            } else {
                chart.frame(minHeight: 200, maxHeight: .infinity)
                HStack(alignment: .top, spacing: 14) { mainTile; speedRow }.fixedSize(horizontal: false, vertical: true)
                inclineRow
                totals
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(workout.name).font(compactLayout ? .title2.bold() : .title.bold()).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                if runner == nil {
                    Label(status.device, systemImage: "dot.radiowaves.left.and.right").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                } else if state == .ready {
                    Button("Close") { model.back() }
                }
            }
            if let runner, state == .ready || !runner.pad.connected {
                DeviceStatus(pad: runner.pad, hr: model.hr, peer: model.peerName, peerHas: model.peerHas)
            }
            if !stateText.isEmpty {
                HStack(spacing: 6) {
                    if state == .finishing || state == .starting { ProgressView().controlSize(.small) }
                    if let symbol = stateSymbol { Image(systemName: symbol) }
                    Text(stateText).fixedSize(horizontal: false, vertical: true)
                }
                .font(state == .paused || state == .error ? .headline : .callout)
                .foregroundStyle(state == .paused || state == .error ? Color.orange : .secondary)
            }
            if let test = runner?.test, [.ready, .starting, .running, .paused].contains(state) {
                Label(test.ending, systemImage: test.mode == .maximal ? "flag.checkered" : "heart.fill")
                    .font(.callout.bold()).foregroundStyle(test.mode.colour)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let runner, let g = runner.zoneGoalOption, state == .ready { lengthCard(runner, g) }
            if let runner, let m = runner.zoneMatcher, state == .ready {
                Toggle(isOn: Binding(get: { runner.zoneMatching }, set: { runner.setZoneMatching($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Zone Matcher", systemImage: "heart.fill").font(.headline)
                        Text(matcherText(m, on: runner.zoneMatching))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch).tint(.green)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
                .padding(.top, 4)
            }
            if let runner, !runner.pad.connected, model.peerName != nil, !runner.active {
                Button { model.takePad() } label: { Label("Use the \(model.pad.noun) on this \(compactLayout ? "iPhone" : "Mac")", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.bordered)
            }
        }
    }

    /// Fixed time or time in zone, and how much of it.
    private func lengthCard(_ runner: WorkoutRunner, _ g: ZoneGoal) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Session length", selection: Binding(get: { runner.zoneGoal != nil }, set: { runner.setZoneGoal($0) })) {
                Text("Fixed Time").tag(false)
                Text("Time in Zone").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            if runner.zoneGoal != nil {
                let range = ZoneGoal.minutesRange
                Stepper(value: Binding(get: { g.seconds / 60 }, set: { runner.setZoneGoal(true, seconds: $0 * 60) }), in: range, step: 5) {
                    Text("\(g.seconds / 60) min in zone \(g.zone)").font(.headline).monospacedDigit()
                }
            }
            Text(lengthText(g, on: runner.zoneGoal != nil, matching: runner.zoneMatching))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
        .padding(.top, 4)
    }

    private func lengthText(_ g: ZoneGoal, on: Bool, matching: Bool) -> String {
        guard on else { return "The main part is \(g.plannedSeconds / 60) minutes, whatever your heart rate." }
        var text = "The main part ends once you've had \(g.seconds / 60) minutes at \(g.low)–\(g.high) bpm, or after \(g.maxSeconds / 60) minutes at most."
        if !matching { text += " Turn on Zone Matcher to have the belt help you stay there." }
        if model.hr.current == nil { text += " Needs your strap or Watch: without a heart rate, the time just counts down." }
        return text
    }

    private func matcherText(_ m: WorkoutRunner.ZoneMatcher, on: Bool) -> String {
        guard on else { return "Off: the belt keeps to the planned speeds." }
        return (m.easeOffOnly ? "Slows the belt if your heart rate goes over zone \(m.zone) (\(m.low)–\(m.high) bpm)."
                : "Adjusts the speed to keep your heart rate in zone \(m.zone) (\(m.low)–\(m.high) bpm).")
            + (model.hr.current == nil ? " Needs your strap or Watch. Without it, the speeds are as planned." : "")
    }

    private var stateSymbol: String? {
        state == .paused ? "pause.circle.fill" : state == .error ? "exclamationmark.triangle.fill" : nil
    }

    private var stateText: String {
        if state == .ready, let runner, !runner.pad.connected {
            return runner.pad.status == .released ? "The pad is in use on another device."
                : model.peerHas.pad ? "Asking \(model.peerName ?? "the other device") to let go of the \(model.pad.noun)…"
                : (model.pad.kind == .r3 ? "Looking for the pad. If it doesn't show up, wake it with its remote" : "Looking for the treadmill. If it doesn't show up, turn it on and close its own app") + (model.link.pairedName == nil ? ", and check that Walking Pad isn't open on your \(compactLayout ? "Mac" : "iPhone")." : ".")
        }
        if !status.message.isEmpty { return status.message }
        switch state {
        case .ready: return "The belt counts down 3-2-1 when you press Start."
        case .paused: return "Paused"
        case .error: return "Problem"
        default: return ""
        }
    }

    // MARK: Tiles

    private var mainTile: some View {
        Tile(title: mainTitle, value: mainValue, size: landscape ? 40 : 68, accent: bandColour,
             valueColour: state == .paused ? .orange : status.waitingForZone ? .secondary : MetricColour.time) {
            VStack(alignment: .leading, spacing: 3) {
                if workout.free != nil {
                    if let goal { ProgressView(value: goal).tint(bandColour).accessibilityLabel("Goal") }
                } else if let step {
                    HStack(spacing: 8) {
                        Text(step.label.isEmpty ? step.speedText : "\(step.label) · \(step.speedText)").font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                        BandLabel(text: workout.zoneName(at: status.clock, kmh: status.target), colour: bandColour)
                    }
                    if let g = status.goalNow, state != .ready {
                        ProgressView(value: min(1, g.inZone / Double(max(g.seconds, 1)))).tint(Zones.heart(g.zone - 1))
                            .accessibilityLabel("Time in zone \(g.zone)")
                        Text(goalText(g))
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    } else {
                        Text(next.map { "Next: \($0.summary)" } ?? "Last step").font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
        }
    }

    private func goalText(_ g: ZoneGoal) -> String {
        let done = "\(formatDuration(g.inZone)) of \(formatDuration(Double(g.seconds))) in zone \(g.zone)"
        return status.waitingForZone ? done + " · waiting until you're in it" : done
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
        case nil: (status.goalNow.map { "Zone \($0.zone) time left" } ?? "Time left") + " · step \(located.index + 1) of \(workout.steps.count)"
        }
    }

    private var mainValue: String {
        if let free = workout.free {
            if case let .seconds(s) = free { return formatDuration(Double(s) - status.clock) }
            return formatDuration(status.clock)
        }
        return formatDuration(status.stepLeft)
    }

    private var heartRate: Int? { runner != nil ? model.hr.current : status.heartRate }

    /// Landscape on an iPhone has little height: everything has to fit above the buttons.
    private var tileSize: CGFloat { landscape ? 28 : 44 }

    private var speedRow: some View {
        HStack(spacing: compactLayout ? 10 : 14) {
            Tile(title: "Belt km/h", value: String(format: "%.1f", status.speedKmh), size: tileSize,
                 valueColour: onTarget || state != .running ? .primary : .orange)
            Tile(title: scaleTitle, value: status.target.map { String(format: "%.1f", $0) } ?? "–", size: tileSize,
                 valueColour: state == .paused ? .secondary : bandColour)
            let zone = heartRate.flatMap { bpm in model.hrZones?.lastIndex { bpm >= $0.low } }
            Tile(title: zone.map { "Heart · Z\($0 + 1)" } ?? "Heart", value: heartRate.map(String.init) ?? "–", size: tileSize,
                 valueColour: zone.map { Zones.heart($0) } ?? Zones.heartRed)
        }
    }

    private var showIncline: Bool { status.canIncline == true || status.inclinePct != nil }

    /// How steep the belt is, with its own + and − if apps can set it. Not there on a treadmill without an incline.
    @ViewBuilder private var inclineRow: some View {
        if showIncline {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Incline").font(.caption).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(status.inclinePct.map(formatIncline) ?? "–").font(.title2.weight(.semibold)).monospacedDigit()
                        if let to = status.targetInclinePct, abs(to - (status.inclinePct ?? to)) >= 0.1 {
                            Text("→ \(formatIncline(to))").font(.headline).foregroundStyle(.secondary).monospacedDigit()
                                .accessibilityLabel("going to \(formatIncline(to))")
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if status.canIncline == true, canAdjust {
                    inclineButton(.flatter, "arrow.down.right", "Less incline")
                    inclineButton(.steeper, "arrow.up.right", "More incline")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, landscape ? 4 : 8)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
        }
    }

    private func inclineButton(_ c: LiveCommand, _ symbol: String, _ label: String) -> some View {
        Button { send(c) } label: { Image(systemName: symbol).font(.headline).frame(width: 32) }
            .buttonStyle(WorkoutButtonStyle(.white))
            .accessibilityLabel(label)
            .help(label)
    }

    private var onTarget: Bool { status.target.map { abs(status.speedKmh - $0) < 0.15 } ?? false }
    private var scaleTitle: String { status.speedScale.map { String(format: "Target %+.0f%%", ($0 - 1) * 100) } ?? "Target" }

    private var chart: some View {
        ProfileChart(workout: workout.free == nil ? workout : freeShape, clock: status.clock, trace: trace, showAxes: true)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
    }

    /// A free walk has no shape of its own: room for the speed line to grow into.
    private var freeShape: Workout {
        Workout(name: workout.name, steps: [Step(max(600, Int(status.clock * 1.15)), 0)])
    }

    /// With the workout's length, where there's room for it and it's settled: a time-in-zone goal moves the end.
    private var elapsed: String {
        let done = formatDuration(status.clock)
        guard workout.free == nil, status.zoneGoal == nil, landscape || textSize < .xLarge else { return done }
        return done + " / " + formatDuration(Double(workout.duration))
    }

    private var totals: some View {
        HStack(alignment: .top, spacing: compactLayout ? 10 : 14) {
            SmallStat(title: "Elapsed", value: elapsed)
            SmallStat(title: "Distance", value: km(status.distanceM))
            SmallStat(title: "Steps", value: status.countsSteps == false ? "–" : "\(status.steps)" + (compactLayout ? "" : " · \(status.cadence)/min"))
            SmallStat(title: "kcal", value: "\(status.kcal)")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }

    // MARK: Controls

    private var canAdjust: Bool { !status.isTest && [.running, .paused, .starting].contains(state) }
    private var going: Bool { state == .running || state == .starting }

    private var controls: some View {
        let stack = landscape || !compactLayout ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
        return stack {
            HStack(spacing: 10) {
                if canAdjust {
                    adjust(.slower, "minus", workout.free != nil ? "Half a km/h slower" : "5% slower", .downArrow)
                }
                primary
                if canAdjust {
                    adjust(.faster, "plus", workout.free != nil ? "Half a km/h faster" : "5% faster", .upArrow)
                }
            }
            if state == .ready, let runner, runner.test == nil, runner.heartRateMode == nil, model.canRunOutside {
                Button { model.startOutside(model.chosen ?? workout) } label: { wide("Run Outside Instead", "figure.run") }
                    .buttonStyle(WorkoutButtonStyle(.white))
            }
            if state != .ready {
                HStack(spacing: 10) {
                    Button { confirmEnd = true } label: { wide("End", "xmark") }
                        .buttonStyle(WorkoutButtonStyle(.red))
                        .accessibilityLabel("End and save")
                    if status.isTest {
                        Button { send(.stopTest) } label: { wide("Stop Test", "flag.checkered") }
                            .buttonStyle(WorkoutButtonStyle(.green))
                    } else if workout.free == nil {
                        Button { send(.skip) } label: { wide("Skip Step", "forward.end.fill") }
                            .buttonStyle(WorkoutButtonStyle(.green))
                        Menu {
                            Button { send(.repeatStep) } label: { Label("Start This Step Again", systemImage: "arrow.counterclockwise") }
                            Button { send(.coolDown) } label: { Label("Cool Down Now", systemImage: "wind") }
                                .disabled(!workout.canCoolDown(at: status.clock))
                            if let runner, runner.zoneMatcher != nil {
                                Toggle(isOn: Binding(get: { runner.zoneMatching }, set: { runner.setZoneMatching($0) })) {
                                    Label("Zone Matcher", systemImage: "heart.fill")
                                }
                            }
                        } label: { wide("More", "ellipsis") }
                            .menuIndicator(.hidden)
                            .menuStyle(.button)
                            .buttonStyle(WorkoutButtonStyle(.white))
                            #if os(macOS)
                            .fixedSize()
                            #endif
                    }
                }
                .disabled(state == .finishing)
            }
        }
        // The buttons are big already: past this size their words would wrap or be cut off.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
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

    private var primary: some View {
        Button { send(going ? .pause : .resume) } label: {
            wide(going ? "Pause" : state == .ready ? "Start" : "Resume",
                 going ? "pause.fill" : state == .ready ? "play.fill" : "arrow.clockwise").font(.title3.bold())
        }
        .buttonStyle(WorkoutButtonStyle(state == .ready ? .green : .yellow, filled: true))
        .keyboardShortcut(.space, modifiers: [])
        .disabled(state == .finishing || state == .error || (runner.map { !$0.pad.connected } ?? false))
    }
}

/// A workout's buttons, in the Watch's colours: its symbol and words on a dark tint of the same colour.
/// The main one is filled.
struct WorkoutButtonStyle: ButtonStyle {
    let colour: Color
    let filled: Bool
    @Environment(\.isEnabled) private var enabled

    init(_ colour: Color, filled: Bool = false) {
        self.colour = colour
        self.filled = filled
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(filled ? Color.black : colour)
            .padding(.horizontal, compactLayout ? 10 : 16)
            .frame(height: compactLayout ? 50 : 36)
            .background(Capsule().fill(colour.opacity(filled ? 1 : colour == .white ? 0.14 : 0.24)))
            .contentShape(Capsule())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

/// After the workout: what you did.
struct FinishedView: View {
    @ObservedObject var model: AppModel
    let status: LiveStatus
    let trace: [(t: Double, speed: Double, hr: Int?)]
    let runner: WorkoutRunner?

    var body: some View {
        let hrs = trace.compactMap(\.hr)
        let moving = trace.map(\.speed).filter { $0 > 0 }
        VStack(alignment: .leading, spacing: 14) {
            Label(runner == nil ? "Finished on \(status.device)" : "Workout done", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.green)
            Text(status.workout.name).font(.title.bold())
            if !status.message.isEmpty { WarningLine(text: status.message) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compactLayout ? 150 : 200), spacing: 12)], spacing: 12) {
                Tile(title: "Total Time", value: formatDuration(movingSeconds), size: 34, valueColour: MetricColour.time)
                if let g = status.zoneGoal {
                    Tile(title: "In Zone \(g.zone)", value: "\(formatDuration(g.inZone)) of \(formatDuration(Double(g.seconds)))", size: 26,
                         valueColour: Zones.heart(g.zone - 1))
                }
                Tile(title: "Distance", value: km(status.distanceM), size: 34, valueColour: MetricColour.distance)
                Tile(title: "Active Energy", value: "\(status.kcal) kcal", size: 34, valueColour: MetricColour.energy)
                if let top = hrs.max() {
                    Tile(title: "Heart Rate", value: "\(hrs.reduce(0, +) / hrs.count) avg · \(top) max", size: 26, valueColour: Zones.heartRed)
                }
                Tile(title: "Steps", value: status.countsSteps == false ? "–" : "\(status.steps)", size: 34, valueColour: MetricColour.steps)
                if let up = status.ascentM, up >= 1 { Tile(title: "Climbed", value: "\(Int(up.rounded())) m", size: 34) }
                if !moving.isEmpty { Tile(title: "Avg. Speed", value: String(format: "%.1f km/h", moving.reduce(0, +) / Double(moving.count)), size: 34) }
            }
            if let zones = model.hrZones, !hrs.isEmpty {
                ZoneBars(zones: zones, seconds: zoneSeconds(zones, trace))
            }
            ProfileChart(workout: status.workout.free == nil ? status.workout : Workout(name: "", steps: [Step(max(1, Int(status.clock)), 0)]),
                         clock: status.clock, trace: trace, showAxes: true)
                .frame(height: compactLayout ? 150 : 220).padding(10)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
            if let note = runner?.healthNote { Label(note, systemImage: "heart.text.square").foregroundStyle(.secondary) }
            HStack(spacing: 10) {
                Button { if runner != nil { model.back() } else { model.dismissRemote() } } label: {
                    Text("Done").frame(maxWidth: compactLayout ? .infinity : nil)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                if let url = runner?.savedURL {
                    #if os(macOS)
                    Button("Show FIT File") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    #else
                    ShareLink(item: url) { Label("FIT File", systemImage: "square.and.arrow.up") }.buttonStyle(.bordered)
                    #endif
                }
            }
            .controlSize(.large)
        }
        .padding(compactLayout ? 16 : 24)
        .frame(maxWidth: 900)
    }

    /// Without skipped steps, which the workout's clock counts.
    private var movingSeconds: Double {
        if let runner { return runner.movingSeconds }
        return model.remoteTally.flatMap { $0.sessionID == status.sessionID ? $0.movingSeconds : nil } ?? status.clock
    }
}

/// How long the heart rate was in each zone.
func zoneSeconds(_ zones: [FitnessTest.Zone], _ trace: [(t: Double, speed: Double, hr: Int?)]) -> [Double] {
    var out = [Double](repeating: 0, count: zones.count)
    for (a, b) in zip(trace, trace.dropFirst()) {
        if let bpm = a.hr, let z = zones.lastIndex(where: { bpm >= $0.low }) { out[z] += min(max(b.t - a.t, 0), 5) }
    }
    return out
}

// MARK: - Pieces

func km(_ m: Int) -> String { String(format: "%.2f km", Double(m) / 1000) }

extension Step {
    var speedText: String {
        (isRamp ? String(format: "%.1f–%.1f km/h", speedFrom, speedEnd) : String(format: "%.1f km/h", speedFrom))
            + (incline.map { ", " + formatIncline($0) } ?? "")
    }
}

/// The name of a speed band or heart-rate zone on its colour.
struct BandLabel: View {
    let text: String
    let colour: Color
    var body: some View {
        Text(text).font(.caption.bold()).lineLimit(1).padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill(colour)).foregroundStyle(.black).fixedSize()
            .dynamicTypeSize(...DynamicTypeSize.xLarge)  // room for the step beside it
    }
}

/// Something to act on before or during a workout, e.g. the pad's handle is down.
struct WarningLine: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout.weight(.semibold)).foregroundStyle(.yellow)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SmallStat: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
            Text(value).font(.callout.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Time in each heart-rate zone, one bar per zone.
struct ZoneBars: View {
    let zones: [FitnessTest.Zone]
    let seconds: [Double]

    var body: some View {
        let top = max(seconds.max() ?? 0, 1)
        VStack(alignment: .leading, spacing: 8) {
            Text("Time in heart-rate zones").font(.headline)
            ForEach(Array(zip(zones, seconds).enumerated()), id: \.offset) { i, z in
                HStack(spacing: 10) {
                    Text(z.0.name).font(.callout).frame(width: 110, alignment: .leading)
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 4).fill(Zones.heart(i))
                            .frame(width: z.1 > 0 ? max(3, g.size.width * z.1 / top) : 0)
                    }
                    .frame(height: 12)
                    Text(formatDuration(z.1)).font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }
}

struct ResultBox: Identifiable {
    let result: FitnessTest.Result
    var id: Date { result.date }
}

struct Tile<Extra: View>: View {
    let title: String
    let value: String
    var size: CGFloat = 26
    var accent: Color? = nil
    var valueColour: Color = .primary
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            Text(value).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(valueColour)
                .lineLimit(1).minimumScaleFactor(0.4)
                .frame(height: size * 1.2)  // the same for text that had to shrink
            extra()
        }
        .padding(12)
        .padding(.leading, accent == nil ? 0 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The accent bar is a background so it never makes the tile taller than its content.
        .background(alignment: .leading) {
            if let accent { Rectangle().fill(accent).frame(width: 8) }
        }
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

extension Tile where Extra == EmptyView {
    init(title: String, value: String, size: CGFloat = 26, accent: Color? = nil, valueColour: Color = .primary) {
        self.init(title: title, value: value, size: size, accent: accent, valueColour: valueColour) { EmptyView() }
    }
}
