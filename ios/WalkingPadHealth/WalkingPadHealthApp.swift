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
    @StateObject private var importer = HealthImporter()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView(importer: importer)
                .onChange(of: phase) { _, p in
                    if p == .active { Task { await importer.refresh(); await importer.importNew() } }
                }
        }
    }
}

struct ContentView: View {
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
                        Text("Choose the iCloud Drive folder \"Walking pad/Sessions\" that the Mac app writes to.")
                    }
                    Button(importer.folderName == nil ? "Choose Folder" : "Change Folder") { picking = true }
                    Button("Save New Sessions to Apple Health") { Task { await importer.refresh(); await importer.importNew() } }
                        .disabled(importer.folderName == nil)
                    if !importer.status.isEmpty { Text(importer.status).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Apple Watch heart rate to Mac") {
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
            .navigationTitle("Walking Pad")
            .refreshable { await importer.refresh() }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case let .success(url) = result { importer.setFolder(url) }
            }
        }
    }
}
