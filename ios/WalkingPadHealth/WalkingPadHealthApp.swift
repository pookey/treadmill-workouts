import PadKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct WalkingPadHealthApp: App {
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
