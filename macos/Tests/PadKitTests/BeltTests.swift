import XCTest
@testable import PadKit

/// The pad client and the workout runner against a pretend pad that loses replies and drops out.
/// Time runs `scale` times faster than real, so the seconds below are belt seconds.
@MainActor
final class BeltTests: XCTestCase {
    final class Strap: HeartRateSource { var current: Int? }
    final class Link: SessionLink {
        let deviceName = "Test"
        var peerName: String?
        var sent: [LiveMessage] = []
        var onMessage: ((LiveMessage) -> Void)?
        var onPeerChange: (() -> Void)?
        var pairedName: String? { nil }
        func pairingChanged() {}
        func send(_ m: LiveMessage) { sent.append(m) }
    }
    final class Quiet: CueOutput {
        func play(_ cues: [Cue], workout: Workout) {}
        func stop() {}
    }

    private var belt: SimulatedPad!
    private var pad: PadClient!
    private var strap: Strap!
    private var link: Link!
    private var dir: URL!

    override func setUp() async throws {
        await MainActor.run {
            PadTime.scale = 20
            belt = SimulatedPad()
            pad = PadClient(transport: belt)
            strap = Strap()
            link = Link()
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("belt-\(UUID().uuidString)")
        }
        await pass(1)
    }

    override func tearDown() async throws {
        await MainActor.run {
            PadTime.scale = 1
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func pass(_ seconds: Double) async { await PadTime.sleep(seconds) }

    private func until(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ pred: () -> Bool) async {
        await until(30, what, file: file, line: line, pred)
    }

    private func until(_ timeout: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line, _ pred: () -> Bool) async {
        let ok = await PadTime.wait(timeout, pred)
        XCTAssertTrue(ok, "timed out waiting for: \(what)", file: file, line: line)
    }

    private func runner(_ steps: [Step], name: String = "Test") -> WorkoutRunner {
        runner(Workout(name: name, steps: steps))
    }

    private func runner(_ w: Workout) -> WorkoutRunner {
        WorkoutRunner(workout: w, pad: pad, hr: strap, link: link, cues: Quiet(), outDir: dir)
    }

    private func speedsSent() -> [Double] {
        belt.log.filter { $0.first == R3.opSetTargetSpeed }.map { Double(Int($0[1]) | Int($0[2]) << 8) / 100 }
    }

    // MARK: Basics

    func testRunsAWorkoutAndStops() async {
        let r = runner([Step(40, 3), Step(40, 5)])
        await r.start()
        XCTAssertEqual(r.state, .running)
        await until("the belt at 3") { abs(self.pad.data.speedKmh - 3) < 0.05 }
        await until(60, "the belt at 5") { abs(self.pad.data.speedKmh - 5) < 0.05 }
        await until(80, "done") { r.state == .done }
        XCTAssertEqual(belt.speedKmh, 0)
        XCTAssertGreaterThan(r.steps, 50)
        XCTAssertNotNil(r.savedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: WorkoutRunner.journalURL(in: dir).path))
    }

    // MARK: 1. The speed limit follows the handle both ways

    func testSpeedLimitGoesBackUpWithTheHandle() async {
        belt.handleUp = false
        await pad.refreshLimits()
        XCTAssertEqual(pad.maxSpeedKmh, 6)
        XCTAssertTrue(pad.limited)
        let r = runner([Step(300, 9)])
        XCTAssertNotNil(r.warning)
        XCTAssertEqual(r.workout.peakKmh, 9, "the workout itself isn't cut down to the handle's limit")
        await r.start()
        await until("6 km/h") { abs(self.pad.data.speedKmh - 6) < 0.05 }
        belt.handleUp = true
        await until(40, "9 km/h once the handle is up") { abs(self.pad.data.speedKmh - 9) < 0.05 }
        XCTAssertNil(r.warning)
        await r.end()
    }

    func testMaximalTestWaitsForTheHandle() async {
        belt.handleUp = false
        await pad.refreshLimits()
        strap.current = 100
        let r = runner(FitnessTest.protocolWorkout(maxKmh: pad.topSpeedKmh))
        r.test = .init(mode: .maximal, age: 40, restingHR: nil)
        XCTAssertEqual(r.workout.peakKmh, 12)
        await r.start()
        XCTAssertEqual(r.state, .ready)
        XCTAssertTrue(r.message.contains("handle"))
        belt.handleUp = true
        await r.start()
        XCTAssertEqual(r.state, .running)
        await r.end()
    }

    // MARK: 2. Pause always works

    func testPauseOvertakesASpeedChangeWaitingForItsReply() async {
        let r = runner([Step(20, 3), Step(300, 8)])
        await r.start()
        await until("at 3") { abs(self.pad.data.speedKmh - 3) < 0.05 }
        belt.ignoreCommands[R3.opSetTargetSpeed] = 100
        await until(40, "the step to 8 sent") { self.speedsSent().last == 8 }
        let asked = PadTime.now
        await r.pause()
        XCTAssertEqual(r.state, .paused)
        XCTAssertEqual(belt.speedKmh, 0)
        XCTAssertLessThan(PadTime.now.timeIntervalSince(asked), 12)
        let sent = speedsSent().count
        await pass(10)
        XCTAssertEqual(speedsSent().count, sent, "no speed command after the pause")
        XCTAssertEqual(belt.speedKmh, 0)
    }

    func testPauseDuringTheCountdown() async {
        let r = runner([Step(300, 5)])
        let starting = Task { await r.start() }
        await until("the countdown") { self.pad.trainingState == R3.trainingCountdown }
        await r.pause()
        await starting.value
        XCTAssertEqual(r.state, .paused)
        XCTAssertEqual(belt.speedKmh, 0)
        await pass(15)
        XCTAssertEqual(belt.speedKmh, 0, "it doesn't start late")
        await r.start()
        XCTAssertEqual(r.state, .running, "and Resume still works")
        await r.end()
        XCTAssertEqual(belt.speedKmh, 0)
    }

    func testPauseIsSentAgainWhenThePadMissesIt() async throws {
        let r = runner([Step(300, 5)])
        await r.start()
        await until("at 5") { abs(self.pad.data.speedKmh - 5) < 0.05 }
        belt.ignoreCommands[R3.opStopPause] = 2
        await r.pause()
        XCTAssertEqual(belt.speedKmh, 0)
        XCTAssertEqual(r.message, "")
    }

    func testPauseWithALostReply() async throws {
        let r = runner([Step(300, 5)])
        await r.start()
        belt.dropReplies[R3.opStopPause] = 1
        belt.dropReplies[R3.opRequestControl] = 1
        await r.pause()
        XCTAssertEqual(belt.speedKmh, 0)
    }

    // MARK: 3. A failed speed change is sent again

    func testFailedSpeedChangeIsRetried() async {
        let r = runner([Step(20, 3), Step(300, 6)])
        await r.start()
        await until("at 3") { abs(self.pad.data.speedKmh - 3) < 0.05 }
        belt.ignoreCommands[R3.opSetTargetSpeed] = 2
        await until(60, "at 6 in the end") { abs(self.pad.data.speedKmh - 6) < 0.05 }
        XCTAssertEqual(r.state, .running)
        await until("the message to clear") { r.message.isEmpty }
        await r.end()
    }

    func testBeltThatIgnoresSpeedChangesIsPaused() async {
        let r = runner([Step(20, 3), Step(300, 2)])
        await r.start()
        await until("at 3") { abs(self.pad.data.speedKmh - 3) < 0.05 }
        belt.ignoreCommands[R3.opSetTargetSpeed] = 100
        await until(90, "paused") { r.state == .paused && self.belt.speedKmh == 0 }
        XCTAssertTrue(r.message.contains("speed changes"))
    }

    func testLostSpeedReplyIsFineWhenTheBeltFollows() async {
        let r = runner([Step(300, 5)])
        belt.dropReplies[R3.opSetTargetSpeed] = 1
        await r.start()
        await until("at 5") { abs(self.pad.data.speedKmh - 5) < 0.05 }
        await pass(10)
        XCTAssertEqual(speedsSent().filter { $0 == 5 }.count, 1)
        await r.end()
    }

    // MARK: 4. Dropouts

    func testBeltIsStoppedAfterALongDropout() async {
        let r = runner([Step(600, 5)])
        await r.start()
        await until("some distance") { r.distanceM >= 20 }
        let before = r.distanceM
        belt.disconnect(for: 150)
        XCTAssertEqual(r.state, .error)
        XCTAssertEqual(r.distanceM, before, "totals survive the dropout")
        XCTAssertGreaterThan(belt.speedKmh, 0, "the real belt carries on too")
        await until(40, "says it can't stop the belt") { r.message.hasPrefix("Still can't reach the pad") }
        await until(180, "stopped once it's back") { r.state == .paused && self.belt.speedKmh == 0 }
        await r.start()
        XCTAssertEqual(r.state, .running)
        await r.end()
        XCTAssertGreaterThanOrEqual(r.distanceM, before)
    }

    func testBeltIsStoppedBeforeTelemetryIsBack() async {
        let r = runner([Step(600, 5)])
        await r.start()
        await until("moving") { r.distanceM >= 10 }
        belt.silence = 60
        belt.disconnect(for: 3)
        await until(20, "stopped without waiting for data") { self.belt.speedKmh == 0 }
        XCTAssertFalse(pad.connected)
        XCTAssertEqual(r.state, .error, "not called stopped until the pad says so")
        await until(80, "confirmed") { r.state == .paused }
        XCTAssertFalse(pad.pauseOnLink)
    }

    func testEndingDuringADropoutStillStopsTheBeltLater() async {
        let r = runner([Step(600, 5)])
        await r.start()
        await until("some distance") { r.distanceM >= 20 }
        belt.disconnect(for: 60)
        await r.end()
        XCTAssertEqual(r.state, .done)
        XCTAssertNotNil(r.savedURL)
        XCTAssertGreaterThanOrEqual(r.distanceM, 20)
        await until(90, "the belt stopped") { self.belt.speedKmh == 0 }
    }

    // MARK: 5. The fitness test needs a heart rate

    private func testRun(_ mode: FitnessTest.Mode) -> WorkoutRunner {
        let w = Workout(name: "Fitness test", steps: [Step(20, 4, nil, "Warm up"), Step(120, 5, nil, "Stage 1"),
                                                      Step(120, 6, nil, "Stage 2"), Step(30, 3, nil, "Cool down")])
        let r = runner(w)
        r.test = .init(mode: mode, age: 40, restingHR: nil)
        return r
    }

    func testTestWaitsForAHeartRateAfterTheWarmUp() async {
        let r = testRun(.submaximal)
        XCTAssertNotNil(r.warning)
        await r.start()
        await until(60, "paused") { r.state == .paused && self.belt.speedKmh == 0 }
        XCTAssertEqual(r.stepIndex, 0, "it never got to the stages")
        strap.current = 100
        await r.start()
        await until(20, "stage 1") { r.stepIndex == 1 }
        await r.end()
    }

    func testSubmaximalTestCoolsDownWithoutHeartRate() async {
        strap.current = 110
        let r = testRun(.submaximal)
        await r.start()
        await until(40, "stage 1") { r.stepIndex == 1 }
        await pass(15)
        XCTAssertEqual(r.stepIndex, 1)
        strap.current = nil
        await until(30, "cool down") { r.currentStep?.label == "Cool down" }
        await until("the belt at 3") { abs(self.pad.data.speedKmh - 3) < 0.05 }
        await r.end()
    }

    func testSubmaximalTestStopsAtItsLimit() async {
        strap.current = 110
        let r = testRun(.submaximal)
        await r.start()
        await until(40, "stage 1") { r.stepIndex == 1 }
        XCTAssertTrue(r.test?.ending.contains("153 bpm") == true, "85% of 180, and the screen says so")
        strap.current = 152
        await pass(5)
        XCTAssertEqual(r.stepIndex, 1, "not there yet")
        strap.current = 156  // it goes by the last 20 readings
        await until(20, "cool down") { r.currentStep?.label == "Cool down" }
        await r.end()
    }

    // MARK: 6. The recording survives a crash

    func testRecordingCanBeRecoveredMidWorkout() async throws {
        strap.current = 120
        let r = runner([Step(30, 4), Step(300, 5)], name: "Crash")
        await r.start()
        await until(120, "a minute in") { r.clock > 60 }
        let url = WorkoutRunner.journalURL(in: dir)
        // A copy now is what the disk would hold after a crash, cut off mid-line.
        var d = try Data(contentsOf: url)
        d.append(contentsOf: Array(#"{"sample":{"_0":{"t":17"#.utf8))
        let copy = dir.appendingPathComponent("copy.jsonl")
        try d.write(to: copy)
        let got = try XCTUnwrap(SessionJournal.recover(copy))
        XCTAssertEqual(got.name, "Crash")
        XCTAssertEqual(got.id, r.sessionID)
        XCTAssertEqual(got.activity.timerSeconds ?? 0, r.clock, accuracy: 5)
        XCTAssertEqual(got.activity.laps.count, 2)
        XCTAssertGreaterThan(got.activity.samples.count, 45)
        XCTAssertEqual(got.activity.samples.last?.heartRate, 120)
        XCTAssertGreaterThan(got.activity.steps, 60)
        await r.end()
        XCTAssertNil(SessionJournal.recover(url), "nothing left to recover after a normal finish")
    }

    // MARK: 9. The clock keeps time while commands are slow

    func testClockRunsDuringSlowCommands() async {
        let r = runner([Step(600, 3, 9)])  // a ramp: a new speed every few seconds
        await r.start()
        belt.dropReplies[R3.opRequestControl] = 100
        belt.dropReplies[R3.opSetTargetSpeed] = 100
        let c0 = r.clock, t0 = PadTime.now
        await pass(60)
        XCTAssertEqual(r.clock - c0, PadTime.now.timeIntervalSince(t0), accuracy: 2.5)
        await r.end()
    }

    // MARK: Stepping off

    func testPausesWhenYouStepOff() async {
        let r = runner([Step(600, 5)])
        await r.start()
        await until(60, "20 steps") { r.steps > 20 }
        belt.someoneOn = false
        await until(25, "paused") { r.state == .paused && self.belt.speedKmh == 0 }
        XCTAssertTrue(r.message.contains("stepped off"))
        belt.someoneOn = true
        await r.start()
        await pass(20)
        XCTAssertEqual(r.state, .running)
        await r.end()
    }

    func testPausesWhenNobodyGetsOn() async {
        belt.someoneOn = false
        let r = runner([Step(600, 5)])
        await r.start()
        await pass(30)
        XCTAssertEqual(r.state, .running, "time to step on")
        await until(30, "paused") { r.state == .paused }
        r.stepOff = nil
        await r.start()
        await pass(60)
        XCTAssertEqual(r.state, .running, "detection can be off")
        await r.end()
    }

    // MARK: The remote

    func testRemotePauseAndSpeed() async {
        let r = runner([Step(600, 5)])
        await r.start()
        await until("at 5") { abs(self.pad.data.speedKmh - 5) < 0.05 }
        belt.remoteSpeed(5.5)
        await pass(15)
        XCTAssertEqual(pad.data.speedKmh, 5.5, accuracy: 0.05, "the remote wins within a step")
        belt.remoteStop()
        await until("paused") { r.state == .paused }
        await pass(10)
        XCTAssertEqual(belt.speedKmh, 0, "never restarted by itself")
        await r.end()
    }

    // MARK: Free walk and changes on the go

    func testFreeWalk() async {
        let r = runner(.freeWalk(startKmh: 4, goal: .metres(100)))
        await r.start()
        await until("at 4") { abs(self.pad.data.speedKmh - 4) < 0.05 }
        await r.perform(.faster)
        await until("at 4.5") { abs(self.pad.data.speedKmh - 4.5) < 0.05 }
        await r.perform(.slower)
        await r.perform(.slower)
        await until("at 3.5") { abs(self.pad.data.speedKmh - 3.5) < 0.05 }
        await pass(3)
        belt.remoteSpeed(6)
        await until(20, "follows the remote") { r.target == 6 }
        r.adjust(up: true)
        XCTAssertEqual(r.target, 6.5)
        await until(120, "done at the goal") { r.state == .done }
        XCTAssertEqual(belt.speedKmh, 0)
        XCTAssertEqual(Double(r.distanceM), 100, accuracy: 15)
    }

    func testAdjustRepeatAndCoolDown() async {
        let r = runner([Step(60, 4, nil, "Warm up"), Step(60, 6), Step(60, 8), Step(60, 3, nil, "Cool down")])
        await r.start()
        r.skip()
        await until("at 6") { abs(self.pad.data.speedKmh - 6) < 0.05 }
        r.adjust(up: true)
        XCTAssertEqual(r.target, 6.3)
        await until("at 6.3") { abs(self.pad.data.speedKmh - 6.3) < 0.05 }
        XCTAssertEqual(r.liveStatus.speedScale, 1.05)
        await pass(5)
        r.repeatStep()
        XCTAssertEqual(r.stepIndex, 1)
        XCTAssertEqual(r.stepRemaining, 60, accuracy: 0.5)
        XCTAssertTrue(r.canCoolDown)
        r.coolDown()
        XCTAssertEqual(r.stepIndex, 3)
        XCTAssertFalse(r.canCoolDown)
        XCTAssertGreaterThanOrEqual(r.clock, 180)
        XCTAssertLessThan(r.movingSeconds, 60, "jumping ahead isn't time walked")
        await until("at 3.2") { abs(self.pad.data.speedKmh - 3.2) < 0.05 }
        await r.end()
    }

    func testHeartRateModeShowsItsRealTarget() async {
        strap.current = 100
        let zone = FitnessTest.Zone(name: "Z2", low: 120, high: 133)
        let r = runner(Workout(name: "HR", steps: [Step(10, 3, nil, "Warm up"), Step(600, 5, nil, HeartRateWorkout.stepLabel)], heartRateZone: 2))
        r.heartRateMode = .init(control: .init(low: zone.low, high: zone.high, minKmh: 2, maxKmh: 8), zoneName: "Z2")
        await r.start()
        await until(120, "speeding up") { (r.target ?? 0) > 5.2 }
        XCTAssertEqual(r.liveStatus.target, r.target)
        XCTAssertNotEqual(r.liveStatus.target, r.workout.target(at: r.clock))
        await r.end()
    }

    func testZoneMatcherOnlySteersItsStepsAndCanBeTurnedOff() async {
        strap.current = 100
        let r = runner([Step(10, 4, nil, "Warm up"), Step(300, 7, nil, "Easy"), Step(60, 7, 4, "Cool down")])
        r.zoneMatcher = .init(zone: 2, low: 125, high: 139, steps: [1], minKmh: 4, maxHR: 185, easeOffOnly: false)
        r.setZoneMatching(true)
        await r.start()
        XCTAssertEqual(r.target, 4)
        await until("quicker than planned") { r.stepIndex == 1 && r.target == 7.7 }
        r.setZoneMatching(false)
        XCTAssertEqual(r.target, 7)
        await until("as planned") { abs(self.pad.data.speedKmh - 7) < 0.05 }
        r.setZoneMatching(true)
        strap.current = 146
        await until(200, "slowing down") { (r.target ?? 9) <= 6.4 }
        r.coolDown()
        XCTAssertLessThanOrEqual(r.target ?? 9, 6.5, "the cool-down doesn't speed up first")
        await r.end()
    }

    // MARK: Time in zone

    private func goalRunner(seconds: Int) -> WorkoutRunner {
        let r = runner([Step(10, 4, nil, "Warm up"), Step(60, 5, nil, "Easy"), Step(30, 4, nil, "Cool down")])
        r.zoneGoalOption = .init(zone: 2, low: 120, high: 133, step: 1, plannedSeconds: 60)
        r.setZoneGoal(true, seconds: seconds)
        return r
    }

    func testTimeInZoneWaitsOutsideTheZone() async {
        strap.current = 100
        let r = goalRunner(seconds: 40)
        XCTAssertEqual(r.workout.steps[1].duration, 40)
        await r.start()
        await until("the main step") { r.stepIndex == 1 }
        await pass(50)  // longer than the goal
        XCTAssertEqual(r.stepIndex, 1, "below the zone, so it goes on")
        XCTAssertEqual(r.stepRemaining, 40)
        XCTAssertTrue(r.liveStatus.waitingForZone)
        XCTAssertEqual(Double(r.workout.duration), r.clock + 40 + 30, accuracy: 1.5)
        r.setZoneGoal(false)
        XCTAssertNotNil(r.zoneGoal, "settled once it's started")
        strap.current = 126
        await until("counting") { r.stepRemaining < 30 }
        XCTAssertFalse(r.liveStatus.waitingForZone)
        XCTAssertEqual(r.liveStatus.stepLeft, r.stepRemaining)
        await until(60, "the cool-down") { r.stepIndex == 2 }
        XCTAssertEqual(r.zoneGoal?.inZone ?? 0, 40, accuracy: 1)
        XCTAssertGreaterThan(r.clock, 90)
        await until(60, "done") { r.state == .done }
    }

    func testTimeInZoneWithoutHeartRateIsAFixedTime() async {
        let r = goalRunner(seconds: 40)
        await r.start()
        await until(70, "the cool-down") { r.stepIndex == 2 }
        XCTAssertEqual(r.clock, 50, accuracy: 2)
        XCTAssertEqual(r.zoneGoal?.inZone, 0)
        r.skip()
        await until("done") { r.state == .done }
    }

    func testTimeInZoneStartsAgainWithTheStep() async {
        strap.current = 126
        let r = goalRunner(seconds: 40)
        await r.start()
        await until(60, "some of it done") { r.stepIndex == 1 && r.stepRemaining < 30 }
        r.repeatStep()
        XCTAssertEqual(r.stepRemaining, 40)
        r.skip()
        XCTAssertEqual(r.stepIndex, 2)
        await r.end()
    }
}
