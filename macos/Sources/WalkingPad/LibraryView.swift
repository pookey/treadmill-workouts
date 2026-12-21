import PadKit
import SwiftUI

struct DeviceStatus: View {
    @ObservedObject var pad: PadClient
    @ObservedObject var hr: HeartRateMonitor

    var body: some View {
        HStack(spacing: 14) {
            Label {
                Text("Pad: \(pad.status.rawValue)" + (pad.connected ? String(format: " · max %.0f km/h", pad.maxSpeedKmh) : ""))
            } icon: { Circle().fill(pad.connected ? .green : .orange).frame(width: 8, height: 8) }
            Label {
                Text(hr.bpm.map { "HR: \($0) bpm" + (hr.source == .watch ? " (Watch)" : "") } ?? "HR: \(hr.status)")
            } icon: { Image(systemName: "heart.fill").foregroundStyle(hr.bpm != nil ? .red : .secondary) }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

struct LibraryView: View {
    @ObservedObject var model: AppModel
    @State private var showTest = false
    @State private var showResult = false
    private let columns = [GridItem(.adaptive(minimum: 260), spacing: 14)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Workouts").font(.largeTitle.bold())
                Spacer()
                DeviceStatus(pad: model.pad, hr: model.hr)
            }
            HStack(spacing: 12) {
                Button { showTest = true } label: { Label("Fitness Test", systemImage: "heart.text.square") }
                    .buttonStyle(.borderedProminent).tint(.pink)
                if let t = model.latestTest {
                    Button("Last test: VO2max \(t.vo2max.map { String(format: "%.0f", $0) } ?? "–") · \(t.date.formatted(date: .abbreviated, time: .omitted))") { showResult = true }
                        .buttonStyle(.link)
                }
                Spacer()
                if let p = model.personalThresholdKmh {
                    Text(String(format: "Zones use your threshold speed: %.1f km/h", p)).font(.callout).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(model.library) { item in
                        WorkoutCard(item: item) { if let w = item.workout { model.choose(w) } }
                    }
                }
            }
            HStack(spacing: 16) {
                Button("Open Workouts Folder") { model.openWorkoutsFolder() }
                Button("Reload") { model.reload() }
                Button("Show FIT Files") { model.openFitFolder() }
                Spacer()
                Text("Threshold (.zwo 100%) =")
                TextField("", value: $model.thresholdKmh, format: .number.precision(.fractionLength(1)))
                    .frame(width: 50)
                Text("km/h")
                Text("· HR strap name").padding(.leading, 8)
                TextField("any", text: $model.hrName).frame(width: 110)
            }
            .font(.callout)
            Text("Add workouts as .txt (one step per line, e.g. \"5m 3.0-5.0 Warm up\", \"10x\" then indented \"30s 6.0\" and \"15s 3.5\") or Zwift .zwo files.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(24)
        .sheet(isPresented: $showTest) { FitnessTestSetup(model: model, isPresented: $showTest) }
        .sheet(isPresented: $showResult) {
            if let t = model.latestTest { FitnessTestResultView(model: model, result: t) { showResult = false } }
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
