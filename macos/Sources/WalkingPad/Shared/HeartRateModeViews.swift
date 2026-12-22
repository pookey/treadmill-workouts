import PadKit
import SwiftUI

/// Set-up sheet for heart-rate mode: pick a zone, a duration and a top speed.
struct HeartRateModeSetup: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool

    var body: some View {
        #if os(iOS)
        ScrollView { sheet }
        #else
        sheet
        #endif
    }

    private var zones: [FitnessTest.Zone]? { model.hrZones }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Heart-rate mode").font(.title.bold())
            Text("The app sets the belt speed to keep your heart rate in the zone you pick. It changes speed in small steps and waits for your heart rate to catch up, slows down sooner than it speeds up, and never goes above your top speed. 5 minutes' warm-up first and 3 minutes' cool-down after.")
                .fixedSize(horizontal: false, vertical: true)
            if model.latestTest == nil, model.knownMax == nil {
                LabeledContent("Age") {
                    TextField("Age", value: $model.age, format: .number).frame(width: 80)
                        .textFieldStyle(.roundedBorder)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                }
            }
            if let zones {
                Picker("Zone", selection: $model.hrModeZone) {
                    ForEach(zones.indices, id: \.self) { i in
                        Text("\(zones[i].name) · \(zones[i].low)–\(zones[i].high) bpm").tag(i)
                    }
                }
                #if os(macOS)
                .pickerStyle(.radioGroup)
                #endif
                Text(model.latestTest != nil ? "Zones from your last fitness test" + (model.knownMax != nil ? " and your max heart rate." : ".")
                     : model.knownMax != nil ? "Zones from your max heart rate. Do the fitness test for starting speeds that fit you."
                     : "Zones from your age. Do the fitness test for zones and starting speeds that fit you.")
                    .font(.callout).foregroundStyle(.secondary)
                KnownMaxHRField(model: model)
            } else {
                Text("Enter your age, or do the fitness test, to work out your heart-rate zones.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Stepper("Heart-rate part: \(model.hrModeMinutes) min", value: $model.hrModeMinutes, in: 5...120, step: 5)
            let highest = max(model.pad.topSpeedKmh, 3)
            let top = Binding(get: { min(model.hrModeTopKmh, highest) }, set: { model.hrModeTopKmh = $0 })
            Stepper(String(format: "Top speed: %.1f km/h", top.wrappedValue), value: top, in: 3...highest, step: 0.5)
            if !model.hr.connected, model.hr.current == nil {
                Label("No heart rate yet. Put on your strap, or start the workout on the Watch.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if model.pad.limited, model.hrModeTopKmh > model.pad.maxSpeedKmh {
                Label(String(format: "The handle is down, so the belt stops at %.0f km/h", model.pad.maxSpeedKmh), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Open") {
                    isPresented = false
                    model.startHeartRateMode()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(zones == nil)
            }
            Text("Without a heart-rate reading the speed never rises, and after a minute it eases down to a walk. The \(model.pad.kind == .r3 ? "remote's" : "treadmill's own") +/- and pause always work; heart-rate mode carries on from the speed you set.")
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
