import PadKit
import SwiftUI

/// Everything you can set, in one place. The iPhone adds its Apple Health section.
struct SettingsView<Extra: View>: View {
    @ObservedObject var model: AppModel
    @AppStorage(CuePlayer.beepsKey) private var beeps = true
    @AppStorage(CuePlayer.speechKey) private var speech = true
    @ViewBuilder var extra: () -> Extra
    @State private var pairing = false
    private var other: String { compactLayout ? "Mac" : "iPhone" }

    private func optional(_ v: Binding<Int>) -> Binding<Int?> {
        Binding(get: { v.wrappedValue > 0 ? v.wrappedValue : nil }, set: { v.wrappedValue = $0 ?? 0 })
    }

    var body: some View {
        Form {
            Section {
                number("Age", optional($model.age), "years")
                number("Resting heart rate", optional($model.restingHR), "optional")
                number("Max heart rate", optional($model.knownMaxHR), "if you know it")
            } header: { Text("You") } footer: {
                Text("Used for your heart-rate zones. A max you know, from a race or a hard effort, beats the age formula and the fitness test.")
                    .footerText()
            }
            Section {
                if let t = model.latestTest?.thresholdKmh {
                    Toggle("From my fitness test (\(String(format: "%.1f", t)) km/h)", isOn: $model.thresholdFromTest)
                }
                if model.latestTest?.thresholdKmh == nil || !model.thresholdFromTest {
                    LabeledContent("Threshold speed, km/h") {
                        TextField("", value: Binding(get: { model.manualThresholdKmh > 0 ? model.manualThresholdKmh : nil },
                                                     set: { model.manualThresholdKmh = min(max($0 ?? 0, 0), 20) }),
                                  format: .number.precision(.fractionLength(1)), prompt: Text(String(format: "%.1f", defaultThresholdKmh)))
                            .multilineTextAlignment(.trailing).frame(width: 90)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                    }
                }
            } header: { Text("Threshold speed") } footer: {
                Text("The fastest you could hold for about an hour. Workouts written in percent, Zwift files and the speed colours go by it.")
                    .footerText()
            }
            Section("During a workout") {
                Toggle("3-2-1 beeps before each step", isOn: $beeps)
                Toggle("Spoken \"Next: …\" cues", isOn: $speech)
                Toggle("Pause the belt when I step off", isOn: $model.pauseOnStepOff)
            }
            Section {
                LabeledContent("Strap name") {
                    TextField("", text: $model.hrName, prompt: Text("Any strap")).multilineTextAlignment(.trailing)
                }
            } header: { Text("Heart rate") } footer: {
                Text("Only needed if another strap nearby gets picked up. Type part of yours, e.g. Polar.")
                    .footerText()
            }
            Section {
                if let name = model.link.pairedName {
                    LabeledContent(name, value: model.peerName != nil ? "Connected" : "Not connected")
                    Button("Unpair", role: .destructive) { PairKey.delete(); model.link.pairingChanged(); model.objectWillChange.send() }
                }
                Button(model.link.pairedName == nil ? "Pair with \(other)…" : "Pair Again…") { pairing = true }
            } header: { Text(other) } footer: {
                Text("Paired, either one can run a workout while the other shows it, and your settings, plan, tests, workouts and history stay the same on both. The link is encrypted.")
                    .footerText()
            }
            extra()
            Section {
                Button("Reload Workouts") { model.reloadAndShare() }
                #if os(macOS)
                Button("Open Workouts Folder") { model.openWorkoutsFolder() }
                Button("Show FIT Files") { model.openFitFolder() }
                #endif
            } header: { Text("Your own workouts") } footer: {
                Text("Add .txt or Zwift .zwo files" + (compactLayout ? " in the Files app, under On My iPhone › Walking Pad › Workouts" : " to the workouts folder")
                     + ". One step a line: \"5m 3.0-5.0 Warm up\" in km/h, or \"4m 105% Hard\" of your threshold. \"10x\" repeats the indented lines below it.")
                    .footerText()
            }
        }
        .formStyle(.grouped)
        // On the form, not the section: there, the first one after launch closed itself after a second.
        .sheet(isPresented: $pairing) {
            PairingView(link: model.link) { model.link.pairingChanged(); model.objectWillChange.send() }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func number(_ title: String, _ v: Binding<Int?>, _ prompt: String) -> some View {
        LabeledContent(title) {
            TextField("", value: v, format: .number, prompt: Text(prompt)).multilineTextAlignment(.trailing).frame(width: 110)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
        }
    }
}

extension SettingsView where Extra == EmptyView {
    init(model: AppModel) { self.init(model: model) { EmptyView() } }
}

extension Text {
    /// Mac forms put footers on the right; long text reads better from the left.
    func footerText() -> some View {
        multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}
