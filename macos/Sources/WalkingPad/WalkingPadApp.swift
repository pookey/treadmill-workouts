import AppKit
import SwiftUI

@main
struct WalkingPadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Walking Pad", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 900, minHeight: 640)
                .preferredColorScheme(.dark)
                .onAppear { delegate.model = model }
        }
        .windowResizability(.contentMinSize)
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let r = model.runner {
            RunView(model: model, runner: r, pad: model.pad, hr: model.hr)
        } else {
            LibraryView(model: model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Safety: pause the belt (and save what was recorded) before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        Task { @MainActor in
            if let r = model.runner {
                await r.shutdown()
            } else if model.pad.connected, model.pad.data.moving {
                try? await model.pad.pause()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
