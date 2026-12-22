import Foundation
import HealthKit
import Network
import PadKit
import UIKit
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
    /// Said on the workout screen when the Watch hasn't joined the workout it was opened for.
    @Published var watchNote: String?

    // SessionLink
    let deviceName = "iPhone"
    var peerName: String? { macName }
    var onMessage: ((LiveMessage) -> Void)?
    var onPeerChange: (() -> Void)?
    /// From this app's own workout: to the Mac (for its mirror) and to the Watch.
    func send(_ m: LiveMessage) {
        sendToMac(m)
        guard m.forWatch else { return }
        switch m {
        case .workoutStarted: runsHere = true
        case .workoutEnded: runsHere = false; PhoneWorkoutSession.shared.end()
        case let .status(s): PhoneWorkoutSession.shared.follow(s.state)
        default: break
        }
        toWatch(m)
    }

    private let store = HKHealthStore()
    private var mirrored: HKWorkoutSession?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var buffer = Data()
    /// What to tell the Watch once its session is mirrored here.
    private var handoff = WatchHandoff()
    private var opening: Task<Void, Never>?
    /// The workout under way is this iPhone's own, not the Mac's.
    private var runsHere = false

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
        watchNote = nil
        opening?.cancel()
        PhoneWorkoutSession.shared.end()  // the Watch's takes over
        if connection == nil { browse() }
        handoff.joined(at: Date()).forEach(sendToWatch)
        // After a crash mid-workout the Watch keeps asking to mirror its session, which opens this app again.
        if let model = AppDelegate.model, !model.localActive, let id = model.cutShort {
            model.cutShort = nil
            sendToWatch(.workoutEnded(sessionID: id))
            if UIApplication.shared.applicationState == .background { model.stopBeltAfterCrash() }  // in front, you decide
        }
    }

    /// From a pad workout, run here or on the Mac: opens the Watch app when it starts.
    private func toWatch(_ m: LiveMessage) {
        switch m {
        case let .workoutStarted(_, _, run) where mirrored == nil:
            let canOpen = !watchMissing
            handoff.workoutStarted(m, opening: canOpen)
            if canOpen { openWatchApp(run: run) } else if runsHere { PhoneWorkoutSession.shared.start(run: run) }
        case .workoutEnded:
            opening?.cancel()
            watchNote = nil
            if mirrored == nil { handoff.workoutEnded(m, at: Date()) }
        default: break
        }
        sendToWatch(m)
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
    }

    /// No Watch is paired with this iPhone, as far as it knows.
    private var watchMissing: Bool {
        !WCSession.isSupported() || (WCSession.default.activationState == .activated && !WCSession.default.isPaired)
    }

    /// A pad workout started: open the Watch app on a matching workout. The Watch can miss it (just put on,
    /// out of reach for a moment), so ask up to three times, and say so if it still hasn't joined.
    private func openWatchApp(run: Bool) {
        opening?.cancel()
        watchNote = nil
        opening = Task { [weak self] in
            for _ in 0..<3 {
                self?.askWatchToOpen(run: run)
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, self?.mirrored == nil else { return }
            }
            if self?.runsHere == true { PhoneWorkoutSession.shared.start(run: run) }
            self?.watchNote = "Your Apple Watch hasn't joined. If you're wearing it, open Walking Pad on it."
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { self?.watchNote = nil }
        }
    }

    private func askWatchToOpen(run: Bool) {
        let config = HKWorkoutConfiguration()
        config.activityType = run ? .running : .walking
        config.locationType = .indoor
        store.startWatchApp(with: config) { ok, error in
            if !ok { NSLog("Watch app didn't open: %@", error?.localizedDescription ?? "no reason given") }
        }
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
        toWatch(m)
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
