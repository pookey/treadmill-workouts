import PadKit
import SwiftUI

/// Set-up sheet for the fitness test.
struct FitnessTestSetup: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var mode: FitnessTest.Mode = .submaximal

    var body: some View {
        #if os(iOS)
        ScrollView { sheet }
        #else
        sheet
        #endif
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fitness test").font(.title.bold())
            Text("3 minutes' easy walking, then the speed rises 0.5 km/h a minute from 5 to 7 km/h, then 0.5 km/h every 2 minutes from 7.5 to 12 km/h (about 28 minutes in all). Then the belt stays at 12 km/h until you press Stop Test, so there's no time limit on reaching your max. A 2-minute cool-down follows. Wear your heart-rate strap. Lift the handle so the pad can go above 6 km/h.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Mode", selection: $mode) {
                ForEach(FitnessTest.Mode.allCases) { Text($0.title).tag($0) }
            }
            #if os(macOS)
            .pickerStyle(.radioGroup)
            #else
            .pickerStyle(.segmented)
            #endif
            Text(mode == .submaximal
                 ? (model.knownMax.map { "Stops the ramp automatically once your heart rate reaches 85% of the max heart rate you entered (\(Int((0.85 * Double($0)).rounded())) bpm)." }
                    ?? "Stops the ramp automatically once your heart rate reaches 85% of your predicted maximum. Max heart rate comes from your age, unless you enter it below.")
                 : "Keep going, through the ramp and at 12 km/h after it, until you can't hold the pace, then press Stop Test. Your peak counts as your max only if your heart rate had levelled off. Only do this if you're used to hard exercise.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Age") {
                    TextField("years", value: Binding(get: { model.age > 0 ? model.age : nil }, set: { model.age = $0 ?? 0 }),
                          format: .number).frame(width: 80)
                }
                LabeledContent("Resting heart rate (optional)") {
                    TextField("bpm", value: $model.restingHR, format: .number).frame(width: 80)
                }
                KnownMaxHRField(model: model)
            }
            .textFieldStyle(.roundedBorder)
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
            let buttonsRow = compactLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
            buttonsRow {
                if !model.hr.connected, model.hr.current == nil { Label("No heart-rate strap connected", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if model.pad.limited { Label("Handle is down (max 6 km/h)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if !compactLayout { Spacer() }
                Button("Cancel") { isPresented = false }
                Button("Begin") {
                    isPresented = false
                    model.startFitnessTest(mode: mode)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.age < 10 || model.age > 100)
            }
            if model.age < 10 || model.age > 100 {
                Text("Enter your age to begin: it sets your predicted maximum heart rate.")
                    .font(.callout).foregroundStyle(.orange)
            }
            Text("Stop at once if you feel dizzy, faint, have chest pain or unusual shortness of breath. The remote's pause always works. This is an estimate, not a medical test.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 520)
        #else
        .frame(maxHeight: .infinity, alignment: .top)
        #endif
    }
}

/// The max heart rate you know, if any. It overrides the test peak and the age formula.
struct KnownMaxHRField: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Max heart rate, if you know it") {
                TextField("bpm", value: Binding(get: { model.knownMaxHR > 0 ? model.knownMaxHR : nil },
                                                set: { model.knownMaxHR = $0 ?? 0 }), format: .number)
                    .frame(width: 80)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
            }
            Text(model.knownMax != nil
                 ? "Used instead of the test peak and the age formula, for VO2max and every zone. Clear it to go back."
                 : "From a race or a hard effort. It's more accurate than the age formula, and the test on this pad may not get you to your maximum.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Results of a fitness test.
struct FitnessTestResultView: View {
    @ObservedObject var model: AppModel
    let shown: FitnessTest.Result
    var onClose: () -> Void

    init(model: AppModel, result: FitnessTest.Result, onClose: @escaping () -> Void) {
        self.model = model; self.shown = result; self.onClose = onClose
    }

    var body: some View {
        #if os(iOS)
        ScrollView { sheet }
        #else
        sheet
        #endif
    }

    /// The result worked out again if you've changed your known max heart rate since.
    private var result: FitnessTest.Result {
        if let t = model.latestTest, t.date == shown.date { return t }
        return shown
    }

    private var maxTitle: String {
        if result.maxHRKnown == true { return "Max HR (yours)" }
        return result.maxHRMeasured ? "Max HR (measured)" : "Max HR (age-predicted)"
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fitness test results").font(.title.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compactLayout ? 140 : 180), spacing: 14)], spacing: 14) {
                Tile(title: "VO2max estimate", value: result.vo2max.map { String(format: "%.0f", $0) } ?? "–", size: 48)
                Tile(title: maxTitle, value: "\(result.maxHR)", size: 48,
                     valueColour: Color(red: 1, green: 0.22, blue: 0.37))
                Tile(title: "Threshold speed", value: result.thresholdKmh.map { String(format: "%.1f", $0) } ?? "–", size: 48)
            }
            Text("VO2max in ml/kg/min, from your heart rate across \(result.stages.count) stages (ACSM equations, extrapolated to max HR). Expect ±10–15%. Threshold speed is where your heart rate reaches about 88% of max.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if result.thresholdKmh != nil, model.thresholdFromTest {
                Text("Your workouts now go by this threshold speed.").font(.callout).foregroundStyle(.green)
            }
            Text("Heart-rate zones" + (result.restingHR != nil ? " (heart-rate reserve)" : " (% of max)")).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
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
            KnownMaxHRField(model: model)
            HStack {
                Spacer()
                Button("Close") { onClose() }
                if result.thresholdKmh != nil, !model.thresholdFromTest {
                    Button("Use This Threshold") { model.thresholdFromTest = true; onClose() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 640)
        #endif
    }
}
