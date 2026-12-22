import XCTest
@testable import PadKit

final class PadKitTests: XCTestCase {
    func testSteadyWalkWithoutThresholdIsNotVeryHard() {
        XCTAssertEqual(Workout(name: "", steps: [Step(600, 4)]).zoneName(at: 10), "Easy")
        XCTAssertEqual(Workout(name: "", steps: [Step(600, 6)]).zoneName(at: 10), "Threshold")
        XCTAssertEqual(Workout(name: "", steps: [Step(600, 5), Step(60, 10)]).zone(10), 6)
    }

    func testTreadmillDataFromRealPad() {
        // flags 0x2484: speed 3.50, distance 0x000102 m, energy 12 kcal (+ per hour/min), elapsed 100 s, steps 0x000203
        let d = Data([0x84, 0x24, 0x5E, 0x01, 0x02, 0x01, 0x00, 0x0C, 0x00, 0xF0, 0x00, 0x04, 0x64, 0x00, 0x03, 0x02, 0x00])
        let td = TreadmillData.parse(d)!
        XCTAssertEqual(td.speedKmh, 3.5)
        XCTAssertEqual(td.distanceM, 258)
        XCTAssertEqual(td.kcal, 12)
        XCTAssertEqual(td.elapsedS, 100)
        XCTAssertEqual(td.steps, 515)
    }

    func testCommands() {
        XCTAssertEqual([UInt8](R3.cmdSetSpeed(2.0)), [0x02, 0xC8, 0x00])
        XCTAssertEqual([UInt8](R3.cmdPause()), [0x08, 0x02])
        XCTAssertEqual([UInt8](R3.cmdHandshake()), [0x71, 0x00, 0x05, 0x87, 0xB4, 0x52, 0x51, 0x33, 0x87] as [UInt8])
        XCTAssertEqual(R3.parseControlResponse(Data([0x80, 0x07, 0x01])), R3.ControlResponse(request: 7, result: 1))
        XCTAssertEqual(parseHeartRate(Data([0x10, 150, 0x00, 0x04])), 150)
    }

    func testTextWorkout() throws {
        let w = try parseWorkoutText("""
        name: Test
        5m 3-5 Warm up   # comment
        2x
          3x
            30s 6.0 Hard
            15s 3.5
          1m 3.0
        1:00 2.5
        """)
        XCTAssertEqual(w.name, "Test")
        XCTAssertEqual(w.steps.count, 1 + 2 * 7 + 1)
        XCTAssertEqual(w.steps[0], Step(300, 3, 5, "Warm up"))
        XCTAssertEqual(w.steps[0].speed(at: 150), 4.0)
        XCTAssertEqual(w.duration, 300 + 2 * (3 * 45 + 60) + 60)
        XCTAssertEqual(w.locate(331).0, 2)
        XCTAssertEqual(try parseDuration("1m30s"), 90)
        XCTAssertThrowsError(try parseWorkoutText("2x\n5m 3"))
        XCTAssertThrowsError(try parseWorkoutText("5m"))
    }

    func testBuiltinsParse() throws {
        for (name, text) in BuiltinWorkouts.files { XCTAssertNoThrow(try parseWorkoutText(text), name) }
    }

    func testZwo() throws {
        let xml = """
        <workout_file><name>Run</name><workout>
          <Warmup Duration="300" PowerLow="0.5" PowerHigh="0.8"/>
          <IntervalsT Repeat="3" OnDuration="30" OffDuration="15" OnPower="1.0" OffPower="0.6"/>
          <SteadyState Duration="120" Power="0.7"/>
        </workout></workout_file>
        """
        let w = try parseZwo(Data(xml.utf8), thresholdKmh: 10)
        XCTAssertEqual(w.name, "Run")
        XCTAssertEqual(w.steps.count, 8)
        XCTAssertEqual(w.steps[0], Step(300, 5, 8, "Warmup"))
        XCTAssertEqual(w.steps[1].speedFrom, 10)
        XCTAssertEqual(w.zone(10), 4)
    }

