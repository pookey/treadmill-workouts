import CoreBluetooth
import Foundation
import PadKit

/// CoreBluetooth client for the KingSmith R3. A port of `kingsmith_r3/client.py`.
///
/// Safety notes carried over from the Python client:
/// - The pad has no watchdog: if the app dies with the belt running, the belt keeps running.
/// - STOP is refused while the belt moves, so `stop()` pauses first.
/// - A START can't be cancelled during its 3-2-1 countdown; `pause()` waits for the belt to move, then pauses.
/// - The pad sometimes ignores notification subscriptions, so telemetry is checked and resubscribed.
@MainActor
final class PadClient: NSObject, ObservableObject {
    enum Status: String {
        case bluetoothOff = "Bluetooth off", searching = "searching", connecting = "connecting", connected = "connected"
        case released = "in use on another device"
    }

    @Published private(set) var status: Status = .bluetoothOff
    @Published private(set) var data = TreadmillData()
    @Published private(set) var maxSpeedKmh: Double = 12.0
    @Published private(set) var minSpeedKmh: Double = 1.0
    @Published private(set) var trainingState: UInt8?
    @Published var lastError: String?

    var onData: ((TreadmillData) -> Void)?
    var onDisconnect: (() -> Void)?
    private(set) var dataTime = Date.distantPast

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var chars: [String: CBCharacteristic] = [:]
    private var cpWaiters: [UInt8: CheckedContinuation<R3.ControlResponse?, Never>] = [:]
    private var suppWaiter: (match: (R3.SuppFrame) -> Bool, cont: CheckedContinuation<R3.SuppFrame?, Never>)?
    private var startSentAt: Date?
    private var subscribeAttempt = 0
    /// Let go of the pad for another device (it only takes one Bluetooth connection).
    private(set) var held = false
    private var heldUntil: Date?

    var connected: Bool { status == .connected }

