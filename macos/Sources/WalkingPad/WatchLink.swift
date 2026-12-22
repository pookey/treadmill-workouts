import Foundation
import Network
import PadKit

/// The Mac end of the live link to the iPhone app (and through it the Apple Watch), over the local network.
///
/// Advertises a Bonjour service; the paired iPhone app connects to it, encrypted with the key from pairing
/// (see `Pairing`). Not paired, it doesn't listen at all. Carries pad ownership, mirror status and
/// commands between the two apps, and the Watch's heart rate and workout state from the Watch.
@MainActor
final class WatchLink: ObservableObject, SessionLink {
    @Published private(set) var phoneConnected = false { didSet { if phoneConnected != oldValue { onPeerChange?() } } }
    /// The Watch reported a running workout in the last 15 s.
    @Published private(set) var watchWorkoutRunning = false
    /// The session id the Watch says its workout belongs to.
    private(set) var watchSessionID: UUID?
    private var watchSeen = Date.distantPast

    var onMessage: ((LiveMessage) -> Void)?
    var onPeerChange: (() -> Void)?
    let deviceName = Host.current().localizedName ?? "Mac"
    var peerName: String? { phoneConnected ? "iPhone" : nil }

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var buffers: [ObjectIdentifier: Data] = [:]
    /// Replayed to a phone that connects mid-workout.
    private var replay: [LiveMessage] = []

    private(set) var pairedName: String?

    func pairingChanged() {
        listener?.cancel()
        listener = nil
        for id in connections.keys { drop(id) }
        startListening()
    }

    init() {
        startListening()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.watchWorkoutRunning, Date().timeIntervalSince(self.watchSeen) > 15 { self.watchWorkoutRunning = false }
            }
        }
    }

    // MARK: Sending

    func send(_ m: LiveMessage) {
        switch m {
        case .controller(_, .some(_)): replay = [m]
        case .workoutStarted: replay.append(m)
        case .workoutEnded, .controller(_, .none): replay = []
        default: break
        }
        guard let data = try? LiveLink.frame(m) else { return }
        for c in connections.values { c.send(content: data, completion: .contentProcessed { _ in }) }
    }

    // MARK: Network

    private func startListening() {
        let pair = PairKey.load()
        pairedName = pair.map { $0.peer.isEmpty ? "iPhone" : $0.peer }
        guard let pair else { return }
        do {
            let params = PairKey.parameters(pair.key)
            params.includePeerToPeer = false
            let l = try NWListener(using: params)
            l.service = NWListener.Service(name: Host.current().localizedName ?? "Walking Pad", type: LiveLink.bonjourType)
            l.newConnectionHandler = { [weak self] c in
                Task { @MainActor in self?.accept(c) }
            }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    Task { @MainActor in
                        guard let self, self.listener === l else { return }
                        l.cancel()
                        self.listener = nil
                        try? await Task.sleep(for: .seconds(5))
                        if self.listener == nil { self.startListening() }
                    }
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            listener = nil
        }
    }

    private func accept(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        connections[id] = c
        buffers[id] = Data()
        c.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    self.phoneConnected = true
                    for m in self.replay {
                        if let d = try? LiveLink.frame(m) { c.send(content: d, completion: .contentProcessed { _ in }) }
                    }
                case .failed, .cancelled:
                    self.drop(id)
                default: break
                }
            }
        }
        c.start(queue: .main)
        receive(c)
    }

    private func drop(_ id: ObjectIdentifier) {
        connections[id]?.cancel()
        connections[id] = nil
        buffers[id] = nil
        phoneConnected = !connections.isEmpty
    }

    private func receive(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, !data.isEmpty {
                    var buf = (self.buffers[id] ?? Data()) + data
                    let messages = LiveLink.unframe(&buf)
                    self.buffers[id] = buf
                    messages.forEach(self.handle)
                }
                if done || error != nil { self.drop(id) } else { self.receive(c) }
            }
        }
    }

    private func handle(_ m: LiveMessage) {
        if case let .watchWorkout(running, sessionID) = m {
            watchWorkoutRunning = running
            watchSessionID = sessionID
            watchSeen = Date()
        }
        onMessage?(m)
    }
}
