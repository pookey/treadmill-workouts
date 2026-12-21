import Foundation
import HealthKit
import PadKit
import WatchKit

/// Runs a pad workout as a real Apple Watch workout (HKWorkoutSession), so it lands in Apple Health with
/// full Activity ring credit. Mirrors the session to the iPhone app, which relays heart rate to the Mac
/// app and the pad's speed and distance back here.
///
/// Distance comes from the pad, not the Watch: the Watch's own indoor estimate is switched off, and the
/// pad's distance is added to the workout as it arrives. Heart rate and active calories are the Watch's.
@MainActor
final class WorkoutManager: NSObject, ObservableObject {
    static let shared = WorkoutManager()

    @Published private(set) var running = false
    @Published private(set) var paused = false
    @Published private(set) var heartRate: Int?
    @Published private(set) var activeKcal: Double = 0
    @Published private(set) var started: Date?
    @Published private(set) var padSpeedKmh: Double?
    @Published private(set) var padDistanceM: Double = 0
    @Published private(set) var workoutName: String?
    @Published private(set) var phoneLinked = false
    @Published var message = ""

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    /// The Mac's session id, once the Mac has told us; saved on the workout so the iPhone importer skips the Mac's copy.
    private var macSessionID: UUID?
    private var lastPadDistance: (at: Date, m: Double)?
    private var heartbeat: Timer?

    private var shareTypes: Set<HKSampleType> {
        [HKObjectType.workoutType(), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.activeEnergyBurned),
         HKQuantityType(.heartRate)]
    }
    private var readTypes: Set<HKObjectType> {
        [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned), HKObjectType.workoutType()]
    }

    func requestAuthorization() async {
        try? await store.requestAuthorization(toShare: shareTypes, read: readTypes)
    }

    // MARK: Start / stop

    func start(run: Bool) async {
        guard session == nil else { return }
        await requestAuthorization()
        let config = HKWorkoutConfiguration()
        config.activityType = run ? .running : .walking
        config.locationType = .indoor
        await start(config)
    }

    /// Also called when the iPhone app opens us for a pad workout the Mac started.
    func start(_ config: HKWorkoutConfiguration) async {
        guard session == nil else { return }
        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: config)
            let b = s.associatedWorkoutBuilder()
            let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
            source.disableCollection(for: HKQuantityType(.distanceWalkingRunning))  // the pad's distance is used instead
            b.dataSource = source
            s.delegate = self
            b.delegate = self
            session = s
            builder = b
            lastPadDistance = nil
            padDistanceM = 0
            activeKcal = 0
            heartRate = nil
            let now = Date()
            s.startActivity(with: now)
            try await b.beginCollection(at: now)
            started = now
            running = true
            message = ""
            startHeartbeat()
            do {
                try await s.startMirroringToCompanionDevice()
            } catch {
                message = "iPhone not reachable: no heart rate for the Mac."
            }
        } catch {
            message = "Couldn't start: \(error.localizedDescription)"
            session = nil
            builder = nil
        }
    }

    func togglePause() {
        guard let s = session else { return }
        if paused { s.resume() } else { s.pause() }
    }

    func end() {
        guard let s = session, s.state != .ended, s.state != .stopped else { return }
        send(.watchWorkout(running: false, sessionID: macSessionID))
        s.stopActivity(with: Date())
    }

    private func finish(_ s: HKWorkoutSession, at date: Date) async {
        guard let b = builder else { return }
        heartbeat?.invalidate()
        do {
            var meta: [String: Any] = [HKMetadataKeyIndoorWorkout: true]
            if let id = macSessionID { meta[HKMetadataKeyExternalUUID] = id.uuidString }
            if let n = workoutName { meta["WalkingPadWorkout"] = n }
            try await b.addMetadata(meta)
            try await b.endCollection(at: date)
            _ = try await b.finishWorkout()
            message = "Saved to Apple Health."
        } catch {
            message = "Couldn't save: \(error.localizedDescription)"
        }
        s.end()
    }

    private func reset() {
        session = nil
        builder = nil
        running = false
        paused = false
        started = nil
        padSpeedKmh = nil
        workoutName = nil
        macSessionID = nil
        phoneLinked = false
    }

    // MARK: Link to the iPhone (and through it, the Mac)

    private func startHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.running else { return }
                self.send(.watchWorkout(running: true, sessionID: self.macSessionID))
            }
        }
    }

    private func send(_ m: LiveMessage) {
        guard let s = session, let d = try? m.encoded() else { return }
        s.sendToRemoteWorkoutSession(data: d) { [weak self] ok, _ in
            Task { @MainActor in self?.phoneLinked = ok }
        }
    }

    private func received(_ data: [Data]) {
        for d in data {
            guard let m = try? LiveMessage.decode(d) else { continue }
            phoneLinked = true
            switch m {
            case let .workoutStarted(id, name, _):
                macSessionID = id
                workoutName = name
                lastPadDistance = nil
                send(.watchWorkout(running: true, sessionID: id))
            case let .pad(p):
                if macSessionID == nil { macSessionID = p.sessionID }
                guard p.sessionID == macSessionID else { continue }
                padSpeedKmh = p.speedKmh
                addPadDistance(p)
            case let .workoutEnded(id):
                if id == macSessionID { end() }
            default:
                break
            }
        }
    }

    /// Adds the pad distance gained since the last sample (batched to about every 10 s).
    private func addPadDistance(_ p: LiveMessage.PadSample) {
        guard let b = builder, let started, p.at > started else { return }
        guard let last = lastPadDistance else {
            lastPadDistance = (p.at, p.distanceM)
            padDistanceM = max(padDistanceM, p.distanceM)
            return
        }
        padDistanceM = max(padDistanceM, p.distanceM)
        let gained = p.distanceM - last.m
        guard p.at.timeIntervalSince(last.at) >= 10 || gained < 0 else { return }
        lastPadDistance = (p.at, p.distanceM)
        guard gained > 0 else { return }
        let sample = HKQuantitySample(type: HKQuantityType(.distanceWalkingRunning),
                                      quantity: HKQuantity(unit: .meter(), doubleValue: gained),
                                      start: last.at, end: p.at)
        b.add([sample]) { _, _ in }
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            self.paused = to == .paused
            switch to {
            case .stopped: await self.finish(s, at: date)
            case .ended: self.reset()
            default: break
            }
        }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in self.message = error.localizedDescription }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in self.received(data) }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        Task { @MainActor in self.phoneLinked = false }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ b: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ b: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        let hr = b.statistics(for: HKQuantityType(.heartRate))?.mostRecentQuantity()?.doubleValue(for: bpmUnit)
        let kcal = b.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        let hrChanged = types.contains(HKQuantityType(.heartRate))
        Task { @MainActor in
            if let kcal { self.activeKcal = kcal }
            if let hr, hrChanged {
                self.heartRate = Int(hr.rounded())
                self.send(.heartRate(bpm: Int(hr.rounded()), at: Date()))
            }
        }
    }
}
