import Combine
import CoreLocation
import PadKit
import UIKit

/// The iPhone's GPS, for a run outside. It's on from the moment the run is opened, so there's a fix by the
/// time you start, until it's closed or saved. Its updates also keep the app awake with the screen locked,
/// for the cues and the Live Activity.
@MainActor
final class LocationSource: NSObject, ObservableObject {
    static let shared = LocationSource()

    /// What iOS lets us have. `reduced`: only roughly where you are, which is no good for a pace.
    enum Access { case asking, allowed, reduced, denied }
    @Published private(set) var access = Access.asking
    /// iOS's question is still on the screen.
    var asking: Bool { access == .asking && runner != nil }

    /// The screen's demo (see `AppModel`): readings are made up, and so is a heart rate.
    var demoHeartRate: ((Int) -> Void)?
    private var demo: Task<Void, Never>?
    static let isDemo: Bool = {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["WALKINGPAD_DEMO_OUTDOOR"] != nil
        #else
        false
        #endif
    }()

    /// Made at the first run outside, so the app has nothing to do with location until then.
    private var manager: CLLocationManager?
    private weak var runner: OutdoorRunner?
    private var watching: Set<AnyCancellable> = []
    private var askedForPrecise = false
    /// Runs while the app is in the background with a run that hasn't been started.
    private var idle: Task<Void, Never>?
    /// Called when a run was opened, put away and never started.
    var onGiveUp: (() -> Void)?

    /// Follows this run, or none.
    func follow(_ r: OutdoorRunner?) {
        stop()
        guard let r else { return }
        runner = r
        askedForPrecise = false
        if Self.isDemo { access = .allowed; startDemo(r); return }
        // Once it's over, there's a little time to say so and to save it, with the screen perhaps still locked.
        r.$state.filter { $0 == .done }.first().sink { [weak self, weak r] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20))
                if let self, let r, self.runner === r { self.stop() }
            }
        }.store(in: &watching)
        // Started from the Watch, perhaps, with the iPhone in a pocket and the GPS turned down.
        r.$state.filter { $0 == .starting }.first().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.wake() }
        }.store(in: &watching)
        let app = NotificationCenter.default
        app.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.rest() }
        }.store(in: &watching)
        app.publisher(for: UIApplication.willEnterForegroundNotification).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.wake(); self?.update() }
        }.store(in: &watching)

        let m = manager ?? CLLocationManager()
        manager = m
        m.desiredAccuracy = kCLLocationAccuracyBest  // the better one for navigation is meant for a phone on power
        m.distanceFilter = kCLDistanceFilterNone
        m.activityType = .fitness
        m.pausesLocationUpdatesAutomatically = false  // standing still in a recovery isn't the end of the run
        m.allowsBackgroundLocationUpdates = true
        m.delegate = self
        update()
    }

    /// Put away before the start: after a while, only roughly where you are, which hardly uses the battery but
    /// keeps the app awake for a Start on the Watch. iOS wouldn't let the GPS be turned on again from there,
    /// so when it gives up, the run is closed rather than left to be started without it.
    private func rest() {
        idle?.cancel()
        guard runner?.state == .ready else { return }
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15 * 60))
            guard !Task.isCancelled, let self, self.runner?.state == .ready else { return }
            self.manager?.desiredAccuracy = kCLLocationAccuracyKilometer
            try? await Task.sleep(for: .seconds(105 * 60))
            guard !Task.isCancelled, self.runner?.state == .ready else { return }
            self.onGiveUp?()
        }
    }

    private func wake() {
        idle?.cancel()
        idle = nil
        manager?.desiredAccuracy = kCLLocationAccuracyBest
    }

    private func stop() {
        demo?.cancel()
        demo = nil
        watching = []
        runner = nil
        idle?.cancel()
        idle = nil
        manager?.stopUpdatingLocation()
        manager?.delegate = nil
    }

    /// Asks iOS for what's missing, and starts the GPS when it may.
    private func update() {
        guard let m = manager, runner != nil else { return }
        switch m.authorizationStatus {
        case .notDetermined:
            access = .asking
            m.requestWhenInUseAuthorization()
        case .denied, .restricted:
            access = .denied
        default:
            access = m.accuracyAuthorization == .fullAccuracy ? .allowed : .reduced
            m.startUpdatingLocation()
            if access == .reduced, !askedForPrecise { askForPrecise() }
        }
    }

    /// For this run only; Settings is where to allow it for good.
    func askForPrecise() {
        askedForPrecise = true
        manager?.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "OutdoorRun") { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
    }

    private func take(_ found: [CLLocation]) {
        guard let r = runner else { return }
        // The first can be an old one that iOS still had.
        let fresh = found.filter { $0.horizontalAccuracy >= 0 && -$0.timestamp.timeIntervalSinceNow < 10 }
        guard let last = fresh.last else { return }
        r.add(fresh.map {
            GeoPoint(t: $0.timestamp, lat: $0.coordinate.latitude, lon: $0.coordinate.longitude, alt: $0.altitude,
                     hAcc: $0.horizontalAccuracy, vAcc: $0.verticalAccuracy)
        }, speedMps: last.speed >= 0 && last.speedAccuracy >= 0 ? last.speed : nil)
    }

    /// Laps of a circle in the middle of the ocean, at about the speed asked for.
    private func startDemo(_ r: OutdoorRunner) {
        demo = Task { [weak self, weak r] in
            let radius = 150.0, metresPerDegree = 111_195.0
            var gone = 0.0, bpm = 96.0, n = 0.0
            while !Task.isCancelled, let r {
                n += 1
                let kmh = r.state == .running ? (r.target ?? 9) * (1 + 0.03 * sin(n / 9)) : 0
                gone += kmh / 3.6
                bpm += ((kmh > 0 ? 95 + kmh * 6 : 92) - bpm) * 0.05
                let a = gone / radius
                r.add([GeoPoint(t: Date(), lat: radius * sin(a) / metresPerDegree, lon: radius * cos(a) / metresPerDegree,
                                alt: 10, hAcc: 4, vAcc: 5)], speedMps: kmh / 3.6)
                self?.demoHeartRate?(Int(bpm))
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

extension LocationSource: CLLocationManagerDelegate {
    // The manager calls back on the thread it was made on, which is the main one.
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated { update() }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations found: [CLLocation]) {
        MainActor.assumeIsolated { take(found) }
    }

    /// Without a fix yet, it keeps trying by itself. A refusal also comes as a change of authorisation.
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        NSLog("Location: %@", error.localizedDescription)
    }
}
