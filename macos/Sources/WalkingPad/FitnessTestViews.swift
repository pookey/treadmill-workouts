import PadKit
import SwiftUI

/// Set-up sheet for the fitness test.
struct FitnessTestSetup: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var mode: FitnessTest.Mode = .submaximal

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fitness test").font(.title.bold())
            Text("About 20 minutes: 3 minutes' easy walking, then the speed rises 0.5 km/h every minute from 5 km/h to 12 km/h, then a 2-minute cool-down. Wear your heart-rate strap. Lift the handle so the pad can go above 6 km/h.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Mode", selection: $mode) {
                ForEach(FitnessTest.Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            Text(mode == .submaximal
                 ? "Stops the ramp automatically once your heart rate reaches 85% of your predicted maximum. Max heart rate comes from your age."
                 : "Keep going until you can't comfortably hold the pace, then press Stop Test. Also measures your real max heart rate. Only do this if you're used to hard exercise.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Age", value: $model.age, format: .number)
                TextField("Resting heart rate (optional)", value: $model.restingHR, format: .number)
            }
            HStack {
                if !model.hr.connected { Label("No heart-rate strap connected", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if model.pad.maxSpeedKmh < 7 { Label("Handle is down (max 6 km/h)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Begin") {
                    isPresented = false
                    model.startFitnessTest(mode: mode)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.age < 10 || model.age > 100)
            }
            Text("Stop at once if you feel dizzy, faint, have chest pain or unusual shortness of breath. The remote's pause always works. This is an estimate, not a medical test.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 520)
    }
}

/// Results of a fitness test.
struct FitnessTestResultView: View {
    @ObservedObject var model: AppModel
    let result: FitnessTest.Result
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fitness test results").font(.title.bold())
            HStack(spacing: 14) {
                Tile(title: "VO2max estimate", value: result.vo2max.map { String(format: "%.0f", $0) } ?? "–", big: true)
                Tile(title: result.maxHRMeasured ? "Max HR (measured)" : "Max HR (age-predicted)", value: "\(result.maxHR)", big: true,
                     valueColour: Color(red: 1, green: 0.22, blue: 0.37))
                Tile(title: "Threshold speed", value: result.thresholdKmh.map { String(format: "%.1f", $0) } ?? "–", big: true)
            }
            Text("VO2max in ml/kg/min, from your heart rate across \(result.stages.count) stages (ACSM equations, extrapolated to max HR). Expect ±10–15%. Threshold speed is where your heart rate reaches about 88% of max.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Heart-rate zones" + (result.restingHR != nil ? " (heart-rate reserve)" : " (% of max)")).font(.headline)
            HStack(spacing: 8) {
                ForEach(Array(result.hrZones.enumerated()), id: \.offset) { i, z in
                    VStack(alignment: .leading) {
                        Text(z.name).font(.caption.bold())
                        Text("\(z.low)–\(z.high)").font(.title3.monospacedDigit())
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Zones.colour([1, 2, 3, 5, 6][i]).opacity(0.35)))
                }
            }
            ForEach(result.notes, id: \.self) { Label($0, systemImage: "info.circle").font(.callout) }
            HStack {
                Spacer()
                Button("Close") { onClose() }
                if result.thresholdKmh != nil {
                    Button("Use These Zones") { model.applyZones(from: result); onClose() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 640)
    }
}
