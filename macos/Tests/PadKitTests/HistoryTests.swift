import XCTest
@testable import PadKit

final class HistoryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_766_000_000)

    private func activity(minutes: Int = 10, at start: Date? = nil) -> Fit.Activity {
        let s0 = start ?? t0
        var a = Fit.Activity(start: s0)
        a.samples = (0...(minutes * 60)).map {
            Fit.Sample(time: s0.addingTimeInterval(Double($0)), distanceM: Double($0) * 1.5, speedKmh: 5.4, cadenceSpm: 110,
                       heartRate: $0 < 300 ? 110 : 140)
        }
        a.laps = [Fit.Lap(start: s0, end: s0.addingTimeInterval(Double(minutes * 60)), startDistanceM: 0, endDistanceM: Double(minutes * 90))]
        a.kcal = 55; a.steps = 1100; a.timerSeconds = Double(minutes * 60)
        return a
    }

    func testFitRoundTrip() throws {
        let a = activity()
        let back = try XCTUnwrap(Fit.decode(Fit.encode(a)))
        XCTAssertEqual(back.start, a.start)
        XCTAssertEqual(back.samples.count, a.samples.count)
        XCTAssertEqual(back.samples[400].heartRate, 140)
        XCTAssertEqual(back.samples[400].speedKmh, 5.4, accuracy: 0.01)
        XCTAssertEqual(back.samples[400].cadenceSpm, 110)
        XCTAssertEqual(back.samples.last?.distanceM, 900)
        XCTAssertEqual(back.kcal, 55); XCTAssertEqual(back.steps, 1100); XCTAssertEqual(back.timerSeconds, 600)
        var bad = Fit.encode(a); bad[200] ^= 0xFF
        XCTAssertNil(Fit.decode(bad))
        XCTAssertNil(Fit.decode(Data("hello".utf8)))
    }

    func testSummaryAndZones() {
        let s = WorkoutSummary(HealthSession(activity: activity(), name: "Walk"))
        XCTAssertEqual(s.maxHR, 140)
        XCTAssertEqual(s.averageHR, 125)
        let zones = FitnessTest.heartRateZones(maxHR: 200, restingHR: nil)  // Z1 100, Z2 120, Z3 140
        XCTAssertEqual(s.secondsInZones(zones), [300, 0, 301, 0, 0])
        // Read back from its FIT file, it's recognised as the same workout.
        let again = WorkoutSummary(HealthSession(activity: Fit.decode(Fit.encode(activity()))!, name: "Walk", id: History.id(forStart: t0)))
        XCTAssertNotEqual(again.id, s.id)
        XCTAssertEqual(History.merge([s], [again]).count, 1)
        XCTAssertEqual(History.id(forStart: t0), History.id(forStart: t0))
    }

    /// Older versions saved where the workout had got to, skipped steps included, as the time walked.
    func testTimeWithSkippedStepsIsCorrected() {
        var a = activity()
        a.timerSeconds = 3600
        let fixed = HealthSession(activity: a, name: "Test")
        XCTAssertEqual(fixed.activeSeconds, 600)
        var old = fixed
        old.activeSeconds = 3600
        XCTAssertEqual(WorkoutSummary(old).activeSeconds, 600)
        var kept = WorkoutSummary(fixed)
        kept.activeSeconds = 3600
        XCTAssertEqual(History.merge([kept], [WorkoutSummary(old)]).map(\.activeSeconds), [600])
        XCTAssertEqual(History.merge([WorkoutSummary(old)], [kept]).map(\.activeSeconds), [600])
    }

    func testWeeks() {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let day = 86400.0
        let all = [0, 1, 7, 100].map { WorkoutSummary(HealthSession(activity: activity(at: t0.addingTimeInterval(-Double($0) * day)), name: "W")) }
        // t0 is Wednesday 17 Dec 2025.
        let w = History.weeks(all, count: 4, now: t0, calendar: cal)
        XCTAssertEqual(w.map(\.workouts), [0, 0, 1, 2])
        XCTAssertEqual(w.last?.distanceM, 1800)
        XCTAssertEqual(History.name(fromFit: "2026-12-21-1624-Fitness-test.fit"), "Fitness test")
    }

    func testPercentOfThreshold() throws {
        let w = try parseWorkoutText("5m 50-70% Warm up\n4m 105% Hard\n1m 3.0", thresholdKmh: 10)
        XCTAssertEqual(w.steps[0], Step(300, 5, 7, "Warm up"))
        XCTAssertEqual(w.steps[1].speedFrom, 10.5)
        XCTAssertEqual(w.steps[2].speedFrom, 3)
        XCTAssertEqual(w.thresholdKmh, 10)
        XCTAssertEqual(w.zoneName(at: 310), "Hard")
        XCTAssertNil(try parseWorkoutText("5m 3").thresholdKmh)
        XCTAssertThrowsError(try parseWorkoutText("5m 50%-3"))
        XCTAssertThrowsError(try parseWorkoutText("5m x%"))
        for (_, text) in BuiltinWorkouts.outdated { XCTAssertNoThrow(try parseWorkoutText(text)) }
    }
}
