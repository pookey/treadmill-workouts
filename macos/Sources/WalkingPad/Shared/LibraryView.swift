import PadKit
import SwiftUI

struct DeviceStatus: View {
    @ObservedObject var pad: PadClient
    @ObservedObject var hr: HeartRateMonitor
    var peer: String? = nil

    var body: some View {
        let stack = compactLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 14))
        stack {
            Label {
                Text("Pad" + (pad.simulated ? " (simulated)" : "") + ": \(pad.status.rawValue)" + (pad.connected ? String(format: " · %.0f km/h max", pad.maxSpeedKmh) : ""))
                    .fixedSize()
            } icon: { Circle().fill(pad.connected ? .green : .orange).frame(width: 8, height: 8) }
            Label {
                Text(hr.bpm.map { "HR: \($0) bpm" + (hr.source == .watch ? " (Watch)" : "") } ?? "HR: \(hr.status)")
                    .fixedSize()
            } icon: { Image(systemName: "heart.fill").foregroundStyle(hr.bpm != nil ? .red : .secondary) }
            if let peer {
                Label("Linked to \(peer)", systemImage: "link").fixedSize()
            }
        }
        .lineLimit(1)
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

struct LibraryView: View {
    @ObservedObject var model: AppModel
    @State private var showTest = false
    @State private var showResult = false
    @State private var showHRMode = false
    @State private var showPlan = false
    @State private var showPlanSetup = false
    private let columns = [GridItem(.adaptive(minimum: compactLayout ? 160 : 260), spacing: 14)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if compactLayout {
                Text("Workouts").font(.largeTitle.bold())
                DeviceStatus(pad: model.pad, hr: model.hr, peer: model.peerName)
            } else {
                HStack {
                    Text("Workouts").font(.largeTitle.bold())
                    Spacer()
                    DeviceStatus(pad: model.pad, hr: model.hr, peer: model.peerName)
                }
            }
            if model.pad.status == .released {
                Button { model.takePad() } label: { Label("Pad in use on another device. Use it here", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.bordered)
            }
            let testRow = compactLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            testRow {
                Button { showTest = true } label: { Label("Fitness Test", systemImage: "heart.text.square") }
                    .buttonStyle(.borderedProminent).tint(.pink)
                Button { showHRMode = true } label: { Label("Heart-Rate Mode", systemImage: "heart.circle") }
                    .buttonStyle(.borderedProminent).tint(.red)
                if let t = model.latestTest {
                    Button("Last test: VO2max \(t.vo2max.map { String(format: "%.0f", $0) } ?? "–") · \(t.date.formatted(date: .abbreviated, time: .omitted))") { showResult = true }
                        #if os(macOS)
                        .buttonStyle(.link)
                        #endif
                }
                if model.plan == nil, model.latestTest?.thresholdKmh != nil {
                    Button { showPlanSetup = true } label: { Label("Create Training Plan", systemImage: "calendar.badge.plus") }
                        .buttonStyle(.bordered)
                }
                if !compactLayout { Spacer() }
                if let p = model.personalThresholdKmh {
                    Text(String(format: "Zones use your threshold speed: %.1f km/h", p)).font(.callout).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                TodayCard(model: model, showPlan: $showPlan, showSetup: $showPlanSetup).padding(.bottom, 4)
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(model.library) { item in
                        WorkoutCard(item: item) { if let w = item.workout { model.choose(w) } }
                    }
                }
            }
            #if os(macOS)
            HStack(spacing: 16) {
                Button("Workouts Folder") { model.openWorkoutsFolder() }.fixedSize()
                Button("Reload") { model.reload() }.fixedSize()
                Button("FIT Files") { model.openFitFolder() }.fixedSize()
                CueSettings()
                Spacer()
                settings
            }
            .font(.callout)
            #else
            VStack(alignment: .leading, spacing: 8) {
                HStack { settings }
                HStack(spacing: 16) {
                    Button("Reload Workouts") { model.reload() }
                    CueSettings()
                }
            }
            .font(.callout)
            #endif
            Text("Add workouts as .txt (one step per line, e.g. \"5m 3.0-5.0 Warm up\", \"10x\" then indented \"30s 6.0\" and \"15s 3.5\") or Zwift .zwo files" + (compactLayout ? ", in the Files app under On My iPhone › Walking Pad › Workouts." : "."))
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(compactLayout ? 16 : 24)
        .sheet(isPresented: $showTest) { FitnessTestSetup(model: model, isPresented: $showTest) }
        .sheet(isPresented: $showHRMode) { HeartRateModeSetup(model: model, isPresented: $showHRMode) }
        .sheet(isPresented: $showPlanSetup) { PlanSetup(model: model, isPresented: $showPlanSetup) }
        .sheet(isPresented: $showPlan) {
            PlanView(model: model, onClose: { showPlan = false }, onNewPlan: {
                showPlan = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showPlanSetup = true }
            })
        }
        .sheet(isPresented: $showResult) {
            if let t = model.latestTest { FitnessTestResultView(model: model, result: t) { showResult = false } }
        }
    }
}

extension LibraryView {
    @ViewBuilder var settings: some View {
        Text(".zwo threshold").fixedSize()
        TextField("", value: $model.thresholdKmh, format: .number.precision(.fractionLength(1)))
            .frame(width: 50)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
        Text("km/h").fixedSize()
        if !compactLayout { Text("· HR strap").fixedSize().padding(.leading, 8) }
        TextField("HR strap (any)", text: $model.hrName).frame(width: 110)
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
                    Text("\(formatDuration(Double(w.duration))) · \(w.steps.count) steps").font(.caption).foregroundStyle(.secondary)
                    ProfileChart(workout: w).frame(height: 64).clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Text(item.error ?? "Can't read this file").font(.caption).foregroundStyle(.red)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(hover ? 0.10 : 0.06)))
        }
        .buttonStyle(.plain)
        .disabled(item.workout == nil)
        .onHover { hover = $0 }
    }
}
