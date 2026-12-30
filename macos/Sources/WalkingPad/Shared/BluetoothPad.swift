import CoreBluetooth
import Foundation
import PadKit

/// A treadmill to use instead of the R3. The id is this device's own name for it: the Mac and the iPhone
/// each choose theirs.
struct Treadmill: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    /// What it said last time, so workouts can be opened before it's connected.
    var range: SpeedRange?
}

/// The real treadmill over CoreBluetooth: finds it, connects, subscribes and keeps reconnecting.
/// An R3 is picked up by itself. Any other FTMS treadmill has to be chosen in Settings first, and then only
/// that one is used: in a gym, the nearest belt may have someone else on it.
/// The pad sometimes ignores notification subscriptions, so telemetry is checked and resubscribed.
@MainActor
final class BluetoothPad: NSObject, ObservableObject, PadTransport {
    weak var client: PadClient?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var chars: [String: CBCharacteristic] = [:]
    private var subscribeAttempt = 0
    private var dataSeen = Date.distantPast
    private var held = false
    private var ready = false
    /// Counts connections, so a check left over from the last one is ignored.
    private var connection = 0
    /// The pad we had, to connect to again without searching for it.
    private var known: CBPeripheral?
    /// The treadmill to use; nil for any R3.
    @Published private(set) var chosen: Treadmill?
    /// Treadmills in range, while Settings is looking for them.
    @Published private(set) var nearby: [Treadmill] = []
    private var browsing = false
    private static let chosenKey = "treadmill"

    /// The belt may be running with nobody in charge, so keep trying even on a locked iPhone. Otherwise a
    /// locked iPhone leaves the pad alone, for the Mac to use.
    private var urgent: Bool { client?.pauseOnLink ?? false }

    /// The pad iOS kept connected while the app was gone, until Bluetooth is ready to use it.
    private var restored: CBPeripheral?

    var kind: PadKind { chosen.map { $0.name.hasPrefix(R3.namePrefix) } ?? true ? .r3 : .generic }

    override init() {
        chosen = UserDefaults.standard.data(forKey: Self.chosenKey).flatMap { try? JSONDecoder().decode(Treadmill.self, from: $0) }
        super.init()
    }

    func open() {
        client?.machineChanged(chosen?.range)
        #if os(iOS)
        // If the app crashes, iOS holds on to the pad and opens the app again at its next reading, a second later.
        let options = [CBCentralManagerOptionRestoreIdentifierKey: "pad"]
        #else
        let options: [String: Any]? = nil
        #endif
        central = CBCentralManager(delegate: self, queue: .main, options: options)
    }

    private func remember(_ t: Treadmill?) {
        chosen = t
        UserDefaults.standard.set(t.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.chosenKey)
    }

    /// Use this treadmill from now on; nil goes back to any R3. Not while the belt runs.
    func choose(_ t: Treadmill?) {
        guard t?.id != chosen?.id else { return }
        let old = peripheral
        peripheral = nil
        known = nil
        chars = [:]
        ready = false
        remember(t)
        if let old { central.cancelPeripheralConnection(old) }
        client?.disconnected()
        client?.machineChanged(t?.range)
        restartScan()
    }

    /// Looks for treadmills to list, also while one is connected.
    func browse(_ on: Bool) {
        guard on != browsing else { return }
        browsing = on
        if on { nearby = [] }
        restartScan()
    }

    /// From the beginning, so that devices already seen are reported again.
    private func restartScan() {
        guard central.state == .poweredOn else { return }
        central.stopScan()
        if browsing { search() }
        if peripheral == nil { scan() }
    }

