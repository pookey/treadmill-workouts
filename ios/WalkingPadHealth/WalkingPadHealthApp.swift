import HealthKitUI  // shouldHandleActiveWorkoutRecovery
import PadKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sets up the Watch relay at launch: when the Watch mirrors a workout, iOS launches this app in the
/// background and only waits a few seconds for the mirroring handler.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = LiveRelay.shared
        // A crash cut a workout short: the belt may still be running with nobody in charge. The pad's
        // Bluetooth, the Watch's workout or our own one gets the app opened again, whichever is first.
        MainActor.assumeIsolated {
            if let model = Self.model, model.cutShort != nil { model.stopBeltAfterCrash() }
        }
        return true
    }

    /// iOS opened the app again because it crashed during a workout of its own (see `PhoneWorkoutSession`).
    func application(_ application: UIApplication, configurationForConnecting scene: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if #available(iOS 26.0, *), options.shouldHandleActiveWorkoutRecovery {
            Task { @MainActor in await PhoneWorkoutSession.shared.endRecovered() }
        }
        return UISceneConfiguration(name: nil, sessionRole: scene.role)
    }

    /// iOS is closing the app: save the recording, and use the few seconds it allows to stop the belt.
    func applicationWillTerminate(_ application: UIApplication) {
        guard let model = Self.model else { return }
        var done = false
        Task { @MainActor in await model.shutdown(); done = true }
        let limit = Date().addingTimeInterval(4)
        while !done, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    @MainActor static weak var model: AppModel?

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        Task { await HealthImporter.shared?.retry() }  // unlocked: Apple Health can be read again
    }
}

@main
struct WalkingPadHealthApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var importer: HealthImporter
    @StateObject private var model: AppModel
    @Environment(\.scenePhase) private var phase

    init() {
        let importer = HealthImporter()
        let model = AppModel(link: LiveRelay.shared)
        AppDelegate.model = model
        // Workouts run on this iPhone go straight into Apple Health (unless the Watch recorded them).
        model.saveSession = { [weak importer] s in await importer?.saveNow(s) }
        // Workouts run on the Mac arrive over the local network when this app is open.
        model.onRemoteSession = { [weak importer] s in Task { await importer?.saveNow(s) } }
        // The running workout, here or on the Mac, on the Lock Screen and in the Dynamic Island.
        model.onLiveStatus = { LiveActivityController.shared.update($0) }
        // Its Pause button, on the workout wherever it runs.
        PauseBeltIntent.pause = { [weak model] in
            guard let model else { return }
            if let o = model.outdoor { o.pause() } else if let r = model.runner, r.active { await r.perform(.pause) } else if model.remote != nil { model.sendCommand(.pause) }
        }
        model.onLibrary = { LiveRelay.shared.publishLibrary($0) }
        // Running outside: this iPhone's GPS, and your weight for the calories.
        LocationSource.shared.demoHeartRate = { [weak model] in model?.hr.watchReading($0) }
        LocationSource.shared.onGiveUp = { [weak model] in
            model?.closeOutside()
            model?.notice = "The run outside was closed, as it wasn't started."
        }
        model.onOutside = { LocationSource.shared.follow($0) }
        model.bodyMassKg = { [weak importer] in
            guard !LocationSource.isDemo else { return nil }
            while LocationSource.shared.asking { try? await Task.sleep(for: .seconds(0.5)) }  // one permission at a time
            return await importer?.bodyMassKg()
        }
        LiveRelay.shared.emptyInbox()
        // Create the controller now so it ends any Live Activity left over from a killed run.
        _ = LiveActivityController.shared
        _importer = StateObject(wrappedValue: importer)
        _model = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, importer: importer)
            .preferredColorScheme(.dark)
            .onChange(of: phase) { _, p in
                if p == .active { model.reloadAndShare(); Task { await importer.refresh(); await importer.importNew() } }
            }
        }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    let importer: HealthImporter
    @ObservedObject private var relay = LiveRelay.shared

    var body: some View {
        // A workout takes the whole screen, without the tab bar.
        if WorkoutScreen.showing(model) {
            WorkoutScreen(model: model)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let note = relay.watchNote {
                        Button { relay.watchNote = nil } label: {
                            Label(note, systemImage: "applewatch.slash").font(.footnote).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.bar)
                        .accessibilityHint("Hides this message")
                    }
                }
        } else {
            TabView {
                NavigationStack { LibraryView(model: model).navigationTitle("Walking Pad") }
                    .tabItem { Label("Workouts", systemImage: "figure.walk") }
                NavigationStack { HistoryView(model: model, history: model.history).navigationTitle("History") }
                    .tabItem { Label("History", systemImage: "chart.bar.fill") }
                NavigationStack { BodyTab(model: model).navigationTitle("Body") }
                    .tabItem { Label("Body", systemImage: "figure.arms.open") }
                NavigationStack {
                    SettingsView(model: model) { HealthSection(importer: importer) }.navigationTitle("Settings")
                }
                .tabItem { Label("Settings", systemImage: "gearshape") }
            }
        }
    }
}

/// Apple Health, and the links to the Mac and the Watch, in Settings.
struct HealthSection: View {
    @ObservedObject var importer: HealthImporter
    @ObservedObject private var relay = LiveRelay.shared
    @State private var picking = false

    private var waiting: Int { importer.items.filter { $0.session.map { !importer.imported.contains($0.id) } ?? false }.count }

    var body: some View {
        Section {
            LabeledContent("Waiting to be saved", value: waiting == 0 ? "None" : "\(waiting)")
            if waiting > 0 { Button("Save to Apple Health Now") { Task { await importer.refresh(); await importer.importNew() } } }
            if let name = importer.folderName { LabeledContent("Mac workouts folder", value: name) }
            Button(importer.folderName == nil ? "Choose the Mac's Sessions Folder" : "Change Folder") { picking = true }
            if !importer.status.isEmpty { Text(importer.status).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Apple Health") } footer: {
            Text("Workouts save by themselves. For ones the Mac runs while this app is closed, choose the iCloud Drive folder Walking pad › Sessions.")
        }
        .task { await importer.refresh() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { importer.setFolder(url) }
        }
        Section("Apple Watch") {
            LabeledContent("Apple Watch", value: relay.watchLinked ? "In a workout" : relay.watchReachable ? "Connected" : "App not open")
        }
    }
}
