import CoreBluetooth
import Foundation
import PadKit

/// Any Bluetooth heart-rate strap (standard Heart Rate service), e.g. a Polar H10.
/// Keeps reconnecting, so a strap that drops out or is put on late is picked up.
/// The Apple Watch (relayed by the iPhone app) is a second source, used when the strap has no reading.
@MainActor
final class HeartRateMonitor: NSObject, ObservableObject, HeartRateSource {
    static let service = CBUUID(string: "180D")
    static let measurement = CBUUID(string: "2A37")

    @Published private(set) var bpm: Int?
    @Published private(set) var status = "searching"
    @Published private(set) var deviceName = ""
    @Published private(set) var source: Source = .strap
    private var updated = Date.distantPast
    private var strapUpdated = Date.distantPast

    enum Source { case strap, watch }

    /// Match straps whose name contains this (e.g. "Polar H10"). Empty: the first strap found.
    var preferredName = ""

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.bpm != nil, Date().timeIntervalSince(self.updated) > 5 { self.bpm = nil }
            }
        }
    }

    var connected: Bool { status == "connected" }

    /// A reading from the Apple Watch. The strap wins while it has a fresh reading (it's more accurate).
    func watchReading(_ value: Int) {
        guard value > 0, Date().timeIntervalSince(strapUpdated) > 5 else { return }
        bpm = value
        updated = Date()
        source = .watch
    }

    /// Heart rate, or nil when no fresh reading.
    /// The Watch sends a reading every few seconds, so its readings stay fresh a little longer.
    var current: Int? { Date().timeIntervalSince(updated) <= (source == .watch ? 10 : 5) ? bpm : nil }

    private func matches(_ name: String) -> Bool {
        preferredName.isEmpty || name.localizedCaseInsensitiveContains(preferredName)
    }

    private func search() {
        guard central.state == .poweredOn, peripheral == nil else { return }
        status = "searching"
        // A strap already connected to this Mac (by another app) doesn't advertise; pick it up directly.
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.service]).first(where: { matches($0.name ?? "") }) {
            attach(p)
            return
        }
        central.scanForPeripherals(withServices: [Self.service])
    }

    private func attach(_ p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        p.delegate = self
        deviceName = p.name ?? "Heart-rate strap"
        status = "connecting"
        central.connect(p)
    }
}

extension HeartRateMonitor: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        MainActor.assumeIsolated {
            if c.state == .poweredOn { search() } else { status = "Bluetooth off" }
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData adv: [String: Any], rssi: NSNumber) {
        MainActor.assumeIsolated {
            let name = (adv[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
            guard peripheral == nil, matches(name) else { return }
            attach(p)
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated { p.discoverServices([Self.service]) }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { dropped() }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { dropped() }
    }

    private func dropped() {
        peripheral = nil
        bpm = nil
        status = "searching"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.search() }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for s in p.services ?? [] where s.uuid == Self.service { p.discoverCharacteristics([Self.measurement], for: s) }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for ch in s.characteristics ?? [] where ch.uuid == Self.measurement {
                p.setNotifyValue(true, for: ch)
                status = "connected"
            }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let v = ch.value, let hr = parseHeartRate(v), hr > 0 else { return }
            bpm = hr
            updated = Date()
            strapUpdated = updated
            source = .strap
        }
    }
}