    private func search() {
        // On a locked iPhone, a search only finds devices by the service they advertise.
        let services = urgent && !browsing ? [CBUUID(string: R3.ftmsService)] : nil
        central.scanForPeripherals(withServices: services, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func stopScan() { if !browsing { central.stopScan() } }

    /// The treadmill can't be used: go back to looking for an R3, or it would be tried for ever.
    private func giveUp(_ why: String) {
        choose(nil)
        client?.lastError = why
    }

    private func key(_ c: CBUUID) -> String { R3.uuid(c.uuidString) }

    func write(_ d: Data, to c: String) {
        guard let p = peripheral, let ch = chars[c] else { return }
        p.writeValue(d, for: ch, type: ch.properties.contains(.write) ? .withResponse : .withoutResponse)
    }

    func read(_ c: String) {
        if let ch = chars[c] { peripheral?.readValue(for: ch) }
    }

    func setHeld(_ on: Bool) {
        held = on
        if on {
            stopScan()
            if let p = peripheral {
                central.cancelPeripheralConnection(p)
                // Giving up on a connection that was never made isn't always reported back.
                if p.state != .connected { peripheral = nil; client?.disconnected() }
            } else {
                client?.transportStatus(.released)
            }
        } else {
            scan()
        }
    }

    func lookNow() {
        guard !held, peripheral?.state != .connected, central.state == .poweredOn else { return }
        stopScan()
        scan()
    }

    func reconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    private func scan() {
        guard !held else { client?.transportStatus(.released); return }
        guard central.state == .poweredOn else { client?.transportStatus(.bluetoothOff); return }
        guard peripheral?.state != .connected else { return }
        client?.transportStatus(.searching)
        search()
    }

    private func subscribe() {
        guard let p = peripheral else { return }
        subscribeAttempt += 1
        ready = false
        for c in [R3.treadmillData, R3.trainingStatus, R3.controlPoint, R3.machineStatus, R3.supplementNotify].map(R3.uuid) {
            if let ch = chars[c] {
                if subscribeAttempt > 1 { p.setNotifyValue(false, for: ch) }
                p.setNotifyValue(true, for: ch)
            }
        }
        client?.linkUp()
        let attempt = subscribeAttempt, now = connection
        let subscribedAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.peripheral === p, now == self.connection, attempt == self.subscribeAttempt else { return }
                if self.ready { return }
                // Some treadmills send nothing until the belt moves: then it's enough that they take commands.
                let listening = self.kind == .generic && self.chars[R3.uuid(R3.controlPoint)]?.isNotifying == true
                if self.dataSeen >= subscribedAt || listening {
                    self.becomeReady()
                } else if attempt < 4 {
                    self.subscribe()
                } else {
                    self.client?.lastError = "The \(self.kind == .r3 ? "pad" : "treadmill") isn't sending data. Turn it off and on again."
                    self.reconnect()
                }
            }
        }
    }

    private func becomeReady() {
        ready = true
        client?.connectionReady()
    }

    /// The belt may still be running, so get back quickly: straight to the same pad first, then by searching.
    private func lost() {
        // Connected but silent: macOS hands the same dead connection back unless it has had time to close.
        let silent = subscribeAttempt >= 4 && !ready
        // A moment for the pad to notice: a connection made within half a second of the last one fails.
        let delay = silent ? 5 : ready ? 0.7 : 2
        peripheral = nil
        chars = [:]
        ready = false
        client?.disconnected()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.peripheral == nil, !self.held, self.central.state == .poweredOn else { return }
                guard let p = self.known else { self.scan(); return }
                self.stopScan()
                self.connect(p)
                let now = self.connection
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, now == self.connection, p.state != .connected else { return }
                        // While it's urgent the attempt stays open beside the search: it never times out.
                        if !self.urgent {
                            self.central.cancelPeripheralConnection(p)
                            self.peripheral = nil
                        }
                        self.scan()
                    }
                }
            }
        }
    }

    /// Carry on with the connection iOS kept. If that comes to nothing, search as usual.
    private func resume(_ p: CBPeripheral) {
        connect(p)  // reported at once when it's still connected
        let now = connection
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, now == self.connection, self.peripheral === p, self.subscribeAttempt == 0 else { return }
                self.central.cancelPeripheralConnection(p)
                if p.state != .connected { self.peripheral = nil; self.scan() }  // else `lost` does it
            }
        }
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        known = p
        connection += 1
        subscribeAttempt = 0
        p.delegate = self
        client?.transportStatus(.connecting)
        central.connect(p)
    }
}

