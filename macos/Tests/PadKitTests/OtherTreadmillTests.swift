import XCTest
@testable import PadKit

/// Treadmills that aren't an R3: plain FTMS, with what the R3 has left out or done differently.
/// Time runs `scale` times faster than real, so the seconds below are belt seconds.
@MainActor
final class OtherTreadmillTests: XCTestCase {
    private final class Strap: HeartRateSource { var current: Int? }
    private final class Link: SessionLink {
        let deviceName = "Test"
        var peerName: String?
        var onMessage: ((LiveMessage) -> Void)?
        var onPeerChange: (() -> Void)?
        var pairedName: String? { nil }
        func pairingChanged() {}
        func send(_ m: LiveMessage) {}
    }
    private final class Quiet: CueOutput {
        func play(_ cues: [Cue], workout: Workout) {}
        func stop() {}
    }

    private var belt: SimulatedPad!
    private var pad: PadClient!
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("other-\(UUID().uuidString)")

    override func setUp() async throws { await MainActor.run { PadTime.scale = 20 } }
    override func tearDown() async throws {
        await MainActor.run {
            PadTime.scale = 1
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func connect(_ change: (inout SimulatedPad.Other) -> Void = { _ in }) async {
        var o = SimulatedPad.Other()
        change(&o)
        belt = SimulatedPad(o)
        pad = PadClient(transport: belt)
        await PadTime.sleep(1)
    }

    private func runner(_ w: Workout) -> WorkoutRunner {
        WorkoutRunner(workout: w, pad: pad, hr: Strap(), link: Link(), cues: Quiet(), outDir: dir)
    }
    private func runner(_ steps: Step...) -> WorkoutRunner { runner(Workout(name: "Test", steps: steps)) }

    private func until(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ pred: () -> Bool) async {
        await until(30, what, file: file, line: line, pred)
    }
    private func until(_ timeout: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line, _ pred: () -> Bool) async {
        let ok = await PadTime.wait(timeout, pred)
        XCTAssertTrue(ok, "timed out waiting for: \(what)", file: file, line: line)
    }
    private func at(_ v: Double) -> Bool { abs(pad.data.speedKmh - v) < 0.06 }

    // MARK: Speeds

    func testYourLimitHoldsOnAFasterTreadmill() async {
        await connect()
        XCTAssertEqual(pad.range.maxKmh, 20)
        XCTAssertEqual(pad.topSpeedKmh, 12, "not above 12 until you say so")
        XCTAssertFalse(pad.limited, "it has no handle to lift")
        XCTAssertEqual(FitnessTest.protocolWorkout(maxKmh: pad.topSpeedKmh).peakKmh, 12)
        pad.capKmh = 15
        XCTAssertEqual(pad.topSpeedKmh, 15)
        let r = runner(Step(300, 18))
        await r.start()
        await until("15 km/h") { self.at(15) }
        pad.capKmh = 10
        await until("down to a lower limit") { self.at(10) }
        await r.end()
        XCTAssertEqual(belt.speedKmh, 0)
    }

    func testSlowTreadmillKeepsItsOwnLimit() async {
        await connect { $0.range = SpeedRange(minKmh: 0.5, maxKmh: 6, stepKmh: 0.5) }
        XCTAssertEqual(pad.topSpeedKmh, 6)
        XCTAssertEqual(pad.clamped(3.7), 3.5)
        XCTAssertEqual(pad.clamped(0), 0.5)
        XCTAssertEqual(pad.clamped(9), 6)
        XCTAssertNil(runner(Step(60, 9)).warning)
    }

    func testStepsOfATenthOfAMile() async {
        let r = SpeedRange(minKmh: 0.8, maxKmh: 16, stepKmh: 0.16)
        XCTAssertEqual(r.nearest(5.5, top: 12), 5.44, accuracy: 0.001)
        XCTAssertLessThanOrEqual(r.nearest(12, top: 12), 12)
        XCTAssertEqual(r.nearest(0, top: 12), 0.8)
    }

    func testPlusAlwaysMovesTheBelt() async {
        await connect { $0.range = SpeedRange(minKmh: 0.8, maxKmh: 16, stepKmh: 0.16) }
        let r = runner(Workout.freeWalk(startKmh: 3))
        var last = r.freeKmh
        for _ in 0..<14 {
            r.adjust(up: true)
            XCTAssertGreaterThan(r.freeKmh, last)
            last = r.freeKmh
        }
        for _ in 0..<14 {
            r.adjust(up: false)
            XCTAssertLessThan(r.freeKmh, last)
            last = r.freeKmh
        }
    }

    func testNonsenseSpeedRangeIsIgnored() async {
        XCTAssertNil(SpeedRange(Data([0, 0, 0, 0, 0, 0])))
        XCTAssertNil(SpeedRange(Data([0xFF, 0xFF, 0xFF, 0xFF, 1, 0])))
        XCTAssertNil(SpeedRange(Data([1])))
        XCTAssertEqual(SpeedRange(Data([0x64, 0, 0xB0, 0x04, 0x0A, 0])), SpeedRange())
    }

    func testChangingTreadmillForgetsTheLastOnesLimits() async {
        await connect { $0.range = SpeedRange(minKmh: 0.5, maxKmh: 6, stepKmh: 0.5) }
        pad.machineChanged(SpeedRange(minKmh: 1, maxKmh: 16, stepKmh: 0.1))
        XCTAssertEqual(pad.topSpeedKmh, 12)
        XCTAssertEqual(pad.maxSpeedKmh, 12)
        pad.machineChanged(nil)
        XCTAssertEqual(pad.range, SpeedRange())
    }

    // MARK: Stopping

    private func stops(_ pause: SimulatedPad.Other.Pause, file: StaticString = #filePath, line: UInt = #line) async {
        await connect { $0.pause = pause }
        let r = runner(Step(300, 5))
        await r.start()
        await until("5 km/h", file: file, line: line) { self.at(5) }
        await r.pause()
        XCTAssertEqual(belt.speedKmh, 0, file: file, line: line)
        XCTAssertEqual(r.message, "", file: file, line: line)
        let walked = r.distanceM
        XCTAssertGreaterThan(walked, 0, file: file, line: line)
        await r.start()
        XCTAssertEqual(r.state, .running, "carries on after it", file: file, line: line)
        await until("5 km/h again", file: file, line: line) { self.at(5) }
        XCTAssertGreaterThanOrEqual(r.distanceM, walked, "even if the treadmill's own counters went back to 0", file: file, line: line)
        await r.end()
        XCTAssertEqual(belt.speedKmh, 0, file: file, line: line)
        XCTAssertEqual(r.state, .done, file: file, line: line)
    }

    func testPauses() async { await stops(.works) }
    func testStopsATreadmillThatRefusesPause() async { await stops(.refused) }
    func testStopsATreadmillThatIgnoresPause() async { await stops(.ignored) }

    func testPauseDuringTheCountdown() async {
        for pause in [SimulatedPad.Other.Pause.works, .refused, .ignored] {
            await connect { $0.pause = pause }
            let r = runner(Step(300, 5))
            let starting = Task { await r.start() }
            await PadTime.sleep(2)
            await r.pause()
            await starting.value
            await PadTime.sleep(8)
            XCTAssertEqual(belt.speedKmh, 0, "\(pause)")
            XCTAssertEqual(r.state, .paused, "\(pause)")
        }
    }

    func testStopsAfterADropout() async {
        await connect { $0.pause = .refused }
        let r = runner(Step(300, 5))
        await r.start()
        await until("5 km/h") { self.at(5) }
        belt.disconnect(for: 5)
        await until("stopped once it's back") { r.state == .paused && self.belt.speedKmh == 0 }
        await r.end()
    }

    func testStartRefused() async {
        await connect { $0.refusesStart = true }
        let r = runner(Step(300, 5))
        await r.start()
        XCTAssertEqual(r.state, .paused)
        XCTAssertTrue(r.message.contains("own button"), r.message)
        await PadTime.sleep(3)
        belt.ownStart()
        await until("the belt to start") { self.belt.speedKmh > 0 }
        await PadTime.sleep(2)
        await r.start()
        XCTAssertEqual(r.state, .running, r.message)
        await until("5 km/h") { self.at(5) }
        await r.end()
        XCTAssertEqual(belt.speedKmh, 0)
    }

    // MARK: Data

    func testNoStepCountDoesNotLookLikeSteppingOff() async {
        await connect()
        XCTAssertFalse(pad.countsSteps)
        let r = runner(Step(90, 5))
        await r.start()
        await until(120, "done") { r.state == .done || r.state == .paused }
        XCTAssertEqual(r.state, .done, r.message)
        XCTAssertEqual(r.steps, 0)
        XCTAssertGreaterThan(r.distanceM, 100)
        XCTAssertEqual(r.liveStatus.countsSteps, false)
    }

    func testSteppingOffIsNoticedWhenItCountsSteps() async {
        await connect { $0.sendsSteps = true }
        let r = runner(Step(300, 5))
        await r.start()
        await until("some steps") { r.steps > 10 }
        XCTAssertTrue(pad.countsSteps)
        belt.someoneOn = false
        await until("paused") { r.state == .paused && self.belt.speedKmh == 0 }
        await r.end()
    }

    func testReadingsInTwoParts() async {
        await connect { $0.splitReadings = true; $0.sendsSteps = true }
        var speeds: [Double] = []
        let r = runner(Step(30, 5))
        await r.start()
        await until("5 km/h") { self.at(5) }
        let was = pad.onData
        pad.onData = { speeds.append($0.speedKmh); was?($0) }
        await PadTime.sleep(8)
        XCTAssertGreaterThan(speeds.count, 3)
        XCTAssertTrue(speeds.allSatisfy { $0 > 4.9 }, "\(speeds): a part without a speed isn't a stopped belt")
        XCTAssertGreaterThan(r.distanceM, 0)
        XCTAssertGreaterThan(r.steps, 0)
        await r.end()
    }

    func testDistanceFromSpeedWhenItSendsNone() async {
        await connect { $0.sendsDistance = false }
        let r = runner(Step(60, 6))
        await r.start()
        await until(90, "done") { r.state == .done }
        XCTAssertEqual(Double(r.distanceM), 100, accuracy: 15)
    }

    func testNothingSentUntilTheBeltMoves() async {
        await connect { $0.quietAtRest = true }
        let r = runner(Step(40, 4))
        await r.start()
        XCTAssertEqual(r.state, .running, r.message)
        await until("4 km/h") { self.at(4) }
        await r.end()
        XCTAssertEqual(belt.speedKmh, 0)
    }

    func testMissingEnergyIsNotAHugeNumber() async {
        let td = TreadmillData.parse(Data([0x80, 0, 0xF4, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]))
        XCTAssertEqual(td?.speedKmh, 5)
        XCTAssertEqual(td?.kcal, 0)
    }

    func testLockedSpeedIsSaid() async {
        await connect()
        XCTAssertFalse(pad.speedLocked)
        pad.received(Data([0x44, 0x12, 0, 0, 0, 0, 0, 0]), from: R3.uuid(R3.feature))
        XCTAssertNotNil(runner(Step(60, 5)).warning)
    }

    func testThresholdNoteGoesByTheTestsOwnTopSpeed() async {
        let stages = [5.0, 6, 7, 8].map { FitnessTest.Stage(kmh: $0, heartRate: 60 + 10 * $0, vo2: 0) }
        func notes(_ top: Double) -> [String] {
            FitnessTest.estimate(stages: stages, maxHR: 230, restingHR: nil, notes: [], topKmh: top).notes.filter { $0.contains("top speed") }
        }
        XCTAssertEqual(notes(12).count, 1)
        XCTAssertEqual(notes(16).count, 0)
    }

    // MARK: Incline

    private var inclines: [Double] {
        belt.log.filter { $0.first == R3.opSetTargetIncline }.map { Double(Int16(truncatingIfNeeded: Int($0[1]) | Int($0[2]) << 8)) / 10 }
    }

    func testRunsAWorkoutsHills() async {
        await connect { $0.incline = InclineRange(minPct: 0, maxPct: 12, stepPct: 0.5) }
        XCTAssertTrue(pad.inclineSettable)
        let r = runner(Step(40, 4), Step(60, 5, nil, "Hill", incline: 3.2), Step(60, 5, nil, "Wall", incline: 20))
        XCTAssertNil(r.warning)
        await r.start()
        await until("4 km/h") { self.at(4) }
        XCTAssertEqual(r.targetIncline, 0)
        r.skip()
        await until("the hill, to the nearest half") { self.pad.inclinePct == 3 }
        await until("5 km/h") { self.at(5) }
        r.skip()
        await until("no steeper than it goes") { self.pad.inclinePct == 12 }
        XCTAssertGreaterThan(r.ascentM ?? 0, 0.5)
        XCTAssertEqual(r.liveStatus.targetInclinePct, 12)
        XCTAssertEqual(r.liveStatus.canIncline, true)
        await r.end()
        XCTAssertEqual(belt.speedKmh, 0)
        XCTAssertEqual(inclines, [0, 3, 12, 0], "each once, and flat again at the end")
        let saved = r.savedURL.flatMap { try? Data(contentsOf: $0) }.flatMap(Fit.decode)
        XCTAssertEqual(saved?.samples.compactMap(\.inclinePct).max(), 12)
        XCTAssertEqual(saved?.ascentM ?? 0, r.ascentM ?? -1, accuracy: 0.2)
    }

    func testLeavesTheInclineAloneUntilAskedTo() async {
        await connect { $0.incline = InclineRange() }
        belt.ownIncline(2)
        let r = runner(Step(60, 4), Step(300, 5))
        await r.start()
        await until("5 km/h") { r.skip(); return self.at(5) || r.stepIndex == 1 }
        await until("its own 2%") { self.pad.inclinePct == 2 }
        XCTAssertNil(r.targetIncline)
        XCTAssertEqual(inclines, [])
        await r.perform(.steeper)
        XCTAssertEqual(r.targetIncline, 2.5, "from where it was")
        await until("2.5%") { self.pad.inclinePct == 2.5 }
        for _ in 0..<9 { await r.perform(.flatter) }
        XCTAssertEqual(r.targetIncline, 0)
        await r.perform(.steeper)
        XCTAssertEqual(r.targetIncline, 0.5, "presses past the end don't count")
        await until("0.5%") { self.pad.inclinePct == 0.5 }
        // Its own buttons, on a workout without hills.
        await PadTime.sleep(95)
        belt.ownIncline(4)
        await until("carries on from its own buttons") { r.targetIncline == 4 }
        await r.end()
    }

    func testAnInclineItWontTakeDoesntStopTheWorkout() async {
        await connect { $0.incline = InclineRange(); $0.refusesIncline = true }
        let r = runner(Step(300, 5, nil, "Hill", incline: 5))
        await r.start()
        await until("a word about it") { r.warning?.contains("5%") == true }
        XCTAssertEqual(inclines, [5, 5, 5])
        XCTAssertEqual(r.state, .running)
        await r.perform(.faster)
        await until("the speed still works") { self.at(5.3) || self.at(5.2) }
        await r.perform(.steeper)
        await until("another is tried") { self.inclines.last == 5.5 }
        await r.pause()
        XCTAssertEqual(belt.speedKmh, 0)
    }

    func testNoInclineToSet() async {
        await connect()
        XCTAssertFalse(pad.hasIncline)
        var r = runner(Step(300, 5, nil, "Hill", incline: 5))
        XCTAssertTrue(r.warning?.contains("so it's flat") == true)
        XCTAssertFalse(r.liveStatus.workout.hasIncline)
        await r.start()
        await until("5 km/h") { self.at(5) }
        await r.perform(.steeper)
        XCTAssertNil(r.warning)
        XCTAssertEqual(inclines, [])
        XCTAssertNil(r.ascentM)
        await r.end()

        await connect { $0.incline = InclineRange(); $0.inclineSettable = false }
        XCTAssertTrue(pad.hasIncline)
        XCTAssertFalse(pad.inclineSettable)
        r = runner(Step(300, 5, nil, "Hill", incline: 5))
        XCTAssertTrue(r.warning?.contains("yourself") == true)
        XCTAssertTrue(r.liveStatus.workout.hasIncline)
        await r.start()
        belt.ownIncline(5)
        await until("what it says") { self.pad.inclinePct == 5 }
        XCTAssertEqual(inclines, [])
        await r.end()
    }

    func testPauseOvertakesAnInclineAndResumeSendsItAgain() async {
        await connect { $0.incline = InclineRange() }
        belt.ignoreCommands[R3.opSetTargetIncline] = 1
        let r = runner(Step(300, 5, nil, "Hill", incline: 5))
        await r.start()
        await until("the incline on its way") { self.inclines == [5] }
        await r.pause()
        XCTAssertEqual(r.state, .paused)
        XCTAssertEqual(belt.speedKmh, 0)
        await PadTime.sleep(5)
        XCTAssertEqual(inclines, [5], "not while it's paused")
        await r.start()
        await until("5%") { self.pad.inclinePct == 5 }
        await r.end()
    }

    func testReadingsThatLeaveTheInclineOut() async {
        await connect { $0.incline = InclineRange(); $0.inclineReadings = .notWhenFlat; $0.splitReadings = true }
        let r = runner(Step(120, 5, nil, "Hill", incline: 2), Step(120, 5))
        await r.start()
        await until("2%") { self.pad.inclinePct == 2 }
        r.skip()
        await until("flat, though it doesn't say so") { self.belt.inclinePct == 0 && self.pad.inclinePct == 0 }
        await r.end()

        await connect { $0.incline = InclineRange(); $0.inclineReadings = .never }
        let s = runner(Step(120, 5, nil, "Hill", incline: 2))
        await s.start()
        await until("what it was set to") { self.pad.inclinePct == 2 }
        await s.end()
    }

    func testTheFitnessTestIsFlat() async {
        await connect { $0.incline = InclineRange() }
        belt.ownIncline(4)
        let r = runner(FitnessTest.protocolWorkout(maxKmh: 12))
        r.test = .init(mode: .maximal, age: 40, restingHR: nil)
        await r.start()
        await until("flat") { self.inclines == [0] && self.pad.inclinePct == 0 }
        await r.perform(.steeper)
        XCTAssertEqual(r.targetIncline, 0)
        await r.end()
    }
}
