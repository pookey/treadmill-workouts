import Foundation
import PadKit
import WatchConnectivity

/// Finished runs on their way to the iPhone, for its history and training plan. The phone may be at home, so
/// each is kept as a file until the iPhone says it has it (`outdoorReceived`). Sent twice does no harm: the
/// iPhone knows them by their id.
@MainActor
enum SessionOutbox {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private static let dir = documents.appendingPathComponent("Outbox", isDirectory: true)
    /// How long the iPhone has to say it has a run that was delivered, before it's sent again.
    private static let patience: TimeInterval = 24 * 3600

    /// When each file was delivered.
    private static var deliveries: [String: Date] {
        get { UserDefaults.standard.dictionary(forKey: "outboxDelivered") as? [String: Date] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "outboxDelivered") }
    }

    /// False if it couldn't be written.
    static func put(_ s: HealthSession) -> Bool {
        let url = dir.appendingPathComponent(s.fileName)
        // Never forget that Apple Health has it, or the iPhone would add it again.
        if s.watchRecorded != true, let d = try? Data(contentsOf: url),
           (try? HealthSession.decoder.decode(HealthSession.self, from: d))?.watchRecorded == true {
            send()
            return true
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try HealthSession.encoder.encode(s).write(to: url, options: .atomic)
        } catch {
            NSLog("Couldn't keep the run for the iPhone: %@", error.localizedDescription)
            return false
        }
        deliveries[s.fileName] = nil
        send()
        return true
    }

    /// Queues whatever isn't queued or delivered already. watchOS then delivers it when it can, also with this app closed.
    static func send() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let queued = Set(WCSession.default.outstandingFileTransfers.compactMap { $0.file.metadata?["name"] as? String })
        let delivered = deliveries
        for f in files where f.pathExtension == "json" && !queued.contains(f.lastPathComponent) {
            if let at = delivered[f.lastPathComponent], Date().timeIntervalSince(at) < patience { continue }
            WCSession.default.transferFile(f, metadata: ["kind": "outdoorSession", "name": f.lastPathComponent])
        }
    }

    /// It has arrived, but the iPhone hasn't said yet that it kept it.
    static func delivered(_ name: String) {
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) else { return }  // it has
        deliveries[name] = Date()
    }

    /// The iPhone has kept the run with this id.
    static func received(_ id: String) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent.hasSuffix("-\(id.prefix(8)).json") {
            try? FileManager.default.removeItem(at: f)
            deliveries[f.lastPathComponent] = nil
        }
    }
}
