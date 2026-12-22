import Foundation

/// The live link to the other Walking Pad apps: on the Mac, `WatchLink` (a Bonjour listener the iPhone joins);
/// on the iPhone, `LiveRelay` (joins the Mac, and talks to the Watch through workout mirroring).
@MainActor
public protocol SessionLink: AnyObject {
    /// This device, as shown on the other app ("Mac mini", "iPhone").
    var deviceName: String { get }
    /// The other app (Mac or iPhone) while linked, else nil.
    var peerName: String? { get }
    /// Send to the other app, and to the Watch for `forWatch` messages.
    func send(_ m: LiveMessage)
    /// Messages from the other app and from the Watch.
    var onMessage: ((LiveMessage) -> Void)? { get set }
    /// The name of the device this one is paired with, connected or not. Nil when it isn't paired.
    var pairedName: String? { get }
    /// Pick up a new pairing (or, after `PairKey.delete`, its end) and connect again.
    func pairingChanged()
    /// Called when `peerName` changes.
    var onPeerChange: (() -> Void)? { get set }
}

/// Where the runner gets heart rate from (`HeartRateMonitor` in the apps).
@MainActor
public protocol HeartRateSource: AnyObject {
    /// Beats per minute, or nil without a fresh reading.
    var current: Int? { get }
}

/// What plays the beeps and spoken lines (`CuePlayer` in the apps).
@MainActor
public protocol CueOutput: AnyObject {
    func play(_ cues: [Cue], workout: Workout)
    func stop()
}
