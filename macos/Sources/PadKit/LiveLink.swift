import Foundation

/// Messages between the Mac app, the iPhone app and the Apple Watch app while a workout runs.
///
///     Watch ──(HealthKit workout mirroring)── iPhone ──(local network, Bonjour)── Mac
///
/// The Watch records the workout (HKWorkoutSession) and sends its heart rate; the Mac sends the pad's
/// speed and distance so the Watch can show them and save the pad's distance instead of its own guess.
/// The iPhone only relays. The same JSON messages are used on both hops.
public enum LiveMessage: Codable, Equatable, Sendable {
    /// Mac to Watch: a pad workout started. `sessionID` becomes the Mac session's id, so the Watch's
    /// Health workout and the Mac's session file can be matched (and not saved twice).
    case workoutStarted(sessionID: UUID, name: String, run: Bool)
    /// Mac to Watch: pad readings since the workout started, about once a second.
    case pad(PadSample)
    /// Mac to Watch: the pad workout finished; the Watch ends its workout too.
    case workoutEnded(sessionID: UUID)
    /// Watch to Mac: heart rate from the Watch's sensor.
    case heartRate(bpm: Int, at: Date)
    /// Watch to Mac: the Watch workout is running (sent on start and every few seconds) or has ended.
    case watchWorkout(running: Bool, sessionID: UUID?)

    public struct PadSample: Codable, Equatable, Sendable {
        public var sessionID: UUID
        public var speedKmh: Double
        public var distanceM: Double
        public var kcal: Int
        public var steps: Int
        public var at: Date
        public init(sessionID: UUID, speedKmh: Double, distanceM: Double, kcal: Int, steps: Int, at: Date) {
            self.sessionID = sessionID; self.speedKmh = speedKmh; self.distanceM = distanceM
            self.kcal = kcal; self.steps = steps; self.at = at
        }
    }

    public func encoded() throws -> Data { try LiveLink.encoder.encode(self) }
    public static func decode(_ data: Data) throws -> LiveMessage { try LiveLink.decoder.decode(LiveMessage.self, from: data) }
}

public enum LiveLink {
    /// Bonjour service the Mac app advertises and the iPhone app looks for.
    public static let bonjourType = "_walkingpad._tcp"

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()

    /// One message per line on the network hop.
    public static func frame(_ m: LiveMessage) throws -> Data {
        var d = try m.encoded()
        d.append(0x0A)
        return d
    }

    /// Splits complete lines off the front of `buffer` and decodes them. Lines that don't decode are dropped.
    public static func unframe(_ buffer: inout Data) -> [LiveMessage] {
        var out: [LiveMessage] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty, let m = try? LiveMessage.decode(Data(line)) { out.append(m) }
        }
        if buffer.count > 1 << 20 { buffer.removeAll() }  // never grow without bound on junk
        return out
    }
}

/// Deciding whether a Mac session is already in Apple Health because the Watch recorded it.
public enum HealthDedup {
    /// Seconds of overlap between two time ranges.
    public static func overlap(_ a: DateInterval, _ b: DateInterval) -> TimeInterval {
        a.intersection(with: b)?.duration ?? 0
    }

    /// True if an existing workout covers at least half of the session (or the session covers half of it),
    /// so saving the session would double count it.
    public static func isDuplicate(session: DateInterval, existing: DateInterval) -> Bool {
        let o = overlap(session, existing)
        let shorter = min(session.duration, existing.duration)
        return shorter > 0 && o >= shorter * 0.5
    }
}
