import Foundation

/// Talks to the KingSmith R3, or another FTMS treadmill, over a `PadTransport`. Ported from an
/// earlier Python version.
///
/// Safety notes carried over from the Python client:
/// - The pad has no watchdog: if the app dies with the belt running, the belt keeps running.
/// - STOP is refused while the belt moves, so `stop()` pauses first.
/// - A START can't be cancelled during its 3-2-1 countdown; `pause()` waits for the belt to move, then pauses.
/// - The pad now and then drops a command's reply, so effects are checked in the live data and commands resent.
///
/// Other treadmills (`PadKind.generic`) differ: many have no PAUSE, some send nothing until the belt moves, and
/// Training Status isn't to be trusted. So a pause that is refused or does nothing is followed by a STOP.
///
/// `pause()` always wins: it overtakes a start or speed change still waiting for a reply, and one that
/// hasn't been sent yet is dropped (`PadError.superseded`).
@MainActor
public final class PadClient: ObservableObject {
    public enum Status: String, Sendable {
        case bluetoothOff = "Bluetooth off", searching = "searching", connecting = "connecting", connected = "connected"
        case released = "in use on another device"
    }

    @Published public private(set) var status: Status = .bluetoothOff
    @Published public private(set) var data = TreadmillData()
    /// The fastest the belt goes right now: 6 km/h with the handle down, 12 with it up.
    @Published public private(set) var maxSpeedKmh: Double = 12.0
    public var minSpeedKmh: Double { range.minKmh }
    /// The speeds the treadmill says it takes.
    @Published public private(set) var range = SpeedRange()
    /// The fastest you want the belt to be set, on any treadmill.
    public var capKmh: Double = 12 { didSet { updateLimit() } }
    /// It says apps can't set its speed.
    @Published public private(set) var speedLocked = false
    /// The inclines it says it has. Nil without any.
    @Published public private(set) var inclineRange: InclineRange?
    private var inclineUnlocked = false
    /// Apps can set its incline.
    public var inclineSettable: Bool { inclineRange != nil && inclineUnlocked }
    /// It has an incline, set from here or on the treadmill.
    public var hasIncline: Bool { inclineSettable || data.hasIncline }
    /// How steep the belt is, as it says, or as it was last set when it doesn't. Nil when that isn't known.
    public var inclinePct: Double? { data.hasIncline ? data.inclinePct : inclineSettable ? inclineSet : nil }
    private var inclineSet: Double?
    /// The reading under way has an incline in it, and how many have come without since the last that had.
    private var inclineInReading = false
    private var readingsWithoutIncline = 0
    /// It counts steps, so stepping off can be noticed.
    @Published public private(set) var countsSteps = false
    @Published public private(set) var trainingState: UInt8?
    @Published public var lastError: String?

    /// The fastest the belt may ever be set: the treadmill's top speed or your own limit, whatever the handle's position.
    @Published public private(set) var topSpeedKmh: Double = 12.0
    private var handleLimitKmh: Double?
    /// The handle is down (or something else limits the belt below its top speed).
    public var limited: Bool { maxSpeedKmh < topSpeedKmh - 0.05 }

    public var onData: ((TreadmillData) -> Void)?
    public var onDisconnect: (() -> Void)?
    public private(set) var dataTime = Date.distantPast

    public let transport: PadTransport
    public var kind: PadKind { transport.kind }
    public var hasHandle: Bool { kind == .r3 }
    /// What to call it, and how to stop the belt without the app.
    public var noun: String { kind == .r3 ? "pad" : "treadmill" }
    public var ownStop: String { kind == .r3 ? "the remote" : "its own stop button" }
    private var cpWaiters: [UInt8: (id: Int, cont: CheckedContinuation<R3.ControlResponse?, Never>)] = [:]
    private var suppWaiter: (id: Int, match: (R3.SuppFrame) -> Bool, cont: CheckedContinuation<R3.SuppFrame?, Never>)?
    private var waiterID = 0
    private var startSentAt: Date?
    /// The first parts of a reading that comes in several notifications.
    private var partial: TreadmillData?
    /// Goes up with every pause, so commands from before it know to give up.
    private var pauses = 0
    /// Let go of the pad for another device (it only takes one Bluetooth connection).
    public private(set) var held = false
    private var heldUntil: Date?

