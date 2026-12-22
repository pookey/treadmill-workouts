import Foundation

/// How `PadClient` reaches a pad: Bluetooth in the apps (`BluetoothPad`), or `SimulatedPad`.
/// Characteristics are named by the uppercase UUID strings in `R3`.
@MainActor
public protocol PadTransport: AnyObject {
    /// Set by the client before `open()`; tell it about connections and notifications.
    var client: PadClient? { get set }
    /// Start looking for the pad, and keep reconnecting to it.
    func open()
    func write(_ data: Data, to characteristic: String)
    func read(_ characteristic: String)
    /// True: disconnect and stop looking. False: look again.
    func setHeld(_ held: Bool)
    /// Restart the search now, if there is no connection.
    func lookNow()
    /// Drop the connection and set it up again (the pad isn't sending data).
    func reconnect()
}
