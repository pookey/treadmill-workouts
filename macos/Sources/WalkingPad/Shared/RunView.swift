import PadKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct RunView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var runner: WorkoutRunner
    @ObservedObject var pad: PadClient
    @ObservedObject var hr: HeartRateMonitor
    @State private var confirmEnd = false

    private var zoneColour: Color {
        guard let t = runner.target else { return Zones.colour(1) }
        return Zones.colour(runner.workout.zone(at: runner.clock, kmh: t))
    }

    private var hrZoneIndex: Int? {
        guard let bpm = hr.current, let zones = model.latestTest?.hrZones else { return nil }
        if bpm < zones[0].low { return nil }
        return zones.lastIndex { bpm >= $0.low }
    }
    private var hrZoneTitle: String { hrZoneIndex.map { "Heart rate · Z\($0 + 1)" } ?? "Heart rate" }
    private var hrColour: Color { hrZoneIndex.map { Zones.colour([1, 2, 3, 5, 6][$0]) } ?? Color(red: 1, green: 0.22, blue: 0.37) }

    private var stateText: String {
        switch runner.state {
        case .ready: "Ready. Press Start; the belt counts down 3-2-1."
        case .starting: "Starting…"
        case .running: "Running"
        case .paused: "Paused"
        case .finishing: "Finishing…"
        case .done: "Done"
        case .error: "Problem"
        }
    }

    var body: some View {
        #if os(iOS)
        ScrollView { content }
            // Keep Start/Pause/End above the tab bar instead of below the fold.
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) { buttons }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #else
        content
        #endif
    }

    private var header: some View {
        Group {
            Text(runner.workout.name).font(.title.bold()).lineLimit(1).layoutPriority(1)
            HStack(spacing: 6) {
                if runner.state == .finishing || runner.state == .starting { ProgressView().controlSize(.small) }
                Text(stateText + (runner.message.isEmpty ? "" : " · \(runner.message)")).foregroundStyle(.secondary)
                    .lineLimit(compactLayout ? 3 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            if compactLayout {
                header
                DeviceStatus(pad: pad, hr: hr, peer: model.peerName)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    header
                    Spacer()
                    DeviceStatus(pad: pad, hr: hr, peer: model.peerName)
                }
            }
            if !pad.connected, model.peerName != nil, !runner.active {
                Button { model.takePad() } label: { Label("Use the pad on this \(compactLayout ? "iPhone" : "Mac")", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.bordered)
            }
            if runner.state == .paused || runner.state == .error {
                Label(runner.state == .paused ? "Paused" : "Problem", systemImage: runner.state == .paused ? "pause.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title2.bold())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.25)))
            }
            if !pad.connected, !runner.active {
                Label(pad.status == .released ? "The pad is in use on another device."
                      : "Looking for the pad. If it has gone to sleep, switch it on or press a button on its remote.",
                      systemImage: "antenna.radiowaves.left.and.right")
                    .font(.callout).foregroundStyle(.orange)
            }
            ProfileChart(workout: runner.workout, clock: runner.clock, trace: runner.trace, showAxes: true)
                .frame(minHeight: compactLayout ? 170 : 230, maxHeight: compactLayout ? 170 : .infinity)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))

            tiles
            #if !os(iOS)
            buttons
            #endif
        }
        .padding(compactLayout ? 16 : 24)
        .sheet(item: Binding(get: { runner.testResult.map(ResultBox.init) }, set: { _ in })) { box in
            FitnessTestResultView(model: model, result: box.result) { model.back() }
        }
        .confirmationDialog("End the workout and save it?", isPresented: $confirmEnd) {
            Button("End & Save", role: .destructive) { Task { await runner.end() } }
        }
        // The workout clock waits while you decide (the belt keeps its speed).
        .onChange(of: confirmEnd) { _, open in runner.holdClock = open }
    }

    @ViewBuilder private var stepTile: some View {
        if runner.state == .done || runner.currentStep == nil {
            summaryTile
        } else {
            currentStepTile
        }
    }

    /// After the workout: the totals instead of an empty step.
    private var summaryTile: some View {
        let hrs = runner.trace.compactMap(\.hr)
        let avgHR = hrs.isEmpty ? nil : hrs.reduce(0, +) / hrs.count
        let km = Double(runner.distanceM) / 1000
        // Mean belt speed while moving (distance / clock overstates it if the clock was held).
        let moving = runner.trace.map(\.speed).filter { $0 > 0 }
        let pace = moving.isEmpty ? nil : moving.reduce(0, +) / Double(moving.count)
        return Tile(title: "Finished · moving time", value: formatDuration(runner.clock), big: true, accent: .green) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: "%.2f km", km) + (pace.map { String(format: " · avg %.1f km/h", $0) } ?? ""))
                    .font(.title3.bold())
                Text("\(runner.steps) steps · \(runner.kcal) kcal" + (avgHR.map { " · avg \($0) bpm" } ?? "") + (hrs.max().map { " · max \($0)" } ?? ""))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var currentStepTile: some View {
                Tile(title: runner.currentStep.map { _ in "Step \(runner.stepIndex + 1)/\(runner.workout.steps.count) · time left" } ?? "Finished",
                     value: formatDuration(runner.stepRemaining), big: true, accent: zoneColour) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(runner.currentStep?.summary ?? "").font(.title3.bold())
                            if let t = runner.target {
                                Text("Z\(runner.workout.zone(at: runner.clock, kmh: t))").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(zoneColour)).foregroundStyle(.black)
                            }
                        }
                        Text(runner.nextStep.map { "Next: \($0.summary)" } ?? "").font(.callout).foregroundStyle(.secondary)
                    }
                }
    }

    private var targetTile: some View {
                Tile(title: runner.state == .paused ? "Target km/h · paused" : "Target km/h",
                     value: runner.state == .done || runner.state == .finishing ? "–" : (runner.target.map { String(format: "%.1f", $0) } ?? "–"),
                     big: true,
                     valueColour: [.paused, .done, .finishing].contains(runner.state) ? .secondary : zoneColour)
    }

    private var beltTile: some View {
                Tile(title: "Belt km/h", value: String(format: "%.1f", pad.data.speedKmh), big: true,
                     valueColour: runner.target.map { abs(pad.data.speedKmh - $0) < 0.15 ? .green : (runner.state == .running ? .orange : .primary) } ?? .primary)
    }

    @ViewBuilder private var smallTiles: some View {
                Tile(title: "Elapsed / total", value: "\(formatDuration(runner.clock)) / \(formatDuration(Double(runner.workout.duration)))")
                Tile(title: "Distance", value: String(format: "%.2f km", Double(runner.distanceM) / 1000))
                Tile(title: "Steps · cadence", value: "\(runner.steps) · \(runner.cadence)")
                Tile(title: "kcal", value: "\(runner.kcal)")
                Tile(title: hrZoneTitle, value: hr.current.map(String.init) ?? "–", valueColour: hrColour)
    }

    @ViewBuilder private var tiles: some View {
        if compactLayout {
            stepTile
            HStack(spacing: 12) { targetTile; beltTile }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) { smallTiles }
        } else {
            HStack(alignment: .top, spacing: 14) { stepTile; targetTile; beltTile }.fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) { smallTiles }.fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var buttonItems: some View {
                Button(runner.state == .paused ? "Resume" : "Start") { Task { await runner.start() } }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(!(runner.state == .ready || runner.state == .paused) || !pad.connected)
                    .tint(.green)
                Button("Pause") { Task { await runner.pause() } }
                    .disabled(runner.state != .running)
                if runner.test != nil {
                    Button("Stop Test") { runner.stopTest() }
                        .disabled(!(runner.state == .running && runner.inRamp))
                        .tint(.pink)
                } else {
                    Button("Skip Step") { runner.skip() }
                        .disabled(!(runner.state == .running || runner.state == .paused))
                }
                Button("End & Save") { confirmEnd = true }
                    .disabled([.done, .finishing, .ready].contains(runner.state))
                    .tint(.red)
                if [.ready, .done, .error].contains(runner.state) {
                    Button("Choose Another Workout") { model.back() }
                }
                if let url = runner.savedURL {
                    #if os(macOS)
                    Button("Show FIT File") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    #else
                    ShareLink("Share FIT File", item: url)
                    #endif
                }
    }

    @ViewBuilder private var buttons: some View {
        Group {
            if compactLayout {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) { buttonItems }
            } else {
                HStack(spacing: 10) { buttonItems }
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        if let note = runner.healthNote {
            Label(note, systemImage: "heart.text.square").foregroundStyle(.secondary)
        }
    }
}

struct ResultBox: Identifiable {
    let result: FitnessTest.Result
    var id: Date { result.date }
}

struct Tile<Extra: View>: View {
    let title: String
    let value: String
    var big = false
    var accent: Color? = nil
    var valueColour: Color = .primary
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.system(size: big ? 56 : 26, weight: .heavy)).monospacedDigit().foregroundStyle(valueColour)
                .lineLimit(1).minimumScaleFactor(0.5)
            extra()
        }
        .padding(14)
        .padding(.leading, accent == nil ? 0 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The accent bar is a background so it never makes the tile taller than its content.
        .background(alignment: .leading) {
            if let accent { Rectangle().fill(accent).frame(width: 8) }
        }
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

extension Tile where Extra == EmptyView {
    init(title: String, value: String, big: Bool = false, accent: Color? = nil, valueColour: Color = .primary) {
        self.init(title: title, value: value, big: big, accent: accent, valueColour: valueColour) { EmptyView() }
    }
}