    public var connected: Bool { status == .connected }
    /// A pretend pad: see `SimulatedPad`.
    public var simulated: Bool { transport is SimulatedPad }

    public init(transport: PadTransport) {
        self.transport = transport
        transport.client = self
        countsSteps = transport.kind == .r3
        transport.open()
    }

    /// From the transport: it's now after another treadmill, with this speed range when it was last connected.
    public func machineChanged(_ known: SpeedRange?) {
        handleLimitKmh = nil
        speedLocked = false
        countsSteps = kind == .r3
        inclineRange = nil
        inclineUnlocked = false
        lastError = nil
        range = known ?? SpeedRange()
        updateLimit()
    }

    // MARK: - Connection

    /// Disconnect and stop looking for the pad, so another device can use it. With `seconds`, look again
    /// after that long unless `release(false)` or another `release(true)` comes first.
    public func release(_ on: Bool, for seconds: Double? = nil) {
        if on {
            held = true
            let until = seconds.map { PadTime.now.addingTimeInterval($0) }
            heldUntil = until
            transport.setHeld(true)
            if let seconds {
                Task { [weak self] in
                    await PadTime.sleep(seconds + 0.1)
                    guard let self, self.held, let u = self.heldUntil, u == until else { return }
                    self.release(false)
                }
            }
        } else if held {
            held = false
            heldUntil = nil
            transport.setHeld(false)
        }
    }

    /// Look for the pad again now (after opening a workout), instead of waiting for the next retry.
    public func lookNow() {
        guard !held, !connected else { return }
        transport.lookNow()
    }

    /// Drop the Bluetooth link and set it up again.
    public func reconnect() { transport.reconnect() }

    /// From the transport: searching, connecting, and so on. `connectionReady` and `disconnected` do the rest.
    public func transportStatus(_ s: Status) { status = s }

    /// The belt may be running with nobody in charge: pause it the moment there's a link again, before the pad
    /// has shown that it's sending data. `pause()` still has to confirm that it stopped.
    public var pauseOnLink = false

    /// From the transport: commands can be sent, but no Treadmill Data has arrived yet.
    public func linkUp() {
        guard pauseOnLink else { return }
        transport.write(R3.cmdRequestControl(), to: R3.uuid(R3.controlPoint))
        transport.write(R3.cmdPause(), to: R3.uuid(R3.controlPoint))
        if kind == .generic { transport.write(R3.cmdStop(), to: R3.uuid(R3.controlPoint)) }
    }

    /// From the transport: subscribed, and Treadmill Data is arriving.
    public func connectionReady() {
        status = .connected
        lastError = nil
        handleLimitKmh = nil
        transport.read(R3.uuid(R3.speedRange))
        transport.read(R3.uuid(R3.inclineRange))
        transport.read(R3.uuid(R3.feature))
        Task { await refreshLimits() }
    }

    /// From the transport: the connection is gone.
    public func disconnected() {
        let wasConnected = status == .connected
        for (_, w) in cpWaiters { w.cont.resume(returning: nil) }
        cpWaiters = [:]
        if let w = suppWaiter { suppWaiter = nil; w.cont.resume(returning: nil) }
        data = TreadmillData()
        partial = nil
        inclineSet = nil
        inclineInReading = false
        trainingState = nil
        startSentAt = nil
        status = held ? .released : .searching
        if wasConnected { onDisconnect?() }
    }

