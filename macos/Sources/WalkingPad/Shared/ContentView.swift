import PadKit
import SwiftUI

/// The iPhone shows one column and tabs; the Mac has room for more side by side.
#if os(iOS)
let compactLayout = true
#else
let compactLayout = false
#endif

/// The Mac's window: the workouts, a workout running here, or a mirror of one running on the iPhone.
struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if !WorkoutScreen.showing(model) { LibraryView(model: model) } else { WorkoutScreen(model: model) }
    }
}

/// The workout under way, here or on the other device. It takes over the whole screen.
struct WorkoutScreen: View {
    @ObservedObject var model: AppModel

    static func showing(_ m: AppModel) -> Bool { m.runner != nil || m.outdoor != nil || m.remote != nil }

    var body: some View {
        #if os(iOS)
        if let o = model.outdoor { OutdoorRunView(model: model, runner: o, hr: model.hr) } else { onTreadmill }
        #else
        onTreadmill
        #endif
    }

    @ViewBuilder private var onTreadmill: some View {
        if let r = model.runner {
            RunView(model: model, runner: r, pad: model.pad, hr: model.hr)
        } else if let s = model.remote {
            MirrorView(model: model, status: s)
        }
    }
}
