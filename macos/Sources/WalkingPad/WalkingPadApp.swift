import AppKit
import PadKit
import SwiftUI

@main
struct WalkingPadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.mac()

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

extension AppModel {
    static func mac() -> AppModel {
        let link = WatchLink()
        let m = AppModel(link: link)
        // Send the session to the iPhone app (if it's open) to save to Apple Health now, and leave a copy in
        // iCloud Drive that it picks up later otherwise. It skips sessions it has already saved.
        m.saveSession = { [weak link] s in
            let file = exportForHealth(s)
            let linked = link?.phoneConnected ?? false
            if linked { link?.send(.healthSession(s)) }
            if s.watchRecorded == true { return "Recorded by Apple Watch" }
            if linked { return "Sent to iPhone for Apple Health" }
            return file != nil ? "Saved to iCloud Drive: the iPhone app adds it to Apple Health next time it opens" : nil
        }
        return m
    }

    /// iCloud Drive folder that the iPhone app reads to save sessions to Apple Health.
    static var healthHandoffDir: URL? {
        let icloud = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        guard FileManager.default.fileExists(atPath: icloud.path) else { return nil }
        return icloud.appendingPathComponent("Walking pad/Sessions")
    }

    /// Writes the session as JSON to iCloud Drive for the iPhone app. Returns the file, or nil.
    static func exportForHealth(_ s: HealthSession) -> URL? {
        guard let dir = healthHandoffDir else { return nil }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd-HHmmss"
            let url = dir.appendingPathComponent("\(f.string(from: s.start)).json")
            try HealthSession.encoder.encode(s).write(to: url)
            return url
        } catch {
            return nil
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