    /// From the transport: a notification or a value that was read.
    public func received(_ v: Data, from characteristic: String) {
        switch characteristic {
        case R3.uuid(R3.treadmillData):
            guard var td = TreadmillData.parse(v, after: partial ?? data) else { return }
            if TreadmillData.parse(v)?.hasIncline == true { inclineInReading = true }
            if TreadmillData.isPartial(v) { partial = td; return }
            partial = nil
            // Some leave the incline out while the belt is flat; others only send it with every second reading.
            readingsWithoutIncline = inclineInReading ? 0 : readingsWithoutIncline + 1
            inclineInReading = false
            if td.hasIncline, readingsWithoutIncline >= 3 { td.inclinePct = 0 }
            data = td
            dataTime = PadTime.now
            if td.hasSteps, !countsSteps { countsSteps = true }
            if td.moving { startSentAt = nil }
            onData?(td)
        case R3.uuid(R3.controlPoint):
            if let r = R3.parseControlResponse(v), let w = cpWaiters.removeValue(forKey: r.request) { w.cont.resume(returning: r) }
        case R3.uuid(R3.trainingStatus):
            trainingState = R3.parseTrainingState(v)
        case R3.uuid(R3.speedRange):
            if let r = SpeedRange(v) {
                range = r
                updateLimit()
            }
        case R3.uuid(R3.inclineRange):
            inclineRange = InclineRange(v)
        case R3.uuid(R3.feature):
            // The second half says what apps can set; its first bit is the speed, the second the incline.
            let b = [UInt8](v)
            if b.count >= 8 { speedLocked = b[4] & 0x01 == 0; inclineUnlocked = b[4] & 0x02 != 0 }
        case R3.supplementNotify:
            guard let f = R3.parseSuppFrame(v) else { return }
            if f.cmd == 0x72, f.flags == 0x80, let l = R3.parseProperties(f.payload)[R3.propMaxLimitSpeed], l > 0 {
                handleLimitKmh = Double(l) / 10
                updateLimit()
            }
            if let w = suppWaiter, w.match(f) {
                suppWaiter = nil
                w.cont.resume(returning: f)
            }
        default: break
        }
    }

    /// The handle moves, so its limit can go up as well as down.
    private func updateLimit() {
        let top = max(range.minKmh, min(range.maxKmh, capKmh))
        if top != topSpeedKmh { topSpeedKmh = top }
        let v = min(top, handleLimitKmh ?? top)
        if v != maxSpeedKmh { maxSpeedKmh = v }
    }

    // MARK: - Control

    public enum PadError: LocalizedError, Equatable {
        case notConnected, notMoving, superseded, noIncline, didNotStart, startRefused, stillMoving
        case noReply(UInt8)
        case refused(UInt8, UInt8)
        public var errorDescription: String? {
            switch self {
            case .notConnected: "it isn't connected"
            case .notMoving: "the belt isn't moving"
            case .superseded: "overtaken by a pause"
            case .noIncline: "apps can't set its incline"
            case .didNotStart: "the belt didn't start"
            case .startRefused: "the treadmill refused. Check its safety key. If it only starts from its own button, press that, then Resume here"
            case .stillMoving: "the belt is still moving"
            case let .noReply(op): String(format: "it didn't answer (command 0x%02x)", op)
            case let .refused(op, r): String(format: "it refused (command 0x%02x, result %d)", op, r)
            }
        }
    }

    /// Between a START and the belt moving. The pad refuses PAUSE until then.
    public var starting: Bool {
        if data.moving { return false }
        if kind == .r3, trainingState == R3.trainingCountdown || trainingState == R3.trainingRunning { return true }
        if let s = startSentAt, PadTime.now.timeIntervalSince(s) < countdownMax { return true }
        return false
    }

    /// The longest a START may take to move the belt.
    private var countdownMax: Double { kind == .r3 ? 8 : 12 }

