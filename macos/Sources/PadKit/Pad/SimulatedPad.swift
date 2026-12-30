import Foundation

/// A pretend R3 that answers the real protocol's bytes (docs/PROTOCOL.md): it counts down 3-2-1, ramps the
/// belt, refuses STOP while moving and PAUSE during the countdown, and adds up distance, steps and kcal while
/// someone walks on it. The simulators run on it, and the tests make it misbehave (`dropReplies`,
/// `ignoreCommands`, `disconnect`, `handleUp`, `someoneOn`). With `other` it's another make of treadmill instead.
@MainActor
public final class SimulatedPad: PadTransport {
    public weak var client: PadClient?

    /// A treadmill that isn't an R3: plain FTMS, with no handle, no Supplement channel, and STOP taken while moving.
    public struct Other {
        public var range = SpeedRange(minKmh: 1, maxKmh: 20, stepKmh: 0.1)
        /// How it takes a PAUSE.
        public enum Pause { case works, refused, ignored }
        public var pause = Pause.works
        public var sendsDistance = true, sendsSteps = false
        /// Splits each reading in two, with More Data set on the first.
        public var splitReadings = false
        /// Sends nothing while the belt is still.
        public var quietAtRest = false
        /// START only works from its own button.
        public var refusesStart = false
        /// Nil: it has no incline.
        public var incline: InclineRange?
        /// Whether apps can set the incline, and what it really does with the command.
        public var inclineSettable = true, refusesIncline = false
        /// Leaves the incline out of its readings: always, or while the belt is flat.
        public enum InclineReadings { case always, notWhenFlat, never }
        public var inclineReadings = InclineReadings.always
        public init() {}
        /// With everything the apps can use.
        public static var withIncline: Other { var o = Other(); o.incline = InclineRange(); return o }
    }
    public let other: Other?
    public var kind: PadKind { other == nil ? .r3 : .generic }

    /// 12 km/h with the handle up, 6 with it down.
    public var handleUp = true { didSet { if targetKmh > limit { targetKmh = limit } } }
    /// Someone is walking on the belt, so the foot sensor counts distance, steps and kcal.
    public var someoneOn = true
    /// Carry out this many of the next commands with each opcode, but lose the reply.
    public var dropReplies: [UInt8: Int] = [:]
    /// Lose this many of the next commands with each opcode altogether.
    public var ignoreCommands: [UInt8: Int] = [:]
    /// Every command it was sent, in order.
    public private(set) var log: [[UInt8]] = []

    public private(set) var speedKmh = 0.0
    public private(set) var targetKmh = 0.0
    public private(set) var inclinePct = 0.0
    private var targetIncline = 0.0
    private enum State { case idle, countdown(until: Date), running, pausing, paused }
    private var state = State.idle
    private var linked = false
    private var held = false
    private var controlled = false
    private var distance = 0.0, steps = 0.0, kcal = 0.0, elapsed = 0.0
    private var lastTick = Date.distantPast
    private var lastFrame = Date.distantPast
    private var loop: Task<Void, Never>?
    /// Seconds after connecting before any telemetry arrives. The real pad has taken 40.
    public var silence = 0.0
    private var limit: Double { other?.range.maxKmh ?? (handleUp ? 12 : 6) }
    private var slowest: Double { other?.range.minKmh ?? 1 }

    public init(_ other: Other? = nil) { self.other = other }
    deinit { loop?.cancel() }

