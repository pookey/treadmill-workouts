import PadKit
import SwiftUI

/// Tape measurements: added to a check-in, or a check-in of their own.
struct BodyTapeView: View {
    @ObservedObject var store: BodyStore
    /// Nil for a new check-in with only the tape.
    let checkIn: BodyCheckIn?
    let age: Int?
    @State private var date = Date()
    @State private var weight: Double?
    @State private var tape: [BodyPart: Double] = [:]
    @State private var failure: String?
    @State private var help = false
    @Environment(\.dismiss) private var dismiss

    /// Left and right each have a field. Their average has one only where it was filled in before.
    private var parts: [BodyPart] { BodyPart.allCases.filter { $0.sides.isEmpty || checkIn?.tape[$0] != nil } }

    private static let range = 10.0...250.0
    private var wrong: Bool { tape.values.contains { !Self.range.contains($0) } || !(weight.map { (30...300).contains($0) } ?? true) }

    var body: some View {
        NavigationStack {
            Form {
                if checkIn == nil {
                    Section {
                        DatePicker("Date", selection: $date, in: ...Date(), displayedComponents: [.date])
                        LabeledContent("Weight, kg") { field($weight) }
                    }
                }
                Section {
                    Button { help = true } label: { Label("How to measure each one", systemImage: "questionmark.circle") }
                }
                Section {
                    ForEach(parts) { part in
                        LabeledContent("\(part.name), cm") {
                            field(Binding(get: { tape[part] }, set: { tape[part] = $0 }))
                        }
                    }
                } footer: {
                    Text(wrong ? "One of these can't be right. Sizes are in centimetres."
                         : "Fill in what you like. Done within three days of photos, it sets the level of the photo sizes.")
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("Tape Measure")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .buttonStyle(.borderedProminent).tint(.green)
                        .disabled(wrong || (tape.isEmpty && (checkIn?.tape.isEmpty ?? true)))
                }
            }
            .keyboardDone()
            .sheet(isPresented: $help) { BodyHelpView(tapeOnly: true) }
        }
        .onAppear { tape = checkIn?.tape ?? [:] }
        .task {
            if checkIn == nil, let w = await store.health.recentWeight(), weight == nil { weight = (w * 10).rounded() / 10 }
        }
    }

    private func field(_ v: Binding<Double?>) -> some View {
        TextField("", value: v, format: .number.precision(.fractionLength(0...1)), prompt: Text("–"))
            .multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width: 110)
    }

    private func save() {
        let ok: Bool
        if let checkIn {
            ok = store.setTape(tape, for: checkIn.id)
        } else if let h = store.heightCm, let s = store.sex {
            ok = store.add(BodyCheckIn(date: date, profile: BodyProfile(heightCm: h, sex: s, age: age, weightKg: weight), tape: tape))
        } else {
            ok = false
        }
        if ok { dismiss() } else { failure = store.problem ?? "That couldn't be saved."; store.problem = nil }
    }
}
