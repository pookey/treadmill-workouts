import XCTest
@testable import PadKit

/// Repeatable noise.
private struct Dice: RandomNumberGenerator {
    var s: UInt64 = 42
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Roughly normal, with a spread of 1.
    mutating func wobble() -> Double { (0..<12).reduce(-6) { t, _ in t + Double.random(in: 0..<1, using: &self) } }
}

@MainActor
final class OutdoorRunnerTests: XCTestCase {
    final class Strap: HeartRateSource { var current: Int? = 140 }
    final class Link: SessionLink {
        let deviceName = "Link"
        var peerName: String?, pairedName: String?
        var sent: [LiveMessage] = []
        var onMessage: ((LiveMessage) -> Void)?
        var onPeerChange: (() -> Void)?
        func pairingChanged() {}
        func send(_ m: LiveMessage) { sent.append(m) }
    }
    final class Heard: CueOutput {
        var cues: [Cue] = []
        var batches: [[Cue]] = []
        func play(_ c: [Cue], workout: Workout) { cues += c; if !c.isEmpty { batches.append(c) } }
        func stop() {}
        var nudges: [PaceHint] { cues.compactMap { if case let .nudge(h) = $0 { h } else { nil } } }
        var said: [String] { cues.compactMap { if case let .say(s) = $0 { s } else { nil } } }
    }

    /// Somebody running east from 0°, 0° with a phone, on a clock of their own.
    @MainActor
    final class Runner {
        let r: OutdoorRunner
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var x = 0.0
        /// Metres run while the clock was running.
        var counted = 0.0
        var speed: (OutdoorRunner) -> Double = { ($0.target ?? 10) }
        private var v = 0.0
        var noise = 0.0, doppler = true, gps = true
        private var dice = Dice(), driftX = 0.0, driftY = 0.0, n = 0

        init(_ r: OutdoorRunner) {
            self.r = r
            r.drive { [unowned self] in now }
        }

        func point() -> GeoPoint {
            GeoPoint(t: now.addingTimeInterval(-0.2), lat: driftY / 111_195, lon: (x + driftX) / 111_195, alt: 20, hAcc: 6, vAcc: 8)
        }

        /// Half a second at a time: the runner's legs, then the timer, and a reading every second.
        func go(_ seconds: Double, ticking: Bool = true, until: () -> Bool = { false }) {
            for _ in 0..<Int(seconds * 2) where !until() {
                now += 0.5
                v += (speed(r) / 3.6 - v) * 0.25  // a few seconds to change speed
                x += v * 0.5
                if r.state == .running { counted += v * 0.5 }
                n += 1
                if gps, n % 2 == 0 {
                    // GPS wanders slowly, with a little jitter on top.
                    driftX = driftX * 0.97 + dice.wobble() * noise * 0.24
                    driftY = driftY * 0.97 + dice.wobble() * noise * 0.24
                    var p = point()
                    p.lon += dice.wobble() * noise * 0.15 / 111_195
                    p.lat += dice.wobble() * noise * 0.15 / 111_195
                    r.add([p], speedMps: doppler ? max(0, v + dice.wobble() * noise * 0.06) : -1)
                }
                if ticking { r.tick() }
            }
        }
    }

    private var dir: URL!
    private var link: Link!
    private var heard: Heard!

    override func setUp() async throws {
        await MainActor.run {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("outdoor-\(UUID().uuidString)")
            link = Link()
            heard = Heard()
        }
    }
    override func tearDown() async throws {
        await MainActor.run { PadTime.scale = 1; try? FileManager.default.removeItem(at: dir) }
    }