    public func open() {
        lastTick = PadTime.now
        link()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await PadTime.sleep(0.25)
                self?.tick()
            }
        }
    }

    private func link() {
        guard !held else { return }
        linked = true
        controlled = false
        client?.linkUp()
        guard silence > 0 else { frame(); client?.connectionReady(); return }
        Task { [weak self] in
            await PadTime.sleep(self?.silence ?? 0)
            guard let self, self.linked else { return }
            self.frame()
            self.client?.connectionReady()
        }
    }

    /// Drop the Bluetooth link for `seconds`. The belt carries on, as the real one does.
    public func disconnect(for seconds: Double) {
        guard linked else { return }
        linked = false
        client?.disconnected()
        Task { [weak self] in
            await PadTime.sleep(seconds)
            guard let self, !self.linked else { return }
            self.link()
        }
    }

    /// The remote's stop button.
    public func remoteStop() { if case .running = state { state = .pausing } }
    /// The remote's + and −.
    public func remoteSpeed(_ kmh: Double) { if case .running = state { targetKmh = min(max(kmh, slowest), limit) } }

    /// The treadmill's own incline buttons.
    public func ownIncline(_ pct: Double) { if let r = other?.incline { targetIncline = r.nearest(pct) } }

    public func setHeld(_ on: Bool) {
        held = on
        if on {
            linked = false
            client?.disconnected()
        } else if !linked {
            link()
        }
    }

    public func lookNow() { if !linked { link() } }
    public func reconnect() { disconnect(for: 3) }

    private var range: [UInt8] {
        let r = other?.range ?? SpeedRange()
        return [r.minKmh, r.maxKmh, r.stepKmh].flatMap { v -> [UInt8] in
            let i = Int((v * 100).rounded())
            return [UInt8(i & 0xFF), UInt8(i >> 8)]
        }
    }

    /// Someone presses the treadmill's own Start button.
    public func ownStart() { state = .countdown(until: PadTime.now.addingTimeInterval(3)) }

    public func read(_ characteristic: String) {
        if characteristic == R3.uuid(R3.speedRange) { notify(range, R3.speedRange) }
        if characteristic == R3.uuid(R3.inclineRange) {
            let r = other?.incline ?? InclineRange(minPct: 0, maxPct: 0, stepPct: 0)
            notify([r.minPct, r.maxPct, r.stepPct].flatMap { Self.sint16($0 * 10) }, R3.inclineRange)
        }
        if characteristic == R3.uuid(R3.feature) {
            let canSet: UInt8 = other.map { $0.incline != nil && $0.inclineSettable } == true ? 0x03 : 0x01
            notify([0x44, 0x12, 0, 0, canSet, 0, 0, 0], R3.feature)
        }
    }

    private static func sint16(_ v: Double) -> [UInt8] {
        let i = UInt16(bitPattern: Int16(clamping: Int(v.rounded())))
        return [UInt8(i & 0xFF), UInt8(i >> 8)]
    }

    /// Notifications arrive a moment after the write, never inside it.
    private func notify(_ b: [UInt8], _ characteristic: String) {
        Task { [weak self] in
            await PadTime.sleep(0.05)
            guard let self, self.linked else { return }
            self.client?.received(Data(b), from: R3.uuid(characteristic))
        }
    }

    public func write(_ data: Data, to characteristic: String) {
        guard linked else { return }
        let b = [UInt8](data)
        if characteristic == R3.supplementWrite { if other == nil { supplement(b) }; return }
        guard characteristic == R3.uuid(R3.controlPoint), let op = b.first else { return }
        log.append(b)
        if take(&ignoreCommands, op) { return }
        let result = perform(op, b)
        if take(&dropReplies, op) { return }
        notify([R3.opResponse, op, result], R3.controlPoint)
    }

    private func take(_ d: inout [UInt8: Int], _ op: UInt8) -> Bool {
        guard let n = d[op], n > 0 else { return false }
        d[op] = n - 1
        return true
    }

    private func perform(_ op: UInt8, _ b: [UInt8]) -> UInt8 {
        if op == R3.opRequestControl { controlled = true; return R3.resultSuccess }
        guard controlled else { return R3.resultNoControl }
        if let other {
            switch (op, state) {
            case (R3.opStartResume, _) where other.refusesStart:
                return R3.resultFailed
            case (R3.opStopPause, _) where b.count >= 2 && b[1] == 0x02 && other.pause != .works:
                return other.pause == .ignored ? R3.resultSuccess : 0x02
            case (R3.opStopPause, .running) where b.count >= 2 && b[1] == 0x01:
                state = .pausing
                return R3.resultSuccess
            case (R3.opSetTargetIncline, _) where b.count >= 3 && other.incline != nil && other.inclineSettable && !other.refusesIncline:
                targetIncline = Double(Int16(truncatingIfNeeded: Int(b[1]) | Int(b[2]) << 8)) / 10
                return R3.resultSuccess
            default: break
            }
        }
        switch (op, state) {
        case (R3.opStartResume, .idle), (R3.opStartResume, .paused):
            state = .countdown(until: PadTime.now.addingTimeInterval(4))
            notify([0x03, R3.trainingCountdown, 0x33, 0, 0, 0], R3.trainingStatus)
        case (R3.opSetTargetSpeed, .running) where b.count >= 3:
            targetKmh = min(max(Double(Int(b[1]) | Int(b[2]) << 8) / 100, slowest), limit)
        case (R3.opStopPause, .running) where b.count >= 2 && b[1] == 0x02:
            state = .pausing
        case (R3.opStopPause, .pausing) where b.count >= 2 && b[1] == 0x02:
            break
        case (R3.opStopPause, .paused) where b.count >= 2 && b[1] == 0x01:
            state = .idle
            distance = 0; steps = 0; kcal = 0; elapsed = 0
            notify([0x01, R3.trainingIdle], R3.trainingStatus)
        default:
            return R3.resultFailed
        }
        return R3.resultSuccess
    }

    private func supplement(_ b: [UInt8]) {
        switch b.first {
        case 0x71: notify([UInt8](R3.suppFrame(cmd: 0x71, flags: 0x80, payload: [0])), R3.supplementNotify)
        case 0x72: notify([UInt8](R3.suppFrame(cmd: 0x72, flags: 0x80, payload: [7, 0, UInt8(limit * 10), 0, 9, 0, handleUp ? 13 : 5, 0])), R3.supplementNotify)
        default: break
        }
    }

    private func tick() {
        let now = PadTime.now
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        switch state {
        case let .countdown(until) where now >= until:
            state = .running
            targetKmh = slowest
            speedKmh = slowest
            notify([0x01, R3.trainingRunning], R3.trainingStatus)
            frame()
        case .running:
            let step = 3.7 * dt
            speedKmh += min(max(targetKmh - speedKmh, -step), step)
        case .pausing:
            speedKmh = max(0, speedKmh - max(speedKmh / 5, 1) * dt * 2)
            if speedKmh < 0.3 {
                speedKmh = 0
                state = .paused
                notify([0x01, R3.trainingPaused], R3.trainingStatus)
                frame()
            }
        default: break
        }
        inclinePct += min(max(targetIncline - inclinePct, -0.5 * dt), 0.5 * dt)
        guard speedKmh > 0 else { return }
        elapsed += dt
        if someoneOn {
            distance += speedKmh / 3.6 * dt
            steps += (speedKmh < 7 ? 1.4 + speedKmh * 0.06 : 2.4 + (speedKmh - 7) * 0.04) * dt
            kcal += speedKmh * 0.018 * dt
        }
        if now.timeIntervalSince(lastFrame) >= 0.95 { frame() }
    }

    /// One Treadmill Data frame, in the pad's layout (flags 0x2484).
    private func frame() {
        lastFrame = PadTime.now
        func le(_ v: Double, _ n: Int) -> [UInt8] {
            let i = Int(v.rounded(.down))
            return (0..<n).map { UInt8((i >> (8 * $0)) & 0xFF) }
        }
        if let other { frame(other, le); return }
        var b: [UInt8] = [0x84, 0x24]
        b += le((speedKmh * 100).rounded(), 2)
        b += le((distance / 10).rounded(.down) * 10, 3)
        b += le(kcal, 2)
        b += [0, 0, 0]
        b += le(elapsed, 2)
        b += le(steps, 3)
        notify(b, R3.treadmillData)
    }

    private func frame(_ o: Other, _ le: (Double, Int) -> [UInt8]) {
        if o.quietAtRest, speedKmh == 0, elapsed == 0 { return }
        let speed = le((speedKmh * 100).rounded(), 2)
        var flags = 0x0080 | 0x0400
        var rest: [UInt8] = []
        if o.sendsDistance { flags |= 0x0004; rest += le(distance, 3) }
        if o.incline != nil, o.inclineReadings == .always || (o.inclineReadings == .notWhenFlat && abs(inclinePct) >= 0.05) {
            flags |= 0x0008
            rest += Self.sint16(inclinePct * 10) + [0xFF, 0x7F]
        }
        rest += le(kcal, 2) + [0, 0, 0] + le(elapsed, 2)
        if o.sendsSteps { flags |= 0x2000; rest += le(steps, 3) }
        if o.splitReadings {
            flags |= 0x0001
            notify([UInt8(flags & 0xFF), UInt8(flags >> 8)] + rest, R3.treadmillData)
            notify([0, 0] + speed, R3.treadmillData)
        } else {
            notify([UInt8(flags & 0xFF), UInt8(flags >> 8)] + speed + rest, R3.treadmillData)
        }
    }
}
