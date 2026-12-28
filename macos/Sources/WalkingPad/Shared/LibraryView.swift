import PadKit
import SwiftUI

struct DeviceStatus: View {
    @ObservedObject var pad: PadClient
    @ObservedObject var hr: HeartRateMonitor
    var peer: String? = nil
    /// What the linked device has connected.
    var peerHas = AppModel.Holding()
    /// The device this one is paired with, for when it isn't connected.
    var paired: String? = nil
    /// Offered when this device isn't paired yet.
    var pair: (() -> Void)? = nil
    private var other: String { compactLayout ? "Mac" : "iPhone" }

    var body: some View {
        let stack = compactLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 14))
        stack {
            Label {
                if !pad.connected, peerHas.pad, let peer {
                    Text("Pad: connected to \(peer)").fixedSize()
                } else {
                    Text((pad.kind == .r3 ? "Pad" : "Treadmill") + (pad.simulated ? " (simulated)" : "") + ": \(pad.status.rawValue)" + (pad.connected ? String(format: " · %.0f km/h max", pad.maxSpeedKmh) : ""))
                        .fixedSize()
                }
            } icon: { Circle().fill(pad.connected ? .green : peerHas.pad ? .blue : .orange).frame(width: 8, height: 8) }
            Label {
                Text(hr.bpm.map { "HR: \($0) bpm" + (hr.source == .watch ? " (Watch)" : hr.source == .peerStrap ? " (from \(peer ?? other))" : "") }
                     ?? (!hr.connected && peerHas.strap ? "HR: connected to \(peer ?? other)" : "HR: \(hr.status)"))
                    .fixedSize()
            } icon: { Image(systemName: "heart.fill").foregroundStyle(hr.bpm != nil ? .red : .secondary) }
            if let peer {
                Label("Linked to \(peer)", systemImage: "link").fixedSize()
            } else if let paired {
                Label("\(paired): not connected", systemImage: "link").fixedSize()
                    .help("Open Walking Pad on it, on the same network.")
            } else if let pair {
                Button(action: pair) { Label("Not linked to your \(other). Pair…", systemImage: "link.badge.plus").fixedSize() }
                    .buttonStyle(.borderless)
            }
        }
        .lineLimit(1)
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// Above the workout list: the belt running with no workout open, a pad problem, or a recovered recording.
struct NoticeBanner: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pad: PadClient

    var body: some View {
        if pad.connected, pad.data.moving {
            HStack {
                Label(String(format: "The belt is running at %.1f km/h", pad.data.speedKmh), systemImage: "figure.walk.motion")
                Spacer()
                Button("Stop Belt") { Task { await model.stopBelt() } }.buttonStyle(.borderedProminent).tint(.red)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.25)))
        }
        if let e = pad.lastError { WarningLine(text: e) }
        if let n = model.notice {
            HStack(alignment: .firstTextBaseline) {
                Label(n, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("OK") { model.notice = nil }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
        }
    }
}

struct LibraryView: View {
    @ObservedObject var model: AppModel
    @State private var sheet: Sheet?
    enum Sheet: String, Identifiable { case test, result, heartRate, freeWalk, plan, planSetup, planMove, settings, history, pairing; var id: String { rawValue } }
    private let columns = [GridItem(.adaptive(minimum: compactLayout ? 300 : 260), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if compactLayout {
                    DeviceStatus(pad: model.pad, hr: model.hr, peer: model.peerName, peerHas: model.peerHas, paired: model.link.pairedName) { sheet = .pairing }
                } else {
                    HStack(spacing: 14) {
                        Text("Workouts").font(.largeTitle.bold()).lineLimit(1).fixedSize()
                        Spacer()
                        Button { sheet = .history } label: { Label("History", systemImage: "chart.bar.fill") }
                        Button { sheet = .settings } label: { Label("Settings", systemImage: "gearshape") }
                            .keyboardShortcut(",", modifiers: .command)
                    }
                    DeviceStatus(pad: model.pad, hr: model.hr, peer: model.peerName, peerHas: model.peerHas, paired: model.link.pairedName) { sheet = .pairing }
                }
                NoticeBanner(model: model, pad: model.pad)
                if model.pad.status == .released || (model.peerHas.pad && !model.pad.connected) {
                    Button { model.takePad() } label: { Label("Use the \(model.pad.noun) on this \(compactLayout ? "iPhone" : "Mac")", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(.bordered)
                }
                TodayCard(model: model, showPlan: showing(.plan), showSetup: showing(.planSetup), showMove: showing(.planMove), showTest: showing(.test))
                quickStarts
                Text("Workouts").font(.title2.bold()).padding(.top, 4)
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(model.library) { item in
                        WorkoutCard(item: item) { if let w = item.workout { model.choose(w) } }
                    }
                }
            }
            .padding(compactLayout ? 16 : 24)
        }
        .sheet(item: $sheet) { which in content(which).keyboardDone() }
    }

