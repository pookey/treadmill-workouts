import Foundation
import HealthKit
import Network
import PadKit
import WatchConnectivity

/// This app's live link to the Apple Watch app and the Mac app.
///
/// Watch side: the Watch mirrors its HKWorkoutSession to this app (watchOS 10 / iOS 17), which launches this
/// app in the background if needed. Mac side: the Mac app advertises a Bonjour service on the local network.
/// When this app runs a workout it talks to both directly; when the Mac runs one, this app relays between
/// the Mac and the Watch, and shows a mirror of it. Starting a pad workout (here or on the Mac) opens the
/// Watch app on a matching workout (`startWatchApp`) if it isn't running one.
///
/// Outside a Watch workout, WatchConnectivity carries the workout list, the Watch's choice of workout,
/// and Start/Pause/End from the Watch. During one, the mirrored session carries everything.
@MainActor
final class LiveRelay: NSObject, ObservableObject, SessionLink {
    static let shared = LiveRelay()

    @Published private(set) var macName: String? { didSet { if macName != oldValue { onPeerChange?() } } }
    @Published private(set) var watchLinked = false
    private var lastLibrary: [Workout] = []
    /// The Watch app is open and reachable over WatchConnectivity.
    @Published private(set) var watchReachable = false
    @Published private(set) var lastHeartRate: Int?

    // SessionLink
    let deviceName = "iPhone"
    var peerName: String? { macName }
    var onMessage: ((LiveMessage) -> Void)?
    var onPeerChange: (() -> Void)?
    /// From this app's own workout: to the Mac (for its mirror) and to the Watch.
    func send(_ m: LiveMessage) {
        sendToMac(m)
        guard m.forWatch else { return }
        if case let .workoutStarted(_, _, run) = m { startWatchIfNeeded(run: run) }
        sendToWatch(m)
    }

    private let store = HKHealthStore()
    private var mirrored: HKWorkoutSession?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var buffer = Data()
    /// Messages for the Watch that arrived before its session was mirrored here.
    private var pendingForWatch: [LiveMessage] = []

    private override init() {
        super.init()
        // Must be set as early as possible: the system only waits a few seconds after launching us.
        store.workoutSessionMirroringStartHandler = { [weak self] session in
            Task { @MainActor in self?.adopt(session) }
        }
        browse()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    /// The workout list for the Watch, also left in the application context for when the Watch app opens later.
    func publishLibrary(_ workouts: [Workout]) {
        lastLibrary = workouts
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let d = try? LiveMessage.library(workouts).encoded() else { return }
        try? WCSession.default.updateApplicationContext(["library": d])
    }

    // MARK: Watch (mirrored workout session)

    private func adopt(_ session: HKWorkoutSession) {
        mirrored = session
        session.delegate = self
        watchLinked = true
        if connection == nil { browse() }
        let pending = pendingForWatch
        pendingForWatch = []
        pending.forEach(sendToWatch)
    }

    private func sendToWatch(_ m: LiveMessage) {
        guard let data = try? m.encoded() else { return }
        if let s = mirrored {
            s.sendToRemoteWorkoutSession(data: data) { _, _ in }
            return
        }
        if WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable {
            WCSession.default.sendMessageData(data, replyHandler: nil, errorHandler: nil)
        }
        // Keep only what's still useful once the Watch's workout shows up.
        if case .workoutStarted = m { pendingForWatch = [m] }
        if case .workoutEnded = m { pendingForWatch = [] }
    }

    /// The Mac started a pad workout: open the Watch app on a matching workout if it isn't running one.
    private func startWatchIfNeeded(run: Bool) {
        guard mirrored == nil else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = run ? .running : .walking
        config.locationType = .indoor
        store.startWatchApp(with: config) { _, _ in }
    }

    private func fromWatch(_ data: [Data]) {
        for d in data {
            guard let m = try? LiveMessage.decode(d) else { continue }
            if case let .heartRate(bpm, _) = m { lastHeartRate = bpm }
            onMessage?(m)
            switch m {
            case .hello, .chooseWorkout: break  // for this iPhone only
            default: sendToMac(m)  // heart rate, Watch state, and commands for a workout the Mac runs
            }
        }
    }

    // MARK: Mac (Bonjour over the local network)

    private(set) var pairedName: String?

    func pairingChanged() {
        connection?.cancel()
        connection = nil
        macName = nil
        browse()
    }

    /// Looks for the paired Mac. Not paired, there's nothing to look for.
    private func browse() {
        browser?.cancel()
        browser = nil
        let pair = PairKey.load()
        pairedName = pair.map { $0.peer.isEmpty ? "Mac" : $0.peer }
        guard let pair else { return }
        let b = NWBrowser(for: .bonjour(type: LiveLink.bonjourType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self, self.connection == nil else { return }
                // The paired Mac by name; with another name, whichever can prove it has the key.
                let named = results.first { if case let .service(n, _, _, _) = $0.endpoint { n == pair.peer } else { false } }
                guard let r = named ?? results.randomElement() else { return }
                self.connect(r.endpoint, key: pair.key)
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(5))
                    self?.browse()
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    private func connect(_ endpoint: NWEndpoint, key: Data) {
        let c = NWConnection(to: endpoint, using: PairKey.parameters(key))
        connection = c
        buffer = Data()
        c.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                switch state {
                case .ready:
                    if case let .service(name, _, _, _) = endpoint { self.macName = name } else { self.macName = "Mac" }
                case .failed, .cancelled:
                    self.connection = nil
                    self.macName = nil
                    try? await Task.sleep(for: .seconds(3))
                    if self.connection == nil { self.browse() }
                case .waiting(.tls): c.cancel()  // not our Mac, or it's been paired again
                default: break
                }
            }
        }
        c.start(queue: .main)
        receive(c)
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                if let data, !data.isEmpty {
                    self.buffer += data
                    LiveLink.unframe(&self.buffer).forEach(self.fromMac)
                }
                if done || error != nil { c.cancel() } else { self.receive(c) }
            }
        }
    }

    private func fromMac(_ m: LiveMessage) {
        onMessage?(m)
        guard m.forWatch else { return }
        if case let .workoutStarted(_, _, run) = m { startWatchIfNeeded(run: run) }
        sendToWatch(m)
    }

    private func sendToMac(_ m: LiveMessage) {
        guard let c = connection, let d = try? LiveLink.frame(m) else { return }
        c.send(content: d, completion: .contentProcessed { _ in })
    }
}

extension LiveRelay: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) {
        guard to == .ended || to == .stopped else { return }
        Task { @MainActor in
            if self.mirrored === s, to == .ended { self.mirrored = nil; self.watchLinked = false }
        }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {}

    nonisolated func workoutSession(_ s: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in self.fromWatch(data) }
    }

    nonisolated func workoutSession(_ s: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        Task { @MainActor in
            if self.mirrored === s { self.mirrored = nil; self.watchLinked = false }
        }
    }
}

extension LiveRelay: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.watchReachable = reachable
            self.publishLibrary(self.lastLibrary)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.watchReachable = reachable }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        Task { @MainActor in self.fromWatch([messageData]) }
    }

    /// The reply tells the Watch its button press arrived.
    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data, replyHandler: @escaping (Data) -> Void) {
        replyHandler(Data([1]))
        Task { @MainActor in self.fromWatch([messageData]) }
    }
}
