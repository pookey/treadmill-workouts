import Foundation
import Network
import PadKit

/// The Mac end of the live link to the Apple Watch (through the iPhone app, over the local network).
///
/// Advertises a Bonjour service; the iPhone app connects to it and relays messages to and from the Watch.
/// Gives the Watch's heart rate to the heart-rate monitor and tells the Watch when pad workouts start and end.
@MainActor
final class WatchLink: ObservableObject {
    @Published private(set) var phoneConnected = false
    /// The Watch reported a running workout in the last 15 s.
    @Published private(set) var watchWorkoutRunning = false
    /// The session id the Watch says its workout belongs to.
    private(set) var watchSessionID: UUID?
    private var watchSeen = Date.distantPast

    var onHeartRate: ((Int) -> Void)?

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var buffers: [ObjectIdentifier: Data] = [:]
    /// Replayed to a phone that connects mid-workout.
    private var currentStart: LiveMessage?

    init() {
        startListening()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.watchWorkoutRunning, Date().timeIntervalSince(self.watchSeen) > 15 { self.watchWorkoutRunning = false }
            }
        }
    }

    /// True if the Watch is recording a workout for this session (so it will be in Health already).
    func watchRecording(_ sessionID: UUID) -> Bool {
        watchWorkoutRunning && (watchSessionID == nil || watchSessionID == sessionID)
    }

    // MARK: Sending

    func workoutStarted(sessionID: UUID, name: String, run: Bool) {
        let m = LiveMessage.workoutStarted(sessionID: sessionID, name: name, run: run)
        currentStart = m
        send(m)
    }

    func pad(_ s: LiveMessage.PadSample) { send(.pad(s)) }

    func workoutEnded(sessionID: UUID) {
        currentStart = nil
        send(.workoutEnded(sessionID: sessionID))
    }

    private func send(_ m: LiveMessage) {
        guard let data = try? LiveLink.frame(m) else { return }
        for c in connections.values { c.send(content: data, completion: .contentProcessed { _ in }) }
    }

    // MARK: Network

    private func startListening() {
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = false
            let l = try NWListener(using: params)
            l.service = NWListener.Service(name: Host.current().localizedName ?? "Walking Pad", type: LiveLink.bonjourType)
            l.newConnectionHandler = { [weak self] c in
                Task { @MainActor in self?.accept(c) }
            }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    Task { @MainActor in
                        self?.listener?.cancel()
                        self?.listener = nil
                        try? await Task.sleep(for: .seconds(5))
                        self?.startListening()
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
                    if let m = self.currentStart, let d = try? LiveLink.frame(m) {
                        c.send(content: d, completion: .contentProcessed { _ in })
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
        switch m {
        case let .heartRate(bpm, _):
            onHeartRate?(bpm)
        case let .watchWorkout(running, sessionID):
            watchWorkoutRunning = running
            watchSessionID = sessionID
            watchSeen = Date()
        default:
            break
        }
    }
}
