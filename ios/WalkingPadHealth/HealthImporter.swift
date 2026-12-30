import CoreLocation
import Foundation
import HealthKit
import PadKit

/// Writes `HealthSession`s (from this app or the Mac's) to Apple Health as walking or running workouts:
/// indoor ones, or outdoor ones with their route.
@MainActor
final class HealthImporter: ObservableObject {
    struct Item: Identifiable {
        let url: URL
        let session: HealthSession?
        let error: String?
        var id: String { url.lastPathComponent }
    }

    @Published var items: [Item] = []
    @Published var imported: Set<UUID> = Set((UserDefaults.standard.stringArray(forKey: "imported") ?? []).compactMap(UUID.init))
    @Published var status = ""
    @Published var folderName: String?

    private let store = HKHealthStore()
    private var folderURL: URL?

    static weak var shared: HealthImporter?
    /// Being saved right now, so two triggers at once can't save one twice.
    private var saving: Set<UUID> = []

    init() {
        restoreFolder()
        Self.shared = self
    }

    // MARK: Folder (picked once, remembered as a security-scoped bookmark)

    func setFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { status = "Couldn't open that folder."; return }
        defer { url.stopAccessingSecurityScopedResource() }
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: "folderBookmark")
        }
        folderURL = url
        folderName = url.lastPathComponent
        Task { await refresh() }
    }

    private func restoreFolder() {
        guard let data = UserDefaults.standard.data(forKey: "folderBookmark") else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
            folderURL = url
            folderName = url.lastPathComponent
            if stale { setFolder(url) }
        }
    }

    /// Sessions copied into this app's own Documents/Import folder (e.g. a recording re-made on the Mac).
    var importDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Import")
    }

    func refresh() async {
        let documents = importDir.deletingLastPathComponent()
        let own = [importDir, AppModel.sessionsDir(in: documents)]
            .flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "json" }
        guard let dir = folderURL else { items = load(own); return }
        guard dir.startAccessingSecurityScopedResource() else { status = "Lost access to the folder. Choose it again."; return }
        defer { dir.stopAccessingSecurityScopedResource() }
        // Ask iCloud to download anything not on the phone yet.
        let coordinator = NSFileCoordinator()
        var err: NSError?
        var urls: [URL] = []
        coordinator.coordinate(readingItemAt: dir, options: [], error: &err) { d in
            let all = (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []
            for u in all where u.lastPathComponent.hasSuffix(".icloud") {
                try? FileManager.default.startDownloadingUbiquitousItem(at: u)
            }
            urls = all.filter { $0.pathExtension == "json" }
        }
        items = load(own + urls)
    }

    /// Sessions that couldn't be saved before (e.g. the iPhone was locked): try again.
    func retry() async {
        await refresh()
        guard items.contains(where: { $0.session.map { !imported.contains($0.id) } ?? false }) else { return }
        await importNew()
    }

    private func load(_ urls: [URL]) -> [Item] {
        var seen: Set<UUID> = []  // the same session can be here and in iCloud Drive
        return urls.map { u in
            do {
                let s = try HealthSession.decoder.decode(HealthSession.self, from: Data(contentsOf: u))
                return Item(url: u, session: s, error: nil)
            } catch {
                return Item(url: u, session: nil, error: error.localizedDescription)
            }
        }
        .filter { $0.session.map { seen.insert($0.id).inserted } ?? true }
        .sorted { ($0.session?.start ?? .distantPast) > ($1.session?.start ?? .distantPast) }
    }

    // MARK: Apple Health

    private var shareTypes: Set<HKSampleType> {
        [HKObjectType.workoutType(), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.activeEnergyBurned),
         HKQuantityType(.heartRate), HKQuantityType(.stepCount)]
    }

    /// Asks for what saving these needs. The route is only asked about for a run outside (when it's opened, see
    /// `bodyMassKg`, or else when it's saved), so if you only use a treadmill you never see it. Finishing a route needs reading as well as writing.
    private func authorise(for sessions: [HealthSession]) async throws {
        var share = shareTypes
        var read: Set<HKObjectType> = [HKObjectType.workoutType()]
        if sessions.contains(where: { $0.outdoor == true && $0.route != nil && $0.watchRecorded != true }) {
            share.insert(HKSeriesType.workoutRoute())
            read.insert(HKSeriesType.workoutRoute())
        }
        try await store.requestAuthorization(toShare: share, read: read)
    }

    /// Your latest weight in Apple Health, for the calories of a run outside. Nil without one, or without permission.
    /// Called when the run is opened, so it also asks for all that saving it needs: at the end the iPhone may be locked.
    func bodyMassKg() async -> Double? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let type = HKQuantityType(.bodyMass)
        do {
            try await store.requestAuthorization(toShare: shareTypes.union([HKSeriesType.workoutRoute()]),
                                                 read: [type, HKObjectType.workoutType(), HKSeriesType.workoutRoute()])
            let latest = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type)],
                                                 sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
            return try await latest.result(for: store).first?.quantity.doubleValue(for: .gramUnit(with: .kilo))
        } catch {
            return nil
        }
    }

    func importNew() async {
        guard HKHealthStore.isHealthDataAvailable() else { status = "Apple Health isn't available on this device."; return }
        do {
            try await authorise(for: items.compactMap(\.session).filter { !imported.contains($0.id) })
        } catch {
            status = "Health permission failed: \(error.localizedDescription)"
            return
        }
        var count = 0
        var skipped = 0
        var routeless = 0
        var failure: String?
        for item in items {
            guard let s = item.session, !imported.contains(s.id), saving.insert(s.id).inserted else { continue }
            defer { saving.remove(s.id) }
            do {
                // Files put in Documents/Import are deliberate replacements (e.g. a rebuilt recording):
                // save them even if another workout overlaps; only skip one this app already saved.
                let replacement = item.url.deletingLastPathComponent().standardizedFileURL == importDir.standardizedFileURL
                if try await alreadyInHealth(s, overlapCounts: !replacement) {
                    skipped += 1
                } else {
                    if try await !save(s) { routeless += 1 }
                    count += 1
                }
                imported.insert(s.id)
                UserDefaults.standard.set(imported.map(\.uuidString), forKey: "imported")
            } catch {
                failure = "Couldn't save \(s.name) yet: \(error.localizedDescription)"
            }
        }
        var parts: [String] = failure.map { [$0] } ?? []
        if count > 0 { parts.append("Saved \(count) workout\(count == 1 ? "" : "s") to Apple Health.") }
        if routeless > 0 { parts.append("Couldn't add the route to \(routeless == 1 ? "one" : "\(routeless)") of them.") }
        if skipped > 0 { parts.append("Skipped \(skipped) already recorded by Apple Watch.") }
        status = parts.isEmpty ? "Nothing new to save." : parts.joined(separator: " ")
    }

    /// Saves one session now: a workout this app just ran, or one the Mac sent over the local network.
    /// Returns a note for the run screen.
    @discardableResult
    func saveNow(_ s: HealthSession) async -> String? {
        guard HKHealthStore.isHealthDataAvailable() else { return "Apple Health isn't available on this device." }
        guard !imported.contains(s.id) else { return "Saved to Apple Health" }
        guard saving.insert(s.id).inserted else { return "Saving to Apple Health" }
        defer { saving.remove(s.id) }
        do {
            try await authorise(for: [s])
            let note: String
            if try await alreadyInHealth(s) {
                note = "Recorded by Apple Watch"
            } else {
                note = try await save(s) ? "Saved to Apple Health" : "Saved to Apple Health, without the route"
            }
            imported.insert(s.id)
            UserDefaults.standard.set(imported.map(\.uuidString), forKey: "imported")
            status = "\(s.name): \(note.lowercased())."
            return note
        } catch {
            // It's kept in the Sessions folder, and `retry` picks it up from there.
            status = "Couldn't save \(s.name) yet: \(error.localizedDescription)"
            return "Not in Apple Health yet. It's kept, and saved when you next unlock the iPhone with this app open."
        }
    }

    /// True if the Watch app recorded this session, or Health already has a walk or run covering most of it
    /// (from the Watch app, Apple's Workout app or anything else), so saving it would count it twice.
    private func alreadyInHealth(_ s: HealthSession, overlapCounts: Bool = true) async throws -> Bool {
        if s.watchRecorded == true { return true }
        let window = HKQuery.predicateForSamples(withStart: s.start.addingTimeInterval(-3600), end: s.end.addingTimeInterval(3600))
        let kinds = NSCompoundPredicate(orPredicateWithSubpredicates: [
            HKQuery.predicateForWorkouts(with: .walking), HKQuery.predicateForWorkouts(with: .running)])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(NSCompoundPredicate(andPredicateWithSubpredicates: [window, kinds]))],
            sortDescriptors: [])
        let session = DateInterval(start: s.start, end: max(s.end, s.start))
        for w in try await descriptor.result(for: store) {
            if w.metadata?[HKMetadataKeyExternalUUID] as? String == s.id.uuidString { return true }
            if overlapCounts, HealthDedup.isDuplicate(session: session, existing: DateInterval(start: w.startDate, end: w.endDate)) { return true }
        }
        return false
    }

    /// Throws if the workout isn't saved. False if it is, but its route isn't.
    private func save(_ s: HealthSession) async throws -> Bool {
        let outdoor = s.outdoor == true
        let config = HKWorkoutConfiguration()
        config.activityType = s.isRun ? .running : .walking
        config.locationType = outdoor ? .outdoor : .indoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        try await builder.beginCollection(at: s.start)

        var samples: [HKSample] = []
        let meters = HKUnit.meter()
        for (a, b, d) in s.distanceIntervals {
            samples.append(HKQuantitySample(type: HKQuantityType(.distanceWalkingRunning),
                                            quantity: HKQuantity(unit: meters, doubleValue: d), start: a, end: b))
        }
        for (a, b, k) in s.energyIntervals {
            samples.append(HKQuantitySample(type: HKQuantityType(.activeEnergyBurned),
                                            quantity: HKQuantity(unit: .kilocalorie(), doubleValue: k), start: a, end: b))
        }
        let steps = s.stepIntervals
        if !steps.isEmpty {
            for (a, b, n) in steps {
                samples.append(HKQuantitySample(type: HKQuantityType(.stepCount),
                                                quantity: HKQuantity(unit: .count(), doubleValue: n), start: a, end: b))
            }
        } else if s.steps > 0 {
            samples.append(HKQuantitySample(type: HKQuantityType(.stepCount),
                                            quantity: HKQuantity(unit: .count(), doubleValue: Double(s.steps)), start: s.start, end: s.end))
        }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        for p in s.heartRate {
            samples.append(HKQuantitySample(type: HKQuantityType(.heartRate),
                                            quantity: HKQuantity(unit: bpm, doubleValue: p.value), start: p.t, end: p.t))
        }
        if !samples.isEmpty { try await builder.addSamples(samples) }

        let laps = s.laps.filter { $0.end > $0.start }.map {
            HKWorkoutEvent(type: .segment, dateInterval: DateInterval(start: $0.start, end: $0.end), metadata: nil)
        }
        if !laps.isEmpty { try await builder.addWorkoutEvents(laps) }
        var metadata: [String: Any] = [HKMetadataKeyIndoorWorkout: !outdoor,
                                       HKMetadataKeyExternalUUID: s.id.uuidString,
                                       "WalkingPadWorkout": s.name]
        if let up = s.ascentM, up > 0 { metadata[HKMetadataKeyElevationAscended] = HKQuantity(unit: meters, doubleValue: up) }
        try await builder.addMetadata(metadata)
        try await builder.endCollection(at: s.end)
        // Nil without an error means it isn't there (seen with the iPhone locked). It's tried again later, and
        // `alreadyInHealth` finds it by its id if it did get in.
        guard let workout = try await builder.finishWorkout() else { throw NotSaved() }
        guard outdoor, let route = s.route else { return true }
        return await addRoute(route, to: workout)
    }

    /// Never throws: the workout is already in Apple Health by now, and trying it all again would save it twice.
    private func addRoute(_ route: [GeoPoint], to workout: HKWorkout) async -> Bool {
        // Apple asks for nothing less accurate than 50 m.
        let places = route.filter { (0...50).contains($0.hAcc) }.map {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon), altitude: $0.alt,
                       horizontalAccuracy: $0.hAcc, verticalAccuracy: $0.vAcc, timestamp: $0.t)
        }
        guard !places.isEmpty else { return false }
        let builder = HKWorkoutRouteBuilder(healthStore: store, device: .local())
        do {
            for i in stride(from: 0, to: places.count, by: 500) {
                try await builder.insertRouteData(Array(places[i..<min(i + 500, places.count)]))
            }
            _ = try await builder.finishRoute(with: workout, metadata: nil)
            return true
        } catch {
            builder.discard()
            return false
        }
    }

    struct NotSaved: LocalizedError { var errorDescription: String? { "Apple Health didn't take it (is the iPhone locked?)" } }
}