    func testFitStructureAndCrc() {
        let t0 = Date(timeIntervalSince1970: 1_766_000_000)
        var a = Fit.Activity(start: t0)
        a.samples = (0...60).map { Fit.Sample(time: t0.addingTimeInterval(Double($0)), distanceM: Double($0) * 1.2, speedKmh: 4.32, cadenceSpm: 110, heartRate: 120) }
        let d = [UInt8](Fit.encode(a))
        XCTAssertEqual(Array(d[8..<12]), Array(".FIT".utf8))
        let dataSize = Int(d[4]) | Int(d[5]) << 8 | Int(d[6]) << 16 | Int(d[7]) << 24
        XCTAssertEqual(d.count, 14 + dataSize + 2)
        XCTAssertEqual(Fit.crc16(d), 0)  // CRC over the whole file including its CRC is zero
    }

    func testHealthSessionRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_766_000_000)
        var a = Fit.Activity(start: t0)
        a.samples = (0...60).map { Fit.Sample(time: t0.addingTimeInterval(Double($0)), distanceM: Double($0), speedKmh: 3.6, heartRate: $0 % 2 == 0 ? 100 : nil) }
        a.timerSeconds = 60
        a.kcal = 5
        let s = HealthSession(activity: a, name: "Test")
        XCTAssertEqual(s.distanceM, 60)
        XCTAssertEqual(s.distance.count, 13)  // every 5 s
        XCTAssertEqual(s.heartRate.count, 31)
        XCTAssertEqual(s.distanceIntervals.reduce(0) { $0 + $1.2 }, 60)
        XCTAssertFalse(s.isRun)
        let back = try HealthSession.decoder.decode(HealthSession.self, from: HealthSession.encoder.encode(s))
        XCTAssertEqual(back.id, s.id)
        XCTAssertEqual(back.distanceM, 60)
    }

    /// Steps and calories are written per interval, so Health shows them follow the effort.
    func testHealthSessionStepsAndEnergyFollowTheWorkout() {
        let t0 = Date(timeIntervalSince1970: 1_766_000_000)
        var a = Fit.Activity(start: t0)
        // 60 s at 100 spm, then 60 s at 160 spm and twice the speed.
        a.samples = (0...120).map { (i: Int) -> Fit.Sample in
            let fast = i > 60
            let d: Double = fast ? 60 + 2 * Double(i - 60) : Double(i)
            let v: Double = fast ? 7.2 : 3.6
            let spm: Int = fast ? 160 : 100
            return Fit.Sample(time: t0.addingTimeInterval(Double(i)), distanceM: d, speedKmh: v, cadenceSpm: spm)
        }
        a.steps = 270  // the pad's own count, a little more than the cadence integrates to (260)
        a.kcal = 18
        let s = HealthSession(activity: a, name: "Test")
        let steps = s.stepIntervals
        XCTAssertEqual(steps.reduce(0) { $0 + $1.2 }, 270, accuracy: 1)
        XCTAssertGreaterThan(steps.count, 10)
        XCTAssertGreaterThan(steps.last!.2, steps.first!.2)  // faster cadence later
        let kcal = s.energyIntervals
        XCTAssertEqual(kcal.reduce(0) { $0 + $1.2 }, 18, accuracy: 0.01)
        XCTAssertGreaterThan(kcal.last!.2, kcal.first!.2)
        // Old files without step points still decode.
        let old = try? HealthSession.decoder.decode(HealthSession.self, from: Data("""
            {"id":"\(UUID().uuidString)","name":"x","start":"2026-01-01T00:00:00Z","end":"2026-01-01T00:10:00Z",
             "activeSeconds":600,"distanceM":0,"kcal":0,"steps":0,"distance":[],"heartRate":[],"laps":[]}
            """.utf8))
        XCTAssertNotNil(old)
        XCTAssertNil(old?.stepCount)
    }

    func testFitnessTestAnalysis() {
        let w = FitnessTest.protocolWorkout(maxKmh: 12)
        XCTAssertEqual(w.duration, 180 + 5 * 60 + 10 * 120 + FitnessTest.holdSeconds + 120)
        XCTAssertEqual(w.steps[w.steps.count - 2].label, FitnessTest.holdLabel)
        XCTAssertEqual(w.steps[w.steps.count - 2].speedFrom, 12)
        // Synthetic run: HR = 60 + 10 * speed, sampled twice a second.
        var trace: [(t: Double, speed: Double, hr: Int?)] = []
        var t = 0.0
        for s in w.steps {
            for i in 0..<(s.duration * 2) {
                let v = s.speed(at: Double(i) / 2)
                trace.append((t + Double(i) / 2, v, Int((60 + 10 * v).rounded())))
            }
            t += Double(s.duration)
        }
        let r = FitnessTest.analyse(workout: w, trace: trace, mode: .submaximal, age: 40, restingHR: nil)
        XCTAssertEqual(r.maxHR, 180)
        XCTAssertFalse(r.maxHRMeasured)
        XCTAssertEqual(r.thresholdKmh, 9.8)
        XCTAssertNotNil(r.vo2max)
        XCTAssertGreaterThan(r.vo2max!, 30)
        XCTAssertLessThan(r.vo2max!, 60)
        XCTAssertEqual(r.hrZones.count, 5)
        XCTAssertEqual(r.hrZones[0].low, 90)
        XCTAssertEqual(FitnessTest.acsmVO2(kmh: 6), 13.5, accuracy: 0.01)
        XCTAssertEqual(FitnessTest.acsmVO2(kmh: 12), 43.5, accuracy: 0.01)
    }

    /// A maximal test stopped while heart rate is still climbing doesn't count its peak as max;
    /// one that levelled off at the held top speed does.
    func testStillRisingPeakIsNotMax() {
        let w = FitnessTest.protocolWorkout(maxKmh: 12)
        let coolStart = Double(w.steps.dropLast().reduce(0) { $0 + $1.duration })
        let rampEnd = Double(180 + 5 * 60 + 10 * 120)
        func trace(holdSeconds: Double, holdHR: (Double) -> Double) -> [(t: Double, speed: Double, hr: Int?)] {
            var out: [(t: Double, speed: Double, hr: Int?)] = []
            var t = 0.0
            for s in w.steps where s.label != FitnessTest.holdLabel && s.label != "Cool down" {
                for i in 0..<(s.duration * 2) {
                    let v = s.speed(at: Double(i) / 2)
                    out.append((t + Double(i) / 2, v, Int((60 + 10 * v).rounded())))
                }
                t += Double(s.duration)
            }
            var h = 0.0
            while h < holdSeconds { out.append((rampEnd + h, 12, Int(holdHR(h).rounded()))); h += 0.5 }
            // Stop Test jumps the clock to the cool-down.
            for i in 0..<240 { out.append((coolStart + Double(i) / 2, 3.5, 150)) }
            return out
        }
        // Stopped after 2 minutes at 12 km/h, still climbing 5 bpm a minute: peak about 190, age 30 predicts 187.
        let rising = FitnessTest.analyse(workout: w, trace: trace(holdSeconds: 120) { 180 + $0 / 12 }, mode: .maximal, age: 30, restingHR: nil)
        XCTAssertFalse(rising.maxHRMeasured)
        XCTAssertGreaterThanOrEqual(rising.maxHR, 189)
        XCTAssertTrue(rising.notes.contains { $0.contains("still rising") })
        // Held 12 km/h for 4 minutes and levelled off at 185.
        let flat = FitnessTest.analyse(workout: w, trace: trace(holdSeconds: 240) { min(180 + $0 / 20, 185) },
                                       mode: .maximal, age: 30, restingHR: nil)
        XCTAssertTrue(flat.maxHRMeasured)
        XCTAssertEqual(flat.maxHR, 185)
        // The held minutes aren't ramp stages, so they don't skew the VO2 line.
        XCTAssertEqual(flat.stages.count, 15)
    }

    func testKnownMaxHROverridesTest() {
        let w = FitnessTest.protocolWorkout(maxKmh: 12)
        var trace: [(t: Double, speed: Double, hr: Int?)] = []
        var t = 0.0
        for s in w.steps {
            for i in 0..<(s.duration * 2) {
                let v = s.speed(at: Double(i) / 2)
                trace.append((t + Double(i) / 2, v, Int((60 + 10 * v).rounded())))
            }
            t += Double(s.duration)
        }
        let known = FitnessTest.analyse(workout: w, trace: trace, mode: .maximal, age: 40, restingHR: nil, knownMaxHR: 186)
        XCTAssertEqual(known.maxHR, 186)
        XCTAssertEqual(known.maxHRKnown, true)
        XCTAssertFalse(known.maxHRMeasured)
        XCTAssertEqual(known.hrZones.last?.high, 186)

        // Re-working a saved test with a higher max raises VO2max and the zones; clearing it goes back.
        let plain = FitnessTest.analyse(workout: w, trace: trace, mode: .submaximal, age: 40, restingHR: 55)
        let redone = FitnessTest.reanalysed(plain, knownMaxHR: 186, restingHR: 55)
        XCTAssertEqual(redone.maxHR, 186)
        XCTAssertGreaterThan(redone.vo2max!, plain.vo2max!)
        XCTAssertEqual(redone.hrZones[0].low, 121) // 55 + 0.5 × (186 − 55)
        XCTAssertEqual(redone.date, plain.date)
        let back = FitnessTest.reanalysed(redone, knownMaxHR: nil, restingHR: 55)
        XCTAssertEqual(back.maxHR, 180)
        XCTAssertNil(back.maxHRKnown)
    }

    func testLiveLinkFraming() throws {
        let id = UUID()
        let msgs: [LiveMessage] = [
            .workoutStarted(sessionID: id, name: "4x4", run: true),
            .pad(.init(sessionID: id, speedKmh: 6.5, distanceM: 1234, kcal: 80, steps: 2000, at: Date(timeIntervalSince1970: 1_800_000_000))),
            .heartRate(bpm: 142, at: Date(timeIntervalSince1970: 1_800_000_001)),
            .watchWorkout(running: true, sessionID: nil),
            .workoutEnded(sessionID: id),
        ]
        var buf = Data()
        for m in msgs.dropLast() { buf += try LiveLink.frame(m) }
        buf += Data("junk\n".utf8)
        let last = try LiveLink.frame(msgs.last!)
        buf += last.dropLast(5)
        let partial = last.suffix(5)
        var out = LiveLink.unframe(&buf)
        XCTAssertEqual(out, Array(msgs.dropLast()))
        buf += partial
        out = LiveLink.unframe(&buf)
        XCTAssertEqual(out, [msgs.last!])
        XCTAssertTrue(buf.isEmpty)
    }

    func testHealthDedup() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let session = DateInterval(start: t0, duration: 1800)
        XCTAssertTrue(HealthDedup.isDuplicate(session: session, existing: DateInterval(start: t0.addingTimeInterval(-60), duration: 1900)))
        XCTAssertTrue(HealthDedup.isDuplicate(session: session, existing: DateInterval(start: t0.addingTimeInterval(600), duration: 600)))
        XCTAssertFalse(HealthDedup.isDuplicate(session: session, existing: DateInterval(start: t0.addingTimeInterval(1700), duration: 1800)))
        XCTAssertFalse(HealthDedup.isDuplicate(session: session, existing: DateInterval(start: t0.addingTimeInterval(4000), duration: 600)))
    }

    func testLiveStatusRoundTrip() throws {
        let w = Workout(name: "30-15s", steps: [Step(300, 3.0, 5.0, "Warm up"), Step(30, 9.0), Step(15, 4.0)], thresholdKmh: 8)
        let id = UUID()
        let st = LiveStatus(sessionID: id, device: "iPhone", workout: w, isTest: false, state: "running", message: "",
                            clock: 312.5, speedKmh: 9.0, distanceM: 420, steps: 610, kcal: 31, cadence: 150, heartRate: 142)
        let messages: [LiveMessage] = [.status(st), .controller(device: "iPhone", sessionID: id), .controller(device: "Mac", sessionID: nil),
                                       .releasePad(device: "Mac"), .command(.pause)]
        var buf = Data()
        for m in messages { buf += try LiveLink.frame(m) }
        XCTAssertEqual(LiveLink.unframe(&buf), messages)
        XCTAssertTrue(LiveMessage.workoutEnded(sessionID: id).forWatch)
        XCTAssertTrue(LiveMessage.status(st).forWatch)
        XCTAssertFalse(LiveMessage.command(.end).forWatch)
        XCTAssertFalse(LiveMessage.strapReading(bpm: 120).forWatch)
        var b2 = Data()
        let more: [LiveMessage] = [.hello, .library([w]), .chooseWorkout(name: "30-15s"), .holding(pad: true, strap: false), .strapReading(bpm: 120)]
        for m in more { b2 += try LiveLink.frame(m) }
        XCTAssertEqual(LiveLink.unframe(&b2), more)
        XCTAssertEqual(w.target(at: 312), 9.0)
    }
}