    private func controlPoint(_ payload: Data, timeout: Double) async -> R3.ControlResponse? {
        let op = payload.first ?? 0
        waiterID += 1
        let id = waiterID
        return await withCheckedContinuation { cont in
            cpWaiters[op]?.cont.resume(returning: nil)
            cpWaiters[op] = (id, cont)
            transport.write(payload, to: R3.uuid(R3.controlPoint))
            Task { [weak self] in
                await PadTime.sleep(timeout)
                guard let self, let w = self.cpWaiters[op], w.id == id else { return }
                self.cpWaiters[op] = nil
                w.cont.resume(returning: nil)
            }
        }
    }

    /// Start or resume; returns once the belt moves (~5 s including the countdown).
    public func start() async throws {
        let at = pauses
        func check() throws {
            if pauses != at { throw PadError.superseded }
            if !connected { throw PadError.notConnected }
        }
        try check()
        for attempt in 1...2 {
            _ = await controlPoint(R3.cmdRequestControl(), timeout: 1.5)
            try check()
            startSentAt = PadTime.now
            trainingState = nil
            let r = await controlPoint(R3.cmdStart(), timeout: 3)
            if let r, !r.ok {
                startSentAt = nil
                try check()
                if data.moving { break }  // it was running already
                throw kind == .r3 ? PadError.refused(r.request, r.result) : PadError.startRefused
            }
            // Accepted, or no reply: the countdown shows whether it took.
            if r == nil, attempt == 1, !data.moving, trainingState != R3.trainingCountdown, trainingState != R3.trainingRunning {
                try check()
                continue
            }
            break
        }
        _ = await PadTime.wait(15) { self.data.moving || self.pauses != at || !self.connected }
        try check()
        if !data.moving { throw PadError.didNotStart }
        if kind == .generic {
            // Some drop the connection when a speed follows too soon.
            _ = await PadTime.wait(1.5) { self.pauses != at || !self.connected }
            try check()
        }
    }

    /// Set the target speed, clamped to the pad's limits. Never starts the belt. Returns the speed set.
    @discardableResult
    public func setSpeed(_ kmh: Double) async throws -> Double {
        let at = pauses
        let v = clamped(kmh)
        func check() throws {
            if pauses != at { throw PadError.superseded }
            if !connected { throw PadError.notConnected }
            if !data.moving { throw PadError.notMoving }
        }
        try check()
        _ = await controlPoint(R3.cmdRequestControl(), timeout: 1.5)
        try check()
        let r = await controlPoint(R3.cmdSetSpeed(v), timeout: 2)
        if let r {
            if r.ok { return v }
            try check()
            throw PadError.refused(r.request, r.result)
        }
        // A dropped reply is fine if the belt gets there.
        if await PadTime.wait(3, { abs(self.data.speedKmh - v) < max(0.05, self.range.stepKmh / 2) || self.pauses != at }), pauses == at { return v }
        try check()
        throw PadError.noReply(R3.opSetTargetSpeed)
    }

    /// Set the incline, to the nearest the treadmill has. Returns the one set, which it may take a minute to reach.
    @discardableResult
    public func setIncline(_ pct: Double) async throws -> Double {
        guard inclineSettable, let range = inclineRange else { throw PadError.noIncline }
        let at = pauses
        let v = range.nearest(pct)
        func check() throws {
            if pauses != at { throw PadError.superseded }
            if !connected { throw PadError.notConnected }
        }
        try check()
        _ = await controlPoint(R3.cmdRequestControl(), timeout: 1.5)
        try check()
        let was = data.inclinePct
        if let r = await controlPoint(R3.cmdSetIncline(v), timeout: 2) {
            if r.ok { inclineSet = v; return v }
            try check()
            throw PadError.refused(r.request, r.result)
        }
        // A dropped reply is fine if the belt is on its way.
        if data.hasIncline, await PadTime.wait(3, { abs(self.data.inclinePct - v) < abs(was - v) - 0.05 || self.pauses != at }), pauses == at {
            inclineSet = v
            return v
        }
        try check()
        throw PadError.noReply(R3.opSetTargetIncline)
    }

    /// What `setSpeed` would really set.
    public func clamped(_ kmh: Double) -> Double { range.nearest(kmh, top: maxSpeedKmh) }