    private func showing(_ s: Sheet) -> Binding<Bool> {
        Binding(get: { sheet == s }, set: { sheet = $0 ? s : (sheet == s ? nil : sheet) })
    }

    /// Workouts that aren't in the list because they're made for you as you start them.
    private var quickStarts: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: compactLayout ? 150 : 220), spacing: 12)], spacing: 12) {
            quick("Free Walk", "Set the speed as you go", "figure.walk", .green) { sheet = .freeWalk }
            quick("Heart Rate", "The belt keeps you in a zone", "heart.circle", .red) { sheet = .heartRate }
            // Without a plan or a test, the card above already offers the test.
            if model.plan != nil || model.latestTest?.thresholdKmh != nil {
                quick("Fitness Test", "Zones and VO2max", "heart.text.square", .pink) { sheet = .test }
            }
            if let t = model.latestTest {
                quick(t.vo2max.map { String(format: "VO2max %.0f", $0) } ?? "Last test", t.date.formatted(date: .abbreviated, time: .omitted), "doc.text.magnifyingglass", .blue) { sheet = .result }
            }
        }
    }

    private func quick(_ title: String, _ detail: String, _ symbol: String, _ colour: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.title2).foregroundStyle(colour).frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(RoundedRectangle(cornerRadius: 14).fill(colour.opacity(0.16)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private func content(_ which: Sheet) -> some View {
        switch which {
        case .test: FitnessTestSetup(model: model, isPresented: showing(.test))
        case .heartRate: HeartRateModeSetup(model: model, isPresented: showing(.heartRate))
        case .freeWalk: FreeWalkSetup(model: model, isPresented: showing(.freeWalk))
        case .planSetup: PlanSetup(model: model, isPresented: showing(.planSetup))
        case .plan:
            PlanView(model: model, onClose: { sheet = nil }, onNewPlan: { sheet = .planSetup }, onMove: { sheet = .planMove })
        case .planMove: PlanReschedule(model: model, isPresented: showing(.planMove))
        case .result:
            if let t = model.latestTest { FitnessTestResultView(model: model, result: t) { sheet = nil } }
        case .pairing: PairingView(link: model.link) { model.link.pairingChanged(); model.objectWillChange.send() }
        case .settings: closable("Settings") { SettingsView(model: model) }.frame(width: 520, height: 640)
        case .history: closable("History") { HistoryView(model: model, history: model.history) }.frame(width: 860, height: 680)
        }
    }

    /// The Mac's sheets for what the iPhone has as tabs.
    private func closable<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 6)
            c()
            HStack { Spacer(); Button("Done") { sheet = nil }.keyboardShortcut(.defaultAction) }.padding(14)
        }
    }
}

struct WorkoutCard: View {
    let item: LibraryItem
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.headline)
                if let w = item.workout {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(formatDuration(Double(w.duration))).font(.system(.body, design: .rounded).monospacedDigit()).foregroundStyle(MetricColour.time)
                        Text("up to \(String(format: "%.1f", w.peakKmh)) km/h").font(.caption).foregroundStyle(.secondary)
                    }
                    ProfileChart(workout: w).frame(height: 64).clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Text(item.error ?? "Can't read this file").font(.caption).foregroundStyle(.red)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(hover ? 0.10 : 0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.workout == nil)
        .onHover { hover = $0 }
    }
}
