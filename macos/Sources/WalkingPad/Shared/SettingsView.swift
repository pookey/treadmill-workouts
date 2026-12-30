import PadKit
import SwiftUI

/// Everything you can set, in one place. The iPhone adds its Apple Health section.
struct SettingsView<Extra: View>: View {
    @ObservedObject var model: AppModel
    @AppStorage(CuePlayer.beepsKey) private var beeps = true
    @AppStorage(CuePlayer.speechKey) private var speech = true
    @ViewBuilder var extra: () -> Extra
    @State private var pairing = false
    @State private var choosing = false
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
            TreadmillSection(model: model, pad: model.pad, choosing: $choosing)
            Section {
                Toggle("3-2-1 beeps before each step", isOn: $beeps)
                Toggle("Spoken \"Next: …\" cues", isOn: $speech)
                Toggle("Pause the belt when I step off", isOn: $model.pauseOnStepOff)
            } header: { Text("During a workout") } footer: {
                Text("Stepping off is only noticed on a treadmill that counts steps, as the R3 does."
                     + (model.canRunOutside ? " Outside, the cues also tell you when to speed up or ease off." : "")).footerText()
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
                     + ". One step a line: \"5m 3.0-5.0 Warm up\" in km/h, or \"4m 105% Hard\" of your threshold. \"@6%\" after the speed is an incline. \"10x\" repeats the indented lines below it.")
                    .footerText()
            }
        }
        .formStyle(.grouped)
        // On the form, not the section: there, the first one after launch closed itself after a second.
        .sheet(isPresented: $pairing) {
            PairingView(link: model.link) { model.link.pairingChanged(); model.objectWillChange.send() }
        }
        .sheet(isPresented: $choosing) {
            if let b = model.bluetooth { TreadmillPicker(bluetooth: b, isPresented: $choosing) }
        }
        .keyboardDone()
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

/// Which treadmill to use, and how fast it may go.
private struct TreadmillSection: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pad: PadClient
    @Binding var choosing: Bool

    var body: some View {
        Section {
            if let b = model.bluetooth {
                ChosenRow(bluetooth: b, connected: pad.connected)
                Button("Choose Treadmill…") { choosing = true }
                    .disabled(model.runner != nil || model.localActive || pad.data.moving)
            }
            Stepper(String(format: "Top speed: %.1f km/h", model.topSpeedKmh), value: $model.topSpeedKmh, in: AppModel.topSpeedRange, step: 0.5)
        } header: { Text("Treadmill") } footer: {
            Text("The app never sets the belt faster than this top speed, whatever the workout says or the treadmill can do. The training plan and the fitness test go by it too."
                 + (pad.connected && pad.range.maxKmh < model.topSpeedKmh ? String(format: " This treadmill goes up to %.1f km/h.", pad.range.maxKmh) : "")
                 + (pad.connected && pad.inclineSettable ? " Its incline goes up to \(formatIncline(pad.inclineRange?.maxPct ?? 0))." : ""))
                .footerText()
        }
    }

    private struct ChosenRow: View {
        @ObservedObject var bluetooth: BluetoothPad
        let connected: Bool
        var body: some View {
            LabeledContent(bluetooth.chosen?.name ?? "KingSmith R3", value: connected ? "Connected" : "Not connected")
        }
    }
}

private struct TreadmillPicker: View {
    @ObservedObject var bluetooth: BluetoothPad
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose a treadmill").font(.title2.bold())
            Text("Turn it on and close its own app. It needs Bluetooth FTMS, the standard for gym machines. Only pick one you're about to use yourself: the app can start its belt.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 8) {
                    row("KingSmith R3", "Any R3 nearby", picked: bluetooth.chosen == nil) { bluetooth.choose(nil) }
                    // The chosen one doesn't show up in a search while it's connected.
                    if let c = bluetooth.chosen, !bluetooth.nearby.contains(where: { $0.id == c.id }) { row(c.name, "", picked: true) {} }
                    ForEach(bluetooth.nearby) { t in
                        row(t.name, "ID \(t.id.uuidString.suffix(4))", picked: bluetooth.chosen?.id == t.id) { bluetooth.choose(t) }
                    }
                }
            }
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking for treadmills…").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { isPresented = false }.keyboardShortcut(.defaultAction)
            }
            Text("The first time, stand beside the belt and try starting, changing speed and pausing before you get on. Keep its safety key or stop button within reach.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 440, height: 460)
        #endif
        .onAppear { bluetooth.browse(true) }
        .onDisappear { bluetooth.browse(false) }
    }

    private func row(_ name: String, _ detail: String, picked: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack {
                VStack(alignment: .leading) {
                    Text(name)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if picked { Image(systemName: "checkmark").foregroundStyle(.green) }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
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