extension BluetoothPad {
    /// Adds a device to the list if it's a treadmill. FTMS machines can say what kind they are in the data
    /// that goes with the service: a flags byte, then a type whose first bit means treadmill.
    private func list(_ p: CBPeripheral, _ name: String, _ adv: [String: Any]) {
        let ftms = CBUUID(string: R3.ftmsService)
        let services = (adv[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []) + (adv[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        let data = (adv[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?[ftms].map { [UInt8]($0) }
        guard name.hasPrefix(R3.namePrefix) || services.contains(ftms) || data != nil else { return }
        if let data, data.count >= 2, data[1] & 0x01 == 0 { return }  // a bike, a rower…
        let t = Treadmill(id: p.identifier, name: name.isEmpty ? "Unnamed treadmill" : name)
        if let i = nearby.firstIndex(where: { $0.id == t.id }) { nearby[i] = t } else { nearby.append(t) }
    }
}

extension BluetoothPad: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        MainActor.assumeIsolated {
            if c.state == .poweredOn {
                guard let p = restored else { restartScan(); return }
                restored = nil
                // Only the treadmill in use now, not one from before another was chosen.
                let wanted = chosen.map { $0.id == p.identifier } ?? (p.name ?? R3.namePrefix).hasPrefix(R3.namePrefix)
                if held || !wanted { c.cancelPeripheralConnection(p); scan() } else { resume(p) }
                return
            }
            restored = nil
            // Bluetooth went off: there's no disconnect callback, and the old peripheral is useless.
            peripheral = nil
            chars = [:]
            ready = false
            known = nil
            client?.disconnected()
            client?.transportStatus(.bluetoothOff)
        }
    }

    #if os(iOS)
    /// Called before the first state update, when iOS kept the pad for us.
    nonisolated func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
            restored?.delegate = self
        }
    }
    #endif

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData adv: [String: Any], rssi: NSNumber) {
        MainActor.assumeIsolated {
            let name = (adv[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
            if browsing { list(p, name, adv) }
            let wanted = chosen.map { $0.id == p.identifier } ?? name.hasPrefix(R3.namePrefix)
            guard wanted, peripheral?.state != .connected, !held else { return }
            if let old = peripheral {
                if old === p { c.connect(p); return }  // already trying
                c.cancelPeripheralConnection(old)
            }
            stopScan()
            connect(p)
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            // Late, after giving up on it: the search has it covered.
            guard peripheral === p, !held else { c.cancelPeripheralConnection(p); return }
            stopScan()
            subscribeAttempt = 0
            p.discoverServices([CBUUID(string: R3.ftmsService), CBUUID(string: R3.supplementService)])
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if peripheral === p { lost() } }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if peripheral === p { lost() } }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            if kind == .generic, peripheral === p, error == nil,
               !(p.services ?? []).contains(where: { $0.uuid == CBUUID(string: R3.ftmsService) }) {
                giveUp("\(chosen?.name ?? "That treadmill") doesn't have the standard treadmill connection (FTMS), so it can't be used here.")
                return
            }
            for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === p else { return }
            for ch in s.characteristics ?? [] { chars[key(ch.uuid)] = ch }
            let needed = [R3.treadmillData, R3.controlPoint].map(R3.uuid)
            let allDone = (p.services ?? []).allSatisfy { $0.characteristics != nil }
            if allDone, needed.allSatisfy({ chars[$0] != nil }), subscribeAttempt == 0 { subscribe() }
            if allDone, kind == .generic, error == nil, needed.contains(where: { chars[$0] == nil }) {
                giveUp("\(chosen?.name ?? "That treadmill") doesn't let apps control it, so it can't be used here.")
            }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === p, let v = ch.value else { return }
            let c = key(ch.uuid)
            if c == R3.uuid(R3.treadmillData) { dataSeen = Date() }
            client?.received(v, from: c)
            if c == R3.uuid(R3.speedRange), var t = chosen, let r = SpeedRange(v), r != t.range {
                t.range = r
                remember(t)
            }
            // Telemetry and command replies both work: ready, without waiting out the check in `subscribe`.
            if !ready, subscribeAttempt > 0, c == R3.uuid(R3.treadmillData),
               chars[R3.uuid(R3.controlPoint)]?.isNotifying == true, peripheral === p { becomeReady() }
        }
    }
}

extension PadClient {
    /// The real pad, or a pretend one for simulators (no Bluetooth) and for trying the apps without it:
    /// always in the iOS/watchOS Simulator, or with WALKINGPAD_SIMULATE=1 (or the user default simulatePad) on the Mac.
    static func forApp() -> PadClient {
        #if targetEnvironment(simulator)
        return PadClient(transport: SimulatedPad(ProcessInfo.processInfo.environment["WALKINGPAD_SIMULATE_OTHER"] == "1" ? .withIncline : nil))
        #else
        let pretend = ProcessInfo.processInfo.environment["WALKINGPAD_SIMULATE"] == "1" || UserDefaults.standard.bool(forKey: "simulatePad")
        guard pretend else { return PadClient(transport: BluetoothPad()) }
        // WALKINGPAD_SIMULATE_OTHER=1: a treadmill that isn't an R3.
        let sim = SimulatedPad(ProcessInfo.processInfo.environment["WALKINGPAD_SIMULATE_OTHER"] == "1" ? .withIncline : nil)
        if ProcessInfo.processInfo.environment["WALKINGPAD_BELT_CHECK"] != nil { sim.someoneOn = false }  // it checks an empty belt
        return PadClient(transport: sim)
        #endif
    }
}
