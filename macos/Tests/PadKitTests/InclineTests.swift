import XCTest
@testable import PadKit

/// The incline in bytes, workout files, zones and recordings. `OtherTreadmillTests` runs it on a belt.
final class InclineTests: XCTestCase {
    func testBytes() {
        XCTAssertEqual([UInt8](R3.cmdSetIncline(5.5)), [0x03, 55, 0])
        XCTAssertEqual([UInt8](R3.cmdSetIncline(-3)), [0x03, 0xE2, 0xFF])
        XCTAssertEqual(InclineRange(Data([0xE2, 0xFF, 0x96, 0, 5, 0])), InclineRange(minPct: -3, maxPct: 15, stepPct: 0.5))
        XCTAssertNil(InclineRange(Data([0, 0, 0, 0, 0, 0])), "the R3")
        XCTAssertNil(InclineRange(Data([0, 0])))
        let r = InclineRange(minPct: 0, maxPct: 12.5, stepPct: 1)
        XCTAssertEqual(r.nearest(3.4), 3)
        XCTAssertEqual(r.nearest(40), 12)
        XCTAssertEqual(r.nearest(-2), 0)
    }

    func testReading() throws {
        // Speed 5.00, incline -1.5 %, ramp angle not available, elapsed 60 s.
        let d = try XCTUnwrap(TreadmillData.parse(Data([0x08, 0x04, 0xF4, 0x01, 0xF1, 0xFF, 0xFF, 0x7F, 60, 0])))
        XCTAssertEqual(d.inclinePct, -1.5)
        XCTAssertTrue(d.hasIncline)
        XCTAssertEqual(d.elapsedS, 60)
        let none = try XCTUnwrap(TreadmillData.parse(Data([0x08, 0x04, 0xF4, 0x01, 0xFF, 0x7F, 0xFF, 0x7F, 60, 0])))
        XCTAssertFalse(none.hasIncline)
        XCTAssertEqual(none.elapsedS, 60)
    }

    func testWorkoutText() throws {
        let w = try parseWorkoutText("""
        5m 50-70% Warm up
        2x
          4m 5.0 @6% Steep hill
          2m 4.0 @-1.5
        1m 4.0 @home
        """)
        XCTAssertEqual(w.steps.map(\.incline), [nil, 6, -1.5, 6, -1.5, nil])
        XCTAssertEqual(w.steps.map(\.label), ["Warm up", "Steep hill", "", "Steep hill", "", "@home"])
        XCTAssertEqual(w.steps[1].summary, "4:00 @ 5.0 km/h, 6% Steep hill")
        XCTAssertTrue(w.clamped(min: 1, max: 6).hasIncline)
        XCTAssertFalse(w.level.hasIncline)
        XCTAssertThrowsError(try parseWorkoutText("4m 5.0 @6-8% Hill"))
        XCTAssertThrowsError(try parseWorkoutText("4m 5.0 @60%"))
        XCTAssertEqual(CuePlanner.describe(w.steps[1]), "Steep hill, 4 minutes at 5 kilometres per hour, 6 percent incline")
    }

    func testZwo() throws {
        let w = try parseZwo(Data("""
        <workout_file><name>Hills</name><workout>
        <SteadyState Duration="60" Power="0.8" Incline="0.05"/>
        <SteadyState Duration="60" Power="0.8" Incline="5"/>
        <SteadyState Duration="60" Power="0.8"/>
        </workout></workout_file>
        """.utf8), thresholdKmh: 10)
        XCTAssertEqual(w.steps.map(\.incline), [5, 5, nil])
    }

    func testOlderVersionsStepsStillDecode() throws {
        let s = try JSONDecoder().decode(Step.self, from: Data(#"{"duration":60,"speedFrom":5,"label":"Easy"}"#.utf8))
        XCTAssertNil(s.incline)
    }

    func testUphillIsHarder() {
        // ACSM, walking 5 km/h at 10 %: 0.1 x 83.33 + 1.8 x 83.33 x 0.1 + 3.5.
        XCTAssertEqual(FitnessTest.acsmVO2(kmh: 5, inclinePct: 10), 26.83, accuracy: 0.01)
        XCTAssertEqual(FitnessTest.acsmVO2(kmh: 10, inclinePct: 5), 44.33, accuracy: 0.01)
        XCTAssertEqual(FitnessTest.flatKmh(5, inclinePct: 0), 5)
        XCTAssertEqual(FitnessTest.acsmVO2(kmh: FitnessTest.flatKmh(5, inclinePct: 10)), 26.83, accuracy: 0.01)
        let w = Workout(name: "", steps: [Step(60, 5), Step(60, 5, nil, "", incline: 10)], thresholdKmh: 9)
        XCTAssertGreaterThan(w.zone(5, step: 1), w.zone(5, step: 0))
    }

    func testRecording() throws {
        let t0 = Date(timeIntervalSince1970: 1_766_000_000)
        var a = Fit.Activity(start: t0)
        a.samples = (0...100).map {
            Fit.Sample(time: t0.addingTimeInterval(Double($0)), distanceM: Double($0), speedKmh: 3.6, inclinePct: $0 <= 50 ? 10 : -2)
        }
        XCTAssertEqual(try XCTUnwrap(a.ascentM), 5, accuracy: 0.001)
        let back = try XCTUnwrap(Fit.decode(Fit.encode(a)))
        XCTAssertEqual(back.samples[10].inclinePct, 10)
        XCTAssertEqual(back.samples[80].inclinePct, -2)
        XCTAssertEqual(WorkoutSummary(HealthSession(activity: back, name: "Hills")).ascentM ?? 0, 5, accuracy: 0.001)

        a.samples = a.samples.map { var s = $0; s.inclinePct = nil; return s }
        XCTAssertNil(a.ascentM)
        XCTAssertNil(Fit.decode(Fit.encode(a))?.ascentM)
    }

    func testRecoveredRecordingKeepsTheIncline() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("incline-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let t0 = Date(timeIntervalSince1970: 1_766_000_000)
        let j = try XCTUnwrap(SessionJournal(url: url, id: UUID(), name: "Hills", start: t0))
        j.add(.init(time: t0.addingTimeInterval(1), distanceM: 1, speedKmh: 4, inclinePct: 3.5), clock: 1, kcal: 0, steps: 0)
        XCTAssertEqual(SessionJournal.recover(url)?.activity.samples.first?.inclinePct, 3.5)
    }
}
