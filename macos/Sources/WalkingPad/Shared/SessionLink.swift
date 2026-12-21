import Foundation
import PadKit

/// The live link to the other Walking Pad apps: on the Mac, `WatchLink` (a Bonjour listener the iPhone joins);
/// on the iPhone, `LiveRelay` (joins the Mac, and talks to the Watch through workout mirroring).
@MainActor
protocol SessionLink: AnyObject {
    /// This device, as shown on the other app ("Mac mini", "iPhone").
    var deviceName: String { get }
    /// The other app (Mac or iPhone) while linked, else nil.
    var peerName: String? { get }
    /// Send to the other app, and to the Watch for `forWatch` messages.
    func send(_ m: LiveMessage)
    /// True if the Watch is recording a workout for this session (so it's in Apple Health already).
    func watchRecording(_ sessionID: UUID) -> Bool
    /// Messages from the other app and from the Watch.
    var onMessage: ((LiveMessage) -> Void)? { get set }
    /// Called when `peerName` changes.
    var onPeerChange: (() -> Void)? { get set }
}