    /// A pretend pad, for simulators (no Bluetooth) and for trying the apps without the real one:
    /// always on in the iOS/watchOS Simulator, or set WALKINGPAD_SIMULATE=1 (or the user default
    /// simulatePad) for the Mac app. Counts down 3-2-1, follows speed commands, and adds up distance,
    /// steps and kcal as if someone walks on it.
    static var simulated: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return ProcessInfo.processInfo.environment["WALKINGPAD_SIMULATE"] == "1" || UserDefaults.standard.bool(forKey: "simulatePad")
        #endif
    }
    let simulated = PadClient.simulated
    private var simTimer: Timer?
    private var simDistance = 0.0
    private var simSteps = 0.0
    private var simKcal = 0.0

    override init() {
        super.init()
        if simulated {
            status = .connected
            simTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.simTick() }
            }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    private func simTick() {
        guard !held else { return }
        var d = data
        if d.moving {
            simDistance += d.speedKmh / 3.6
            simSteps += d.speedKmh < 7 ? 1.4 + d.speedKmh * 0.06 : 2.4 + (d.speedKmh - 7) * 0.04
            simKcal += d.speedKmh * 0.018
            d.elapsedS += 1
        }
        d.distanceM = Int(simDistance)
        d.steps = Int(simSteps)
        d.kcal = Int(simKcal)
        data = d
        dataTime = Date()
        onData?(d)
    }

    private func uuid(_ s: String) -> CBUUID { CBUUID(string: s) }
    private func key(_ c: CBUUID) -> String { c.uuidString.uppercased() }

    /// Disconnect and stop looking for the pad, so another device can use it. With `seconds`, look again
    /// after that long unless `release(false)` or another `release(true)` comes first.
    func release(_ on: Bool, for seconds: Double? = nil) {
        if simulated {
            held = on
            if on { data.speedKmh = 0 }
            status = on ? .released : .connected
            return
        }
        if on {
            held = true
            let until = seconds.map { Date().addingTimeInterval($0) }
            heldUntil = until
            central.stopScan()
            if let p = peripheral { central.cancelPeripheralConnection(p) }
            if peripheral == nil { status = .released }
            if let seconds {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.1) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.held, let u = self.heldUntil, u == until, Date() >= u else { return }
                        self.release(false)
                    }
                }
            }
        } else if held {
            held = false
            heldUntil = nil
            if central.state == .poweredOn { scan() } else { status = .bluetoothOff }
        }
    }

    /// Look for the pad again now (after opening a workout), instead of waiting for the next retry.
    func lookNow() {
        guard !simulated, !held, !connected, peripheral == nil, central.state == .poweredOn else { return }
        central.stopScan()
        scan()
    }

    private func scan() {
        guard !held else { status = .released; return }
        guard central.state == .poweredOn, peripheral == nil || status != .connected else { return }
        status = .searching
        // Prefer a pad macOS already knows about, otherwise scan by name.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    // MARK: - Control

    var starting: Bool {
        if data.moving { return false }
        if let t = trainingState, t == R3.trainingCountdown || t == R3.trainingRunning { return true }
        if let s = startSentAt, Date().timeIntervalSince(s) < 8 { return true }
        return false
    }

    private func write(_ d: Data, to c: String, withResponse: Bool = true) {
        guard let p = peripheral, let ch = chars[c] else { return }
        let type: CBCharacteristicWriteType = withResponse && ch.properties.contains(.write) ? .withResponse : .withoutResponse
        p.writeValue(d, for: ch, type: type)
    }

    private func controlPoint(_ payload: Data, timeout: Double = 3) async -> R3.ControlResponse? {
        let op = payload.first ?? 0
        return await withCheckedContinuation { cont in
            cpWaiters[op]?.resume(returning: nil)
            cpWaiters[op] = cont
            write(payload, to: key(uuid(R3.controlPoint)))
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated {
                    if let c = self?.cpWaiters.removeValue(forKey: op) { c.resume(returning: nil) }
                }
            }
        }
    }

    func waitFor(_ timeout: Double, _ pred: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if pred() { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return pred()
    }

    struct PadError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Request control, then send. A missing reply is tolerated when `verify` shows the effect in live data.
    @discardableResult
    private func control(_ payload: Data, verify: (() -> Bool)? = nil, verifyTimeout: Double = 6) async throws -> R3.ControlResponse? {
        guard connected else { throw PadError(message: "pad not connected") }
        _ = await controlPoint(R3.cmdRequestControl())
        guard let r = await controlPoint(payload) else {
            if let verify, await waitFor(verifyTimeout, verify) { return nil }
            throw PadError(message: String(format: "no response to command 0x%02x", payload.first ?? 0))
        }
        if !r.ok { throw PadError(message: String(format: "command 0x%02x refused (result %d)", r.request, r.result)) }
        return r
    }

    /// Start or resume; returns once the belt moves (~5 s including the countdown).
    func start() async throws {
        startSentAt = Date()
        if simulated {
            guard connected else { throw PadError(message: "pad not connected") }
            trainingState = R3.trainingCountdown
            try? await Task.sleep(for: .seconds(3.5))
            trainingState = R3.trainingRunning
            data.speedKmh = max(minSpeedKmh, 2.0)
            return
        }
        try await control(R3.cmdStart(), verify: { self.data.moving }, verifyTimeout: 20)
        if !(await waitFor(20) { self.data.moving }) { throw PadError(message: "belt did not start") }
    }

    /// Set the target speed, clamped to the pad's limits. Never starts the belt.
    @discardableResult
    func setSpeed(_ kmh: Double) async throws -> Double {
        let v = (min(max(kmh, minSpeedKmh), maxSpeedKmh) * 10).rounded() / 10
        guard data.moving else { return v }
        if simulated { data.speedKmh = v; return v }
        try await control(R3.cmdSetSpeed(v), verify: { abs(self.data.speedKmh - v) < 0.05 })
        return v
    }

    /// Pause: the safe way to halt the belt.
    func pause() async throws {
        if simulated {
            if starting { _ = await waitFor(8) { self.data.moving } }
            data.speedKmh = 0
            trainingState = nil
            return
        }
        do {
            try await control(R3.cmdPause(), verify: { !self.data.moving }, verifyTimeout: 15)
        } catch {
            if data.moving { throw error }
            if !starting { return }  // already at rest: nothing to pause
            // Refused during the 3-2-1 countdown: wait for the belt to move, then pause.
            if !(await waitFor(8) { self.data.moving }) { return }
            try await control(R3.cmdPause(), verify: { !self.data.moving }, verifyTimeout: 15)
        }
        _ = await waitFor(15) { !self.data.moving }
    }

    /// End the pad's session (pauses first). Counters reset.
    func stop() async throws {
        try await pause()
        if simulated {
            simDistance = 0; simSteps = 0; simKcal = 0
            data = TreadmillData()
            return
        }
        try await control(R3.cmdStop(), verify: { self.data.elapsedS == 0 && !self.data.moving })
    }

    // MARK: - Supplement (speed limit)

    private func supplement(_ frame: Data, match: @escaping (R3.SuppFrame) -> Bool) async -> R3.SuppFrame? {
        await withCheckedContinuation { cont in
            suppWaiter?.cont.resume(returning: nil)
            suppWaiter = (match, cont)
            write(frame, to: R3.supplementWrite)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated {
                    if let w = self?.suppWaiter { self?.suppWaiter = nil; w.cont.resume(returning: nil) }
                }
            }
        }
    }

    /// Handshake and read the speed limit (6.0 km/h with the handle down, 12.0 with it up).
    func refreshLimits() async {
        guard !simulated, chars[R3.supplementWrite] != nil else { return }
        _ = await supplement(R3.cmdHandshake()) { $0.cmd == 0x71 && $0.flags == 0x80 }
        if let f = await supplement(R3.getProperties, match: { $0.cmd == 0x72 && $0.flags == 0x80 }),
           let v = R3.parseProperties(f.payload)[R3.propMaxLimitSpeed], v > 0 {
            maxSpeedKmh = min(Double(v) / 10, maxSpeedKmh)
        }
    }

    // MARK: - Subscriptions

    private func subscribe() {
        guard let p = peripheral else { return }
        subscribeAttempt += 1
        for c in [R3.treadmillData, R3.trainingStatus, R3.controlPoint, R3.machineStatus].map({ key(uuid($0)) }) + [R3.supplementNotify] {
            if let ch = chars[c] {
                if subscribeAttempt > 1 { p.setNotifyValue(false, for: ch) }
                p.setNotifyValue(true, for: ch)
            }
        }
        let attempt = subscribeAttempt
        let subscribedAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.peripheral != nil, attempt == self.subscribeAttempt else { return }
                if self.dataTime >= subscribedAt {
                    self.connectionReady()
                } else if attempt < 4 {
                    self.subscribe()
                } else {
                    self.lastError = "The pad isn't sending data. Turn it off and on again."
                    self.central.cancelPeripheralConnection(self.peripheral!)
                }
            }
        }
    }

    private func connectionReady() {
        status = .connected
        lastError = nil
        if let ch = chars[key(uuid(R3.speedRange))] { peripheral?.readValue(for: ch) }
        Task { await refreshLimits() }
    }
}

