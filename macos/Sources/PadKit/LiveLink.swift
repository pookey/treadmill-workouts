import Foundation

/// Messages between the Mac app, the iPhone app and the Apple Watch app.
///
///     Watch ──(HealthKit workout mirroring)── iPhone ──(local network, Bonjour)── Mac
///
/// Either the iPhone or the Mac runs a workout (the "controller": it holds the pad's single Bluetooth
/// connection). The other app, if open, mirrors it and can send pause/resume/skip/end. The Watch records
/// the workout (HKWorkoutSession) and sends its heart rate; the controller sends the pad's speed and
/// distance so the Watch can show them. When the Mac is the controller, the iPhone relays to the Watch.
/// The same JSON messages are used on both hops; only `forWatch` messages go to the Watch.
public enum LiveMessage: Codable, Equatable, Sendable {
    /// Mac to Watch: a pad workout started. `sessionID` becomes the Mac session's id, so the Watch's
    /// Health workout and the Mac's session file can be matched (and not saved twice).
    /// `outdoor`: it's run outside, guided by the phone's GPS. Nil from older versions.
    case workoutStarted(sessionID: UUID, name: String, run: Bool, outdoor: Bool? = nil)
    /// Mac to Watch: pad readings since the workout started, about once a second.
    case pad(PadSample)
    /// Mac to Watch: the pad workout finished; the Watch ends its workout too.
    case workoutEnded(sessionID: UUID)
    /// Watch to Mac: heart rate from the Watch's sensor.
    case heartRate(bpm: Int, at: Date)
    /// Watch to Mac: the Watch workout is running (sent on start and every few seconds) or has ended.
    case watchWorkout(running: Bool, sessionID: UUID?)
    /// App to app: this device now controls the pad for a workout (`sessionID`), or has let go (nil).
    case controller(device: String, sessionID: UUID?)
    /// App to app: please disconnect from the pad so I can use it (ignored while running a workout).
    case releasePad(device: String)
    /// Controller to the other app: the workout as it runs, about once a second, for a mirror screen.
    case status(LiveStatus)
    /// Mirror to controller: a button pressed on the mirror screen.
    case command(LiveCommand)
    /// Mac to iPhone: a finished session, for the iPhone to save to Apple Health straight away.
    case healthSession(HealthSession)
    /// App to app: whether this device has the pad and a heart-rate strap connected, so the other one doesn't
    /// look as if it's searching for them in vain.
    case holding(pad: Bool, strap: Bool)
    /// App to app: a reading from the strap connected to this device, for the other one if it has no strap.
    case strapReading(bpm: Int)
    /// App to app: settings, tests, plan, workout files and history (see `Sync`). Only over the paired, encrypted link.
    case sync(SyncPacket)
    /// Watch to iPhone: the Watch app opened; please send the workout list (and status, if one is running).
    case hello
    /// iPhone to Watch: the workouts to choose from.
    case library([Workout])
    /// Watch to iPhone: open this workout (by name) on the iPhone, ready to start.
    case chooseWorkout(name: String)

    /// Messages the Watch understands; the others stay between the iPhone and the Mac.
    public var forWatch: Bool {
        switch self {
        case .workoutStarted, .pad, .workoutEnded, .status, .library: true
        default: false
        }
    }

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

public enum LiveCommand: String, Codable, Sendable { case pause, resume, skip, stopTest, end, faster, slower, repeatStep, coolDown, steeper, flatter }

/// A running workout, as the controller shows it, for the other app's mirror screen.
public struct LiveStatus: Codable, Equatable, Sendable {
    public var sessionID: UUID
    public var device: String
    public var workout: Workout
    public var isTest: Bool
    /// WorkoutRunner.State raw value: ready, starting, running, paused, finishing, done, error.
    public var state: String
    public var message: String
    public var clock: Double
    public var speedKmh: Double
    public var distanceM: Int
    public var steps: Int
    public var kcal: Int
    public var cadence: Int
    public var heartRate: Int?
    /// The speed the belt is being asked for now. In heart-rate mode, on a free walk or after a speed
    /// adjustment it isn't the workout's own. Missing from older versions.
    public var targetKmh: Double?
    /// How far the workout's speeds were turned up or down (1.05 = 5% faster); nil when they weren't.
    public var speedScale: Double?
    /// Something the walker should act on, e.g. the handle is down.
    public var warning: String?
    /// False when the treadmill doesn't count steps, so there are none to show. Missing from older versions.
    public var countsSteps: Bool?
    /// How steep the belt is, in percent. Nil without an incline, when it isn't known, and from older versions.
    public var inclinePct: Double?
    /// The incline it's being asked for. Nil while it's left as it was set on the treadmill.
    public var targetInclinePct: Double?
    /// The + and − for the incline work.
    public var canIncline: Bool?
    /// Metres climbed.
    public var ascentM: Double?
    /// Run outside: no belt. Speeds are shown as pace, and the target is something to aim for.
    public var outdoor: Bool?
    /// Outside, whether to speed up or ease off. Nil when there's nothing to say (see `PaceGuide`).
    public var paceHint: PaceHint?
    /// Set when the workout's main step lasts until you've had enough time in a heart-rate zone. Nil from older versions.
    public var zoneGoal: ZoneGoal?

    /// What the belt should be doing now.
    public var target: Double? {
        // A free run outside has none: the workout's own is only where the treadmill would start.
        if outdoor == true, workout.free != nil { return targetKmh }
        return targetKmh ?? workout.target(at: clock)
    }

    public init(sessionID: UUID, device: String, workout: Workout, isTest: Bool, state: String, message: String,
                clock: Double, speedKmh: Double, distanceM: Int, steps: Int, kcal: Int, cadence: Int, heartRate: Int?,
                targetKmh: Double? = nil, speedScale: Double? = nil, warning: String? = nil, countsSteps: Bool? = nil,
                inclinePct: Double? = nil, targetInclinePct: Double? = nil, canIncline: Bool? = nil, ascentM: Double? = nil,
                outdoor: Bool? = nil, paceHint: PaceHint? = nil) {
        self.outdoor = outdoor; self.paceHint = paceHint
        self.inclinePct = inclinePct; self.targetInclinePct = targetInclinePct
        self.canIncline = canIncline; self.ascentM = ascentM
        self.countsSteps = countsSteps
        self.targetKmh = targetKmh; self.speedScale = speedScale; self.warning = warning
        self.sessionID = sessionID; self.device = device; self.workout = workout; self.isTest = isTest
        self.state = state; self.message = message; self.clock = clock; self.speedKmh = speedKmh
        self.distanceM = distanceM; self.steps = steps; self.kcal = kcal; self.cadence = cadence; self.heartRate = heartRate
    }
}

public enum LiveLink {
    /// Bonjour service the Mac app advertises and the iPhone app looks for.
    /// Encrypted with the key the two agreed when they were paired.
    public static let bonjourType = "_walkingpad2._tcp"
    /// Advertised by the Mac only while its Pair iPhone window is open.
    public static let pairingType = "_walkingpadpair._tcp"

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
        if buffer.count > 16 << 20 { buffer.removeAll() }  // never grow without bound on junk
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
