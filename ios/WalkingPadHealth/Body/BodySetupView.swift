import PadKit
import SwiftUI

/// Height and sex, asked for once: photos are scaled by your height, and body fat goes by height and sex.
struct BodySetupView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: BodyStore
    /// True when it was saved.
    let done: (Bool) -> Void
    @State private var height: Double?
    @State private var sex: BodySex?
    @State private var age: Int?
    @State private var note: String?
    @State private var reading = false

    private var heightOK: Bool { height.map { (120...230).contains($0) } ?? false }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Height, cm") {
                        TextField("", value: $height, format: .number.precision(.fractionLength(0...1)), prompt: Text("needed"))
                            .multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width: 110)
                    }
                    Picker("Sex", selection: $sex) {
                        Text("Choose").tag(BodySex?.none)
                        ForEach(BodySex.allCases, id: \.self) { Text($0 == .male ? "Male" : "Female").tag(BodySex?.some($0)) }
                    }
                    LabeledContent("Age") {
                        TextField("", value: $age, format: .number, prompt: Text("optional"))
                            .multilineTextAlignment(.trailing).keyboardType(.numberPad).frame(width: 110)
                    }
                } footer: {
                    Text(height != nil && !heightOK ? "Type your height in centimetres, between 120 and 230."
                         : "Your height sets the scale of the photos, so measure it if you can. Sex is only for the body fat range.")
                }
                if store.health.available {
                    Section {
                        Button("Fill In from Apple Health") { fill() }.disabled(reading)
                    } footer: { if let note { Text(note) } }
                }
            }
            .navigationTitle("Your Body")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(false) } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .buttonStyle(.borderedProminent).tint(.green)
                        .disabled(!heightOK || sex == nil)
                }
            }
            .keyboardDone()
        }
        .onAppear {
            height = store.heightCm
            sex = store.sex
            age = model.age > 0 ? model.age : nil
        }
    }

    private func save() {
        guard let height, heightOK, let sex else { return }
        if let age, (10...110).contains(age), age != model.age { model.age = age }
        if store.setProfile(heightCm: height, sex: sex) { done(true) } else { note = store.problem }
    }

    private func fill() {
        reading = true
        Task {
            let p = await store.health.profile()
            if let h = p.heightCm { height = (h * 10).rounded() / 10 }
            sex = p.sex ?? sex
            if age == nil { age = p.age }
            note = p.heightCm == nil && p.sex == nil && p.age == nil
                ? "Nothing found. Apple Health may not have it, or may not be sharing it with this app."
                : "Filled in what Apple Health has. Check it before saving."
            reading = false
        }
    }
}

/// Before the photos: today's weight.
struct BodyNewCheckIn: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: BodyStore
    @State private var weight: Double?
    @State private var capturing = false
    @Environment(\.dismiss) private var dismiss

    private var weightOK: Bool { weight.map { (30...300).contains($0) } ?? true }
    private var busy: Bool { model.runner != nil || model.localActive || model.remote != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Weight, kg") {
                        TextField("", value: $weight, format: .number.precision(.fractionLength(0...1)), prompt: Text("optional"))
                            .multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width: 110)
                    }
                } footer: {
                    Text(weightOK ? "Helps to tell what a change means." : "Type your weight in kilograms, between 30 and 300.")
                }
            }
            .navigationTitle("New Check-In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Take Photos") { capturing = true }
                        .buttonStyle(.borderedProminent).tint(.green)
                        .disabled(!weightOK || busy || profile == nil)
                }
            }
            .keyboardDone()
        }
        .task {
            if let w = await store.health.recentWeight(), weight == nil { weight = (w * 10).rounded() / 10 }
        }
        .fullScreenCover(isPresented: $capturing) {
            if let profile {
                BodyCaptureView(profile: profile, previous: store.checkIns.first { $0.result?.isComparable ?? false }?.result, atTapeLevel: { r in
                    let c = BodyCheckIn(profile: profile, result: r)
                    return BodyTrend(store.checkIns + [c]).checkIn(c.id)?.result ?? r
                }, onDone: { result, photos in
                    store.add(BodyCheckIn(profile: profile, result: result), photos: photos)
                    capturing = false
                    dismiss()
                }, onCancel: { capturing = false })
            }
        }
    }

    private var profile: BodyProfile? {
        guard let h = store.heightCm, let s = store.sex else { return nil }
        return BodyProfile(heightCm: h, sex: s, age: model.age > 0 ? model.age : nil, weightKg: weight)
    }
}
