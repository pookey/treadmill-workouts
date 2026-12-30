import Foundation
import HealthKit

/// The iPhone's own workout session (iOS 26), for a workout run here, on the pad or outside, without the Watch.
///
/// It tells iOS a workout is going on, so the app is opened again if it crashes with the belt running (see
/// `AppDelegate`). It records nothing: there's no workout builder or data source, and `HealthImporter`
/// saves the workout's own data as always, so nothing is counted twice. With the Watch in the workout, its
/// session does this job, so this one is ended.
@MainActor
final class PhoneWorkoutSession: NSObject {
    static let shared = PhoneWorkoutSession()

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?

    func start(run: Bool, outdoor: Bool = false) {
        guard #available(iOS 26.0, *), session == nil, HKHealthStore.isHealthDataAvailable() else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = run ? .running : .walking
        config.locationType = outdoor ? .outdoor : .indoor
        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: config)
            s.delegate = self
            session = s
            s.startActivity(with: Date())
        } catch {
            NSLog("No iPhone workout session: %@", error.localizedDescription)
        }
    }

    /// Keeps step with the belt.
    func follow(_ state: String?) {
        guard let s = session else { return }
        if state == "paused", s.state == .running { s.pause() }
        if state == "running", s.state == .paused { s.resume() }
    }

    func end() {
        session?.end()
        session = nil
    }

    /// iOS opened the app again after a crash mid-workout. The recording up to then is saved by itself
    /// (`SessionJournal`) and the workout isn't carried on, so end the session it left behind.
    func endRecovered() async {
        guard #available(iOS 26.0, *) else { return }
        do { try await store.recoverActiveWorkoutSession()?.end() } catch {
            NSLog("No workout session to recover: %@", error.localizedDescription)
        }
    }
}

extension PhoneWorkoutSession: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) {
        guard to == .ended else { return }
        Task { @MainActor in if self.session === s { self.session = nil } }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {
        NSLog("iPhone workout session failed: %@", error.localizedDescription)
        Task { @MainActor in if self.session === s { self.session = nil } }
    }
}