    /// Pause: the safe way to halt the belt. Overtakes any other command, and is resent until the belt has
    /// stopped. Returns once it has; throws if it hasn't after several tries.
    public func pause() async throws {
        pauses += 1
        let at = pauses
        for attempt in 0..<5 {
            guard connected else { throw PadError.notConnected }
            _ = await controlPoint(R3.cmdRequestControl(), timeout: 1)
            if pauses != at { throw PadError.superseded }
            var r = await controlPoint(R3.cmdPause(), timeout: 2)
            if pauses != at { throw PadError.superseded }
            // The R3 refuses STOP while it moves. Elsewhere it's the one command every treadmill should have.
            if kind == .generic, r?.ok != true || attempt > 0 {
                r = await controlPoint(R3.cmdStop(), timeout: 2)
                if pauses != at { throw PadError.superseded }
            }
            if !data.moving {
                if !starting { return }  // stopped, or already at rest
                // Refused during the 3-2-1 countdown: wait for the belt to move, then pause it.
                if !(await PadTime.wait(countdownMax) { self.data.moving || self.pauses != at }) {
                    // Nothing moved, as far as it says. Make sure of it.
                    if kind == .generic { _ = await controlPoint(R3.cmdStop(), timeout: 2) }
                    return
                }
                if pauses != at { throw PadError.superseded }
                continue
            }
            // Ramping down takes the R3 4 to 6 seconds. Without a reply, look sooner whether it's slowing at all.
            // Other treadmills may say yes to a PAUSE and carry on.
            if r?.ok != true || kind == .generic {
                let v = data.speedKmh
                if !(await PadTime.wait(kind == .r3 ? 2 : 3) { self.data.speedKmh < v - 0.2 || !self.data.moving }) { continue }
            }
            if await PadTime.wait(kind == .r3 ? 10 : 20, { !self.data.moving || self.pauses != at || !self.connected }), !data.moving, connected {
                startSentAt = nil
                return
            }
            if pauses != at { throw PadError.superseded }
        }
        throw connected ? PadError.stillMoving : PadError.notConnected
    }

    /// End the pad's session (pauses first). Counters reset.
    public func stop() async throws {
        try await pause()
        let at = pauses
        _ = await controlPoint(R3.cmdRequestControl(), timeout: 1.5)
        guard pauses == at else { throw PadError.superseded }
        guard kind == .r3 else { _ = await controlPoint(R3.cmdStop(), timeout: 3); return }  // it may have ended already
        guard let r = await controlPoint(R3.cmdStop(), timeout: 3) else {
            if await PadTime.wait(3, { self.trainingState == R3.trainingIdle }) { return }
            throw PadError.noReply(R3.opStopPause)
        }
        if !r.ok { throw PadError.refused(r.request, r.result) }
    }

    // MARK: - Supplement (speed limit)

    private func supplement(_ frame: Data, match: @escaping (R3.SuppFrame) -> Bool) async -> R3.SuppFrame? {
        waiterID += 1
        let id = waiterID
        return await withCheckedContinuation { cont in
            suppWaiter?.cont.resume(returning: nil)
            suppWaiter = (id, match, cont)
            transport.write(frame, to: R3.supplementWrite)
            Task { [weak self] in
                await PadTime.sleep(2)
                guard let self, let w = self.suppWaiter, w.id == id else { return }
                self.suppWaiter = nil
                w.cont.resume(returning: nil)
            }
        }
    }

    /// Reads the speed limit again (6 km/h with the handle down, 12 with it up). `received` picks it up.
    public func refreshLimits() async {
        guard connected, kind == .r3 else { return }
        _ = await supplement(R3.cmdHandshake()) { $0.cmd == 0x71 && $0.flags == 0x80 }
        guard connected else { return }
        _ = await supplement(R3.getProperties) { $0.cmd == 0x72 && $0.flags == 0x80 }
    }
}