// MARK: - CoreBluetooth delegates

extension PadClient: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        MainActor.assumeIsolated {
            if c.state == .poweredOn { scan() } else { status = .bluetoothOff }
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData adv: [String: Any], rssi: NSNumber) {
        MainActor.assumeIsolated {
            let name = (adv[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
            guard name.hasPrefix(R3.namePrefix), peripheral == nil, !held else { return }
            c.stopScan()
            peripheral = p
            p.delegate = self
            status = .connecting
            c.connect(p)
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            subscribeAttempt = 0
            p.discoverServices([uuid(R3.ftmsService), uuid(R3.supplementService)])
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { lost(error) }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { lost(error) }
    }

    private func lost(_ error: Error?) {
        let wasConnected = status == .connected
        peripheral = nil
        chars = [:]
        for (_, c) in cpWaiters { c.resume(returning: nil) }
        cpWaiters = [:]
        if let w = suppWaiter { suppWaiter = nil; w.cont.resume(returning: nil) }
        data = TreadmillData()
        status = held ? .released : .searching
        if wasConnected { onDisconnect?() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.scan() }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for ch in s.characteristics ?? [] { chars[key(ch.uuid)] = ch }
            let needed = [R3.treadmillData, R3.controlPoint].map { key(uuid($0)) }
            let allDone = (p.services ?? []).allSatisfy { $0.characteristics != nil }
            if allDone, needed.allSatisfy({ chars[$0] != nil }), subscribeAttempt == 0 { subscribe() }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let v = ch.value else { return }
            switch key(ch.uuid) {
            case key(uuid(R3.treadmillData)):
                guard let td = TreadmillData.parse(v) else { return }
                data = td
                dataTime = Date()
                if td.moving { startSentAt = nil }
                onData?(td)
            case key(uuid(R3.controlPoint)):
                if let r = R3.parseControlResponse(v), let c = cpWaiters.removeValue(forKey: r.request) { c.resume(returning: r) }
            case key(uuid(R3.trainingStatus)):
                trainingState = R3.parseTrainingState(v)
            case key(uuid(R3.speedRange)):
                let b = [UInt8](v)
                if b.count >= 4 {
                    minSpeedKmh = Double(Int(b[0]) | Int(b[1]) << 8) / 100
                    maxSpeedKmh = min(maxSpeedKmh, Double(Int(b[2]) | Int(b[3]) << 8) / 100)
                }
            case R3.supplementNotify:
                if let f = R3.parseSuppFrame(v), let w = suppWaiter, w.match(f) {
                    suppWaiter = nil
                    w.cont.resume(returning: f)
                }
            default: break
            }
        }
    }
}
