import CoreBluetooth
import Foundation
import PadKit

/// The real pad over CoreBluetooth: finds it, connects, subscribes and keeps reconnecting.
/// The pad sometimes ignores notification subscriptions, so telemetry is checked and resubscribed.
@MainActor
final class BluetoothPad: NSObject, PadTransport {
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
    /// The belt may be running with nobody in charge, so keep trying even on a locked iPhone. Otherwise a
    /// locked iPhone leaves the pad alone, for the Mac to use.
    private var urgent: Bool { client?.pauseOnLink ?? false }

    /// The pad iOS kept connected while the app was gone, until Bluetooth is ready to use it.
    private var restored: CBPeripheral?

    func open() {
        #if os(iOS)
        // If the app crashes, iOS holds on to the pad and opens the app again at its next reading, a second later.
        let options = [CBCentralManagerOptionRestoreIdentifierKey: "pad"]
        #else
        let options: [String: Any]? = nil
        #endif
        central = CBCentralManager(delegate: self, queue: .main, options: options)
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
            central.stopScan()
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
        central.stopScan()
        scan()
    }

    func reconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    /// On a locked iPhone, a search only finds devices by the service they advertise.
    private func scan() {
        guard !held else { client?.transportStatus(.released); return }
        guard central.state == .poweredOn else { client?.transportStatus(.bluetoothOff); return }
        guard peripheral?.state != .connected else { return }
        client?.transportStatus(.searching)
        central.scanForPeripherals(withServices: urgent ? [CBUUID(string: R3.ftmsService)] : nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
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
                if self.dataSeen >= subscribedAt {
                    self.becomeReady()
                } else if attempt < 4 {
                    self.subscribe()
                } else {
                    self.client?.lastError = "The pad isn't sending data. Turn it off and on again."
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
                self.central.stopScan()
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

extension BluetoothPad: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        MainActor.assumeIsolated {
            if c.state == .poweredOn {
                guard let p = restored else { scan(); return }
                restored = nil
                if held { c.cancelPeripheralConnection(p); scan() } else { resume(p) }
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
            guard name.hasPrefix(R3.namePrefix), peripheral?.state != .connected, !held else { return }
            if let old = peripheral {
                if old === p { c.connect(p); return }  // already trying
                c.cancelPeripheralConnection(old)
            }
            c.stopScan()
            connect(p)
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            // Late, after giving up on it: the search has it covered.
            guard peripheral === p, !held else { c.cancelPeripheralConnection(p); return }
            c.stopScan()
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
            for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for ch in s.characteristics ?? [] { chars[key(ch.uuid)] = ch }
            let needed = [R3.treadmillData, R3.controlPoint].map(R3.uuid)
            let allDone = (p.services ?? []).allSatisfy { $0.characteristics != nil }
            if allDone, needed.allSatisfy({ chars[$0] != nil }), subscribeAttempt == 0 { subscribe() }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let v = ch.value else { return }
            let c = key(ch.uuid)
            if c == R3.uuid(R3.treadmillData) { dataSeen = Date() }
            client?.received(v, from: c)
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
        return PadClient(transport: SimulatedPad())
        #else
        let pretend = ProcessInfo.processInfo.environment["WALKINGPAD_SIMULATE"] == "1" || UserDefaults.standard.bool(forKey: "simulatePad")
        guard pretend else { return PadClient(transport: BluetoothPad()) }
        let sim = SimulatedPad()
        if ProcessInfo.processInfo.environment["WALKINGPAD_BELT_CHECK"] != nil { sim.someoneOn = false }  // it checks an empty belt
        return PadClient(transport: sim)
        #endif
    }
}
