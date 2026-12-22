import PadKit
import SwiftUI

/// Set-up sheet for a free walk or run: a starting speed and, if you like, a goal.
struct FreeWalkSetup: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Free walk").font(.title.bold())
            Text("Set the speed as you go with + and −, here, on your Watch or on the pad's remote.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Stepper(String(format: "Start at %.1f km/h", model.freeStartKmh), value: $model.freeStartKmh, in: 1...12, step: 0.5)
            Picker("Goal", selection: $model.freeGoal) { ForEach(AppModel.FreeGoalKind.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            switch model.freeGoal {
            case .none: Text("It ends when you end it.").font(.callout).foregroundStyle(.secondary)
            case .time: Stepper("\(model.freeMinutes) minutes", value: $model.freeMinutes, in: 5...240, step: 5)
            case .distance: Stepper(String(format: "%.1f km", model.freeKm), value: $model.freeKm, in: 0.5...42, step: 0.5)
            }
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }.keyboardShortcut(.cancelAction)
                Button("Open") { isPresented = false; model.startFreeWalk() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 420)
        #else
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.medium, .large])
        #endif
    }
}