    private func make(_ w: Workout) -> OutdoorRunner {
        OutdoorRunner(workout: w, device: "iPhone", hr: Strap(), link: link, cues: heard, outDir: dir)
    }
    private func make(_ steps: [Step], threshold: Double? = 12) -> OutdoorRunner {
        make(Workout(name: "Out", steps: steps, thresholdKmh: threshold))
    }
    private var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] }
    private func isStarted(_ c: Cue) -> Bool { if case .stepStarted = c { true } else { false } }

    private let intervals = [Step(120, 7, 9, "Warm up"), Step(240, 12.7, nil, "Hard"), Step(120, 6.5, nil, "Easy"),
                             Step(240, 12.7, nil, "Hard"), Step(120, 8, 6, "Cool down")]

    // MARK: Whole workouts

    func testWholeWorkoutOnPace() async throws {
        let r = make(intervals)
        var session: HealthSession?, statuses: [LiveStatus] = [], states: [OutdoorRunner.State] = []
        r.onSession = { session = $0; return "Saved" }
        r.onStatus = { statuses.append($0) }
        r.onState = { states.append($0) }
        let me = Runner(r)
        me.noise = 3
        me.speed = { $0.state == .running ? $0.target ?? 0 : 0 }
        me.go(5)
        XCTAssertNil(r.warning)
        XCTAssertEqual(r.accuracyM, 6)
        await r.start()
        XCTAssertEqual(r.state, .starting)
        me.go(1000) { r.state == .done }
        await r.end()

        XCTAssertEqual(r.state, .done)
        XCTAssertEqual(states, [.starting, .running, .finishing, .done])
        XCTAssertEqual(r.clock, 840)
        XCTAssertEqual(r.movingSeconds, 840, accuracy: 0.01)
        XCTAssertEqual(r.distanceM, me.counted, accuracy: me.counted * 0.02)
        XCTAssertEqual(heard.nudges, [], "on pace the whole way")
        XCTAssertEqual(Array(heard.cues.prefix(5)), [
            .say("First: Warm up, 2 minutes, building from 8 minutes 34 to 6 minutes 40 per kilometre"),
            .countdown(3), .countdown(2), .countdown(1), .stepStarted(0)])
        XCTAssertEqual(heard.cues.filter(isStarted), (0...5).map { .stepStarted($0) })
        XCTAssertTrue(heard.said.contains("Next: Hard, 4 minutes at 4 minutes 43 per kilometre"))
        XCTAssertTrue(heard.said.contains("Next: Easy, 2 minutes, walk or jog"))

        // About once a second.
        XCTAssertEqual(Double(statuses.count), 845, accuracy: 15)
        XCTAssertTrue(statuses.allSatisfy { $0.outdoor == true && $0.countsSteps == false && $0.device == "iPhone" })
        XCTAssertEqual(statuses.last?.state, "done")
        XCTAssertTrue(link.sent.contains(.workoutStarted(sessionID: r.sessionID, name: "Out", run: true, outdoor: true)))
        XCTAssertEqual(link.sent.last, .controller(device: "iPhone", sessionID: nil))
        XCTAssertEqual(link.sent.filter { $0 == .workoutEnded(sessionID: r.sessionID) }.count, 1)
        XCTAssertTrue(link.sent.contains { if case .pad = $0 { true } else { false } })

        let s = try XCTUnwrap(session)
        XCTAssertEqual(s.id, r.sessionID)
        XCTAssertEqual(s.outdoor, true)
        XCTAssertEqual(s.activeSeconds, 840, accuracy: 1)
        XCTAssertEqual(s.distanceM, r.distanceM, accuracy: 5)
        XCTAssertEqual(Double(s.route?.count ?? 0), 840, accuracy: 20)
        XCTAssertEqual(s.laps.map { $0.end.timeIntervalSince($0.start) }.map { ($0 * 10).rounded() / 10 }, [120, 240, 120, 240, 120])
        XCTAssertEqual(r.healthNote, "Saved")
        XCTAssertEqual(files.filter { $0.hasSuffix(".fit") }.count, 1)
        XCTAssertFalse(files.contains(OutdoorRunner.journalURL(in: dir).lastPathComponent))
        XCTAssertGreaterThan(r.route.count, 500)
        XCTAssertEqual(Double(r.trace.count), 840, accuracy: 10)
        XCTAssertEqual(Double(r.kcal), 75 * r.distanceM / 1000 * 0.95, accuracy: 12)
    }

    func testOffPaceIsNudged() async {
        let r = make(intervals)
        let me = Runner(r)
        me.noise = 3
        // Too slow for the first half of each hard one, and dawdling through the easy ones.
        me.speed = { r in
            guard r.state == .running, let t = r.target else { return 0 }
            let (i, into) = r.workout.locate(r.clock)
            if i == 1 || i == 3 { return into < 100 ? 11 : 12.7 }
            return t * 0.7
        }
        await r.start()
        me.go(123 + 60)
        XCTAssertEqual(r.hint, .faster)
        XCTAssertEqual(r.liveStatus.paceHint, .faster)
        me.go(1000) { r.state == .done }
        XCTAssertEqual(heard.nudges.filter { $0 == .slower }, [])
        XCTAssertEqual(heard.nudges.filter { $0 == .onPace }.count, 2)
        XCTAssertEqual(heard.nudges.first, .faster)
        XCTAssertTrue((2...6).contains(heard.nudges.filter { $0 == .faster }.count), "\(heard.nudges)")
    }

    func testShortIntervalsAreLeftAlone() async {
        let r = make((0..<10).flatMap { _ in [Step(30, 14, nil, "Hard"), Step(15, 7, nil, "Easy")] })
        let me = Runner(r)
        me.noise = 3
        me.speed = { _ in 10 }
        await r.start()
        me.go(1000) { r.state == .done }
        XCTAssertEqual(r.state, .done)
        XCTAssertEqual(heard.nudges, [])
    }

    func testPauseCountsNothing() async throws {
        let r = make([Step(300, 12)])
        let me = Runner(r)
        me.speed = { _ in 12 }
        await r.start()
        me.go(63)
        let before = r.distanceM, clock = r.clock
        r.pause()
        XCTAssertEqual(r.state, .paused)
        me.go(120)  // carries on running, and turns up 400 m away
        XCTAssertEqual(r.distanceM, before)
        XCTAssertEqual(r.clock, clock, accuracy: 0.01)
        XCTAssertEqual(r.speedKmh, 0)
        XCTAssertNil(r.hint)
        let places = r.route.count
        await r.start()
        XCTAssertEqual(r.state, .running, "at once")
        me.go(60)
        XCTAssertEqual(r.distanceM - before, 200, accuracy: 8)
        XCTAssertGreaterThan(r.route.count, places)
        XCTAssertEqual(r.distanceM, me.counted, accuracy: 15)
        XCTAssertEqual(r.movingSeconds, 120, accuracy: 0.6)
        await r.end()
    }

    func testTunnel() async {
        for doppler in [true, false] {
            heard = Heard()
            let r = make([Step(600, 12)])
            let me = Runner(r)
            me.noise = 2
            me.doppler = doppler
            me.speed = { _ in 12 }
            me.go(5)
            await r.start()
            me.go(100)
            XCTAssertNil(r.warning)
            me.gps = false
            let before = r.distanceM
            me.go(12)
            XCTAssertNil(r.accuracyM)
            XCTAssertNil(r.warning)
            me.go(48)
            XCTAssertEqual(r.warning, "No GPS: pace and distance are on hold")
            XCTAssertEqual(r.speedKmh, 0)
            XCTAssertEqual(r.distanceM, before)
            me.gps = true
            me.go(60)
            XCTAssertNil(r.warning)
            XCTAssertEqual(r.distanceM, me.counted, accuracy: me.counted * 0.05, "a straight line through it")
            XCTAssertEqual(r.speedKmh, 12, accuracy: 1.5)
            XCTAssertEqual(heard.nudges, [])
            await r.end()
        }
    }

    // MARK: GPS

    func testDistanceFromPositionsAlone() async {
        let r = make([Step(1200, 11)])
        let me = Runner(r)
        me.noise = 4
        me.doppler = false
        me.speed = { _ in 11 }
        await r.start()
        me.go(1100)
        XCTAssertEqual(r.distanceM, me.counted, accuracy: me.counted * 0.05)
        XCTAssertEqual(r.speedKmh, 11, accuracy: 2)
        await r.end()
    }

    func testStandingStillAddsNothing() async {
        for doppler in [true, false] {
            let r = make([Step(1200, 6)])
            let me = Runner(r)
            me.noise = 4
            me.doppler = doppler
            me.speed = { _ in 0 }
            await r.start()
            me.go(600)
            XCTAssertLessThan(r.distanceM, doppler ? 60 : 100, "in ten minutes")
            XCTAssertLessThan(r.speedKmh, 2)
            await r.end()
        }
    }

    func testBadReadings() async {
        let r = make([Step(600, 12)])
        let me = Runner(r)
        me.speed = { _ in 12 }
        await r.start()
        me.go(60)
        let route = r.route.count
        // Elsewhere, invalid, too vague, old, from the future.
        for change: (inout GeoPoint) -> Void in [{ $0.lon += 0.01 }, { $0.hAcc = -1 }, { $0.hAcc = 80 }, { $0.t -= 30 }, { $0.t += 60 }] {
            me.now += 0.1
            var p = me.point()
            change(&p)
            r.add([p], speedMps: 3)
        }
        XCTAssertEqual(r.route.count, route)
        // Vague: on the map, not in the distance.
        me.now += 0.1
        var p = me.point()
        p.hAcc = 40
        p.lon += 30 / 111_195
        let before = r.distanceM
        r.add([p], speedMps: -1)
        XCTAssertEqual(r.distanceM, before)
        me.go(60)
        XCTAssertEqual(r.distanceM, me.counted, accuracy: 15)
        await r.end()
    }

    func testAWrongFirstPlaceIsForgotten() async {
        var t = GpsTracker()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(t.add(GeoPoint(t: t0, lat: 0.01, lon: 0), speed: 3))
        for i in 1...100 {
            _ = t.add(GeoPoint(t: t0.addingTimeInterval(Double(i)), lat: 0, lon: Double(i) * 3 / 111_195), speed: 3)
        }
        XCTAssertEqual(t.distanceM, 300, accuracy: 6)
    }

    /// Accuracy that comes and goes doesn't cost distance: the speed is still good.
    func testWaveringAccuracy() async {
        // (seconds, accuracy) in turn; nil is no reading at all.
        let patterns: [[(Int, Double?)]] = [[(2, 22), (6, 30)], [(4, 20), (6, 30)], [(3, 15), (10, 28)], [(50, 15), (10, nil)]]
        for v in [3.0, 0] {
            for p in patterns {
                let cycle = p.flatMap { Array(repeating: $0.1, count: $0.0) }
                var t = GpsTracker(), dice = Dice()
                for i in 0...600 {
                    guard let acc = cycle[i % cycle.count] else { continue }
                    let off = acc / 6
                    let g = GeoPoint(t: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)), lat: dice.wobble() * off / 111_195,
                                     lon: (Double(i) * v + dice.wobble() * off) / 111_195, hAcc: acc)
                    XCTAssertTrue(t.add(g, speed: max(0, v + (v > 0 ? dice.wobble() * 0.2 : 0))))
                }
                XCTAssertEqual(t.distanceM, 600 * v, accuracy: v > 0 ? 54 : 5, "\(p)")
            }
        }
    }

    /// Longer than the speed can be trusted for: the straight line is added when it's back.
    func testSpeedBackAfterALongGap() async {
        var t = GpsTracker()
        for i in Array(0...100) + Array(140...200) {
            _ = t.add(GeoPoint(t: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)), lat: 0, lon: Double(i) * 3 / 111_195, hAcc: 30), speed: 3)
        }
        XCTAssertEqual(t.distanceM, 600, accuracy: 3)
    }

    func testSpeedFollowsAnIntervalWithinSeconds() async {
        let r = make([Step(60, 7), Step(240, 13)])
        let me = Runner(r)
        me.noise = 2
        await r.start()
        me.go(3 + 59)
        XCTAssertEqual(r.speedKmh, 7, accuracy: 0.6)
        me.go(16)
        XCTAssertEqual(r.speedKmh, 13, accuracy: 0.8)
        await r.end()
    }

    func testReadingsInBatches() async {
        let r = make([Step(300, 12)])
        let me = Runner(r)
        me.gps = false
        me.speed = { _ in 12 }
        await r.start()
        me.go(3)
        for _ in 0..<10 {
            var batch: [GeoPoint] = []
            for _ in 0..<10 { me.go(1); batch.append(me.point()) }
            r.add(batch, speedMps: 3.33)
        }
        XCTAssertEqual(r.distanceM, me.counted, accuracy: 25)
        XCTAssertGreaterThan(r.route.count, 90)
        await r.end()
    }

    // MARK: The Watch

    func testMeasuredDistanceWins() async {
        let r = make([Step(300, 10)])
        let me = Runner(r)
        me.gps = false
        me.speed = { _ in 10 }
        XCTAssertEqual(r.warning, "Finding GPS…")
        await r.start()
        XCTAssertEqual(r.warning, "Finding GPS…")
        me.go(3)
        for _ in 0..<20 { me.go(3); r.measured(distanceM: me.counted); r.measured(steps: Int(me.counted)); r.measured(kcal: me.counted / 10) }
        XCTAssertNil(r.warning)
        XCTAssertEqual(r.distanceM, me.counted, accuracy: 0.1)
        XCTAssertEqual(r.speedKmh, 10, accuracy: 0.5)
        XCTAssertEqual(r.kcal, Int(me.counted / 10))
        XCTAssertEqual(r.steps, Int(me.counted))
        XCTAssertEqual(r.liveStatus.countsSteps, true)
        XCTAssertEqual(Double(r.liveStatus.cadence), 167, accuracy: 15)
        let d = r.distanceM
        me.gps = true  // GPS adds nothing on top
        me.go(5)
        XCTAssertEqual(r.distanceM, d)
        r.pause()
        r.measured(distanceM: d + 2)  // the last bit, just after
        XCTAssertEqual(r.distanceM, d + 2, accuracy: 0.01)
        me.go(20)
        r.measured(distanceM: d + 50)
        XCTAssertEqual(r.distanceM, d + 2, accuracy: 0.01)
        await r.start()
        r.measured(distanceM: d + 60)
        XCTAssertEqual(r.distanceM, d + 12, accuracy: 0.01)
        await r.end()
    }

    // MARK: Asleep in the background

    func testReadingsMoveTheClockOnWhenTheTimerStalls() async {
        let r = make([Step(60, 10), Step(60, 12)])
        let me = Runner(r)
        await r.start()
        me.go(33, ticking: false)
        XCTAssertEqual(r.state, .running)
        XCTAssertEqual(r.clock, 30, accuracy: 3)
        me.go(200, ticking: false) { r.state == .done }
        XCTAssertEqual(r.state, .done)
        XCTAssertEqual(r.movingSeconds, 120, accuracy: 0.01)
    }

    func testALongSleep() async throws {
        let r = make([Step(60, 10, nil, "One"), Step(60, 12, nil, "Two"), Step(60, 10, nil, "Three"), Step(200, 12, nil, "Four")])
        var session: HealthSession?
        r.onSession = { session = $0; return nil }
        let me = Runner(r)
        await r.start()
        me.go(33)
        let n = heard.batches.count
        me.gps = false
        me.go(170, ticking: false)
        me.gps = true
        me.go(1)
        XCTAssertEqual(r.clock, 201, accuracy: 1.5)
        XCTAssertEqual(heard.batches.count, n + 1)
        XCTAssertEqual(heard.batches.last?.first, .stepStarted(3))
        XCTAssertEqual(heard.batches.last?.count, 2)
        XCTAssertTrue(heard.said.last?.hasPrefix("Four, 3 minutes") == true, heard.said.last ?? "")
        await r.end()
        let lengths = try XCTUnwrap(session).laps.map { $0.end.timeIntervalSince($0.start) }
        XCTAssertEqual(lengths.count, 4)
        for l in lengths.prefix(3) { XCTAssertEqual(l, 60, accuracy: 0.1) }
    }

    /// Woken hours later by the timer, a reading, the Watch's distance or End: it was over when the clock ran out.
    func testSleepingPastTheEnd() async throws {
        for wake in 0..<4 {
            let r = make([Step(60, 10), Step(60, 12)])
            var session: HealthSession?
            r.onSession = { session = $0; return nil }
            let me = Runner(r)
            me.gps = wake != 2
            await r.start()
            me.go(63)
            if wake == 2 { r.measured(distanceM: 200) }
            let start = me.now.addingTimeInterval(-60), before = r.distanceM
            me.now += 3 * 3600
            me.x += 5000
            switch wake {
            case 0: r.tick()
            case 1: r.add([me.point()], speedMps: 3)
            case 2: r.measured(distanceM: 200 + 180 * 180)
            default: break
            }
            await r.end()
            XCTAssertEqual(r.state, .done)
            XCTAssertEqual(r.movingSeconds, 120, accuracy: 0.01)
            XCTAssertEqual(heard.cues.last, .stepStarted(2))
            let s = try XCTUnwrap(session)
            XCTAssertEqual(s.end.timeIntervalSince(start), 120, accuracy: 0.1, "woken by \(wake)")
            XCTAssertEqual(s.laps.map { $0.end.timeIntervalSince($0.start).rounded() }, [60, 60])
            XCTAssertEqual(r.distanceM, wake == 2 ? 380 : before, accuracy: 1)
        }
    }

    func testEndedFromALongPause() async throws {
        let r = make([Step(600, 10)])
        var session: HealthSession?
        r.onSession = { session = $0; return nil }
        let me = Runner(r)
        await r.start()
        me.go(103)
        r.pause()
        me.now += 7200
        await r.end()
        let s = try XCTUnwrap(session)
        XCTAssertEqual(s.end.timeIntervalSince(s.start), 100, accuracy: 0.6)
    }

    // MARK: Buttons

    func testSkipRepeatAndCoolDown() async {
        let r = make(intervals)
        let me = Runner(r)
        r.skip()
        XCTAssertEqual(r.clock, 0, "not before the start")
        await r.start()
        me.go(33)
        r.skip()
        XCTAssertEqual(r.clock, 120)
        XCTAssertEqual(Array(heard.cues.suffix(2)), [.stepStarted(1), .say("Hard, 4 minutes at 4 minutes 43 per kilometre")])
        me.go(50)
        r.repeatStep()
        XCTAssertEqual(r.clock, 120)
        XCTAssertEqual(r.movingSeconds, 80, accuracy: 0.6)
        XCTAssertTrue(r.canCoolDown)
        await r.perform(.coolDown)
        XCTAssertEqual(r.clock, 720)
        XCTAssertFalse(r.canCoolDown)
        r.skip()
        XCTAssertEqual(r.state, .done)
        XCTAssertEqual(heard.cues.last, .stepStarted(5))
    }

    func testAdjust() async {
        let r = make(intervals)
        for _ in 0..<20 { r.adjust(up: true) }
        XCTAssertEqual(r.speedScale, 1.5)
        for _ in 0..<30 { r.adjust(up: false) }
        XCTAssertEqual(r.speedScale, 0.5)
        for _ in 0..<11 { r.adjust(up: true) }
        XCTAssertEqual(r.speedScale, 1.05)
        XCTAssertEqual(r.target ?? 0, 7.35, accuracy: 0.001)
        XCTAssertEqual(r.liveStatus.speedScale, 1.05)
        let me = Runner(r)
        await r.start()
        me.go(123)
        XCTAssertTrue(heard.said.contains("Next: Hard, 4 minutes at 4 minutes 30 per kilometre"), "\(heard.said)")
        await r.end()

        let free = make(.freeWalk(startKmh: 5))
        free.adjust(up: true)
        XCTAssertEqual(free.speedScale, 1)
        XCTAssertNil(free.target)
        XCTAssertFalse(free.canAdjust)
    }

    func testHoldClock() async {
        let r = make([Step(60, 10), Step(60, 12)])
        let me = Runner(r)
        await r.start()
        me.go(33)
        let c = r.clock
        r.holdClock = true
        me.go(8)
        XCTAssertEqual(r.clock, c)
        XCTAssertEqual(r.movingSeconds, 38, accuracy: 0.6)
        r.holdClock = false
        me.go(10)
        XCTAssertEqual(r.clock, c + 10, accuracy: 0.6)
        // Left open: it lets go by itself, also when the phone slept through that.
        r.holdClock = true
        me.go(15)
        XCTAssertFalse(r.holdClock)
        XCTAssertEqual(r.clock, c + 15, accuracy: 0.6)
        r.holdClock = true
        me.gps = false
        me.go(30, ticking: false)
        r.tick()
        XCTAssertFalse(r.holdClock)
        XCTAssertEqual(r.clock, c + 35, accuracy: 0.6)
        XCTAssertEqual(r.movingSeconds, 93, accuracy: 0.6)
        await r.end()
    }

    func testFreeGoals() async {
        let far = make(.freeWalk(startKmh: 5, goal: .metres(400)))
        var me = Runner(far)
        me.speed = { _ in 9 }
        await far.start()
        me.go(1000) { far.state == .done }
        XCTAssertEqual(far.state, .done)
        XCTAssertEqual(far.distanceM, 400, accuracy: 4)
        XCTAssertEqual(far.movingSeconds, 165, accuracy: 8)
        XCTAssertEqual(heard.nudges, [])
        XCTAssertEqual(heard.cues.last, .stepStarted(1))

        let long = make(.freeWalk(startKmh: 5, goal: .seconds(90)))
        me = Runner(long)
        await long.start()
        me.go(1000) { long.state == .done }
        XCTAssertEqual(long.state, .done)
        XCTAssertEqual(long.movingSeconds, 90, accuracy: 0.01)
    }

    func testHillsGoFlat() async {
        let r = make([Step(60, 8, nil, "", incline: 5)])
        XCTAssertFalse(r.workout.hasIncline)
        XCTAssertGreaterThan(r.target ?? 0, 8)
    }

    // MARK: Endings

    func testEndingBeforeTheClockStarts() async {
        let r = make(intervals)
        var handed = 0
        r.onSession = { _ in handed += 1; return nil }
        let me = Runner(r)
        await r.start()
        me.go(1)
        await r.end()
        await r.end()
        XCTAssertEqual(r.state, .done)
        me.go(10)
        XCTAssertEqual(r.state, .done)
        XCTAssertEqual(files, [])
        XCTAssertEqual(handed, 0)
        XCTAssertTrue(link.sent.contains(.workoutEnded(sessionID: r.sessionID)))
        await r.start()
        XCTAssertEqual(r.state, .done)
    }

    func testPausingTheCountdown() async {
        let r = make(intervals)
        let me = Runner(r)
        await r.start()
        me.go(1)
        r.pause()
        me.go(10)
        XCTAssertEqual(r.state, .paused)
        XCTAssertEqual(r.movingSeconds, 0)
        await r.start()
        XCTAssertEqual(r.state, .running)
        me.go(5)
        XCTAssertEqual(r.clock, 5, accuracy: 0.01)
        await r.end()
    }

    func testShortRunKeepsOnlyItsFile() async {
        let r = make(intervals)
        var handed = 0
        r.onSession = { _ in handed += 1; return nil }
        let me = Runner(r)
        await r.start()
        me.go(33)
        await r.end()
        XCTAssertEqual(handed, 0)
        XCTAssertEqual(files.count, 1)
    }

    func testEndingTwiceAndShutdown() async {
        let r = make(intervals)
        var handed = 0
        r.onSession = { _ in handed += 1; try? await Task.sleep(nanoseconds: 5_000_000); return "Kept" }
        let me = Runner(r)
        await r.start()
        me.go(100)
        XCTAssertTrue(files.contains(OutdoorRunner.journalURL(in: dir).lastPathComponent))
        async let a: Void = r.end()
        async let b: Void = r.shutdown()
        async let c: Void = r.end()
        _ = await (a, b, c)
        await r.shutdown()
        XCTAssertEqual(handed, 1)
        XCTAssertEqual(r.healthNote, "Kept")
        XCTAssertEqual(files.count, 1)

        let idle = make(intervals)
        await idle.shutdown()
        XCTAssertEqual(idle.state, .ready)
    }

    func testACrashLosesLittle() async throws {
        let r = make(intervals)
        let me = Runner(r)
        await r.start()
        me.go(203)
        let back = try XCTUnwrap(SessionJournal.recover(OutdoorRunner.journalURL(in: dir)))
        XCTAssertEqual(back.id, r.sessionID)
        XCTAssertEqual(back.activity.timerSeconds ?? 0, 200, accuracy: 2)
        XCTAssertEqual(back.activity.laps.count, 2)
        await r.end()
    }

    // MARK: On its own clock

    func testRunsByItself() async {
        PadTime.scale = 20
        let r = OutdoorRunner(workout: Workout(name: "Out", steps: [Step(6, 10), Step(6, 8)]), device: "Watch", hr: Strap(), link: nil,
                              cues: heard, outDir: dir)
        await r.start()
        XCTAssertEqual(r.state, .starting)
        let done = await PadTime.wait(60) { r.state == .done }
        XCTAssertTrue(done)
        XCTAssertEqual(r.movingSeconds, 12, accuracy: 0.01)
        XCTAssertEqual(heard.cues.filter { if case .countdown = $0 { false } else { isStarted($0) } }, [.stepStarted(0), .stepStarted(1), .stepStarted(2)])
    }

    func testTwoHours() async {
        let r = make([Step(7200, 10)])
        let me = Runner(r)
        me.noise = 3
        await r.start()
        let t = Date()
        me.go(7300) { r.state == .done }
        await r.end()
        XCTAssertEqual(r.state, .done)
        XCTAssertLessThanOrEqual(r.route.count, 7300)
        XCTAssertLessThanOrEqual(r.trace.count, 7300)
        XCTAssertLessThan(Date().timeIntervalSince(t), 60)
        print("two hours took", Date().timeIntervalSince(t))
    }
}
