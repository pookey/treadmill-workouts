import PadKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sets up the Watch relay at launch: when the Watch mirrors a workout, iOS launches this app in the
/// background and only waits a few seconds for the mirroring handler.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = LiveRelay.shared
        return true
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
        // Workouts run on this iPhone go straight into Apple Health (unless the Watch recorded them).
        model.saveSession = { [weak importer] s in await importer?.saveNow(s) }
        // Workouts run on the Mac arrive over the local network when this app is open.
        model.onRemoteSession = { [weak importer] s in Task { await importer?.saveNow(s) } }
        // The running workout, here or on the Mac, on the Lock Screen and in the Dynamic Island.
        model.onLiveStatus = { LiveActivityController.shared.update($0) }
        model.onLibrary = { LiveRelay.shared.publishLibrary($0) }
        // Create the controller now so it ends any Live Activity left over from a killed run.
        _ = LiveActivityController.shared
        _importer = StateObject(wrappedValue: importer)
        _model = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                ContentView(model: model)
                    .tabItem { Label("Workouts", systemImage: "figure.walk") }
                HealthView(importer: importer)
                    .tabItem { Label("Health", systemImage: "heart.text.square") }
            }
            .preferredColorScheme(.dark)
            .onChange(of: phase) { _, p in
                if p == .active { model.reload(); Task { await importer.refresh(); await importer.importNew() } }
            }
        }
    }
}

/// Sessions the Mac app saved to iCloud Drive, for Apple Health, and the live link status.
struct HealthView: View {
    @ObservedObject var importer: HealthImporter
    @ObservedObject private var relay = LiveRelay.shared
    @State private var picking = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let name = importer.folderName {
                        LabeledContent("Sessions folder", value: name)
                    } else {
                        Text("Workouts you run on this iPhone are saved to Apple Health by themselves. For workouts run on the Mac while this app is closed, choose the iCloud Drive folder \"Walking pad/Sessions\" that the Mac app writes to.")
                    }
                    Button(importer.folderName == nil ? "Choose Folder" : "Change Folder") { picking = true }
                    Button("Save New Sessions to Apple Health") { Task { await importer.refresh(); await importer.importNew() } }
                        .disabled(importer.folderName == nil)
                    if !importer.status.isEmpty { Text(importer.status).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Apple Watch and Mac") {
                    LabeledContent("Mac", value: relay.macName ?? "Not found")
                    LabeledContent("Watch workout", value: relay.watchLinked ? "Linked" : "Not running")
                    if relay.watchLinked, let bpm = relay.lastHeartRate { LabeledContent("Heart rate", value: "\(bpm) bpm") }
                }
                Section("Sessions") {
                    ForEach(importer.items) { item in
                        if let s = item.session {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(s.name).font(.headline)
                                    Text("\(s.start.formatted(date: .abbreviated, time: .shortened)) · \(formatDuration(s.activeSeconds)) · \(String(format: "%.2f km", s.distanceM / 1000))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: importer.imported.contains(s.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(importer.imported.contains(s.id) ? .green : .secondary)
                            }
                        } else {
                            Text("\(item.id): \(item.error ?? "unreadable")").font(.caption).foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("Apple Health")
            .refreshable { await importer.refresh() }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case let .success(url) = result { importer.setFolder(url) }
            }
        }
    }
}
