import XCTest
@testable import PadKit

final class TrainingPlanTests: XCTestCase {
    let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let start = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00 UTC

    func result(threshold: Double?, vo2max: Double?) -> FitnessTest.Result {
        FitnessTest.Result(date: start.addingTimeInterval(-86400), mode: .submaximal, age: 40, restingHR: nil, maxHR: 180,
                           maxHRMeasured: false, vo2max: vo2max, fitR2: 0.95, thresholdKmh: threshold, peakKmh: 10,
                           stages: [], hrZones: [], notes: [])
    }

    func plan(weeks: Int = 6, perWeek: Int = 3, threshold: Double = 9.0, vo2max: Double? = 45) throws -> TrainingPlan {
        try TrainingPlan(test: result(threshold: threshold, vo2max: vo2max), weeks: weeks, sessionsPerWeek: perWeek,
                         start: start, created: start.addingTimeInterval(-3600), calendar: utc)
    }

    func session(_ name: String, seconds: Double, end: Date) -> HealthSession {
        var a = Fit.Activity(start: end.addingTimeInterval(-seconds))
        a.samples = [Fit.Sample(time: end, distanceM: 2000, speedKmh: 8, heartRate: 150)]
        a.timerSeconds = seconds
        return HealthSession(activity: a, name: name)
    }

    func testPaces() {
        let p = TrainingPlan.paces(thresholdKmh: 9.0, vo2max: 45)
        XCTAssertEqual(p.vo2maxKmh, 12.5)
        XCTAssertEqual(p.thirtyKmh, 12.0)      // vVO2max 12.45 km/h, held at the pad's 12
        XCTAssertEqual(p.fourByFourKmh, 11.5)  // 92% of vVO2max
        XCTAssertEqual(p.easyKmh, 6.2)         // 6.5 is between a walk and a jog: walk instead
        XCTAssertEqual(p.recoveryKmh, 4.5)
        XCTAssertTrue(p.capped)
        // A walker: everything stays under the maximum and in order.
        let w = TrainingPlan.paces(thresholdKmh: 6.0, vo2max: nil)
        XCTAssertFalse(w.capped)
        XCTAssertLessThan(w.recoveryKmh, w.easyKmh)
        XCTAssertLessThan(w.easyKmh, w.thresholdKmh)
        XCTAssertLessThan(w.thresholdKmh, w.fourByFourKmh)
        XCTAssertLessThan(w.fourByFourKmh, w.thirtyKmh)
    }

    func testStructure() throws {
        for weeks in TrainingPlan.weekRange {
            for perWeek in TrainingPlan.sessionsPerWeekRange {
                let p = try plan(weeks: weeks, perWeek: perWeek)
                XCTAssertEqual(p.sessions.count, weeks * perWeek)
                XCTAssertEqual(Set(p.sessions.map(\.id)).count, p.sessions.count)
                XCTAssertEqual(Set(p.sessions.map(\.workout.name)).count, p.sessions.count)
                XCTAssertEqual(p.sessions.last?.kind, .retest)
                XCTAssertEqual(p.sessions.filter { $0.kind == .retest }.count, 1)
                XCTAssertEqual(p.sessions.map(\.day), p.sessions.map(\.day).sorted())
                for s in p.sessions {
                    XCTAssertGreaterThan(s.workout.duration, 0)
                    XCTAssertLessThanOrEqual(s.workout.peakKmh, 12)
                    XCTAssertTrue(s.workout.steps.allSatisfy { $0.speedFrom >= 1 && $0.speedEnd >= 1 })
                }
                XCTAssertTrue(p.sessions.contains { $0.kind == .norwegian4x4 })
                XCTAssertTrue(p.sessions.contains { $0.kind == .thirtyFifteen })
            }
        }
    }

    func testProgression() throws {
        let p = try plan(weeks: 8)
        func hardTime(_ w: Int, _ k: TrainingPlan.Kind) -> Int? {
            p.sessions.first { $0.week == w && $0.kind == k }.map { s in
                s.workout.steps.filter { $0.label.hasPrefix("Hard") || $0.label.hasPrefix("Threshold") }.reduce(0) { $0 + $1.duration }
            }
        }
        XCTAssertEqual(hardTime(1, .norwegian4x4), 3 * 240)
        XCTAssertEqual(hardTime(2, .norwegian4x4), 4 * 240)
        // Week 4 is the easier week; week 8 tapers.
        XCTAssertLessThan(hardTime(4, .norwegian4x4)!, hardTime(3, .norwegian4x4)!)
        XCTAssertEqual(hardTime(8, .norwegian4x4), 3 * 240)
        XCTAssertEqual(hardTime(1, .thirtyFifteen), 20 * 30)
        XCTAssertEqual(hardTime(3, .thirtyFifteen), 30 * 30)
        XCTAssertEqual(hardTime(2, .threshold), 3 * 10 * 60)
        XCTAssertGreaterThan(hardTime(7, .threshold)!, hardTime(2, .threshold)!)
        XCTAssertEqual(p.sessions.first { $0.week == 2 && $0.kind == .norwegian4x4 }?.workout.peakKmh, 11.6)
    }

    func testNeedsThreshold() {
        XCTAssertThrowsError(try TrainingPlan(test: result(threshold: nil, vo2max: 40), weeks: 4, sessionsPerWeek: 3, start: start))
    }

    func testTodayAndRecording() throws {
        var p = try plan(weeks: 4, perWeek: 3)
        let s1 = p.sessions[0]
        XCTAssertEqual(p.next, s1)
        XCTAssertEqual(p.due(s1, now: start, calendar: utc), .today)
        XCTAssertEqual(p.due(s1, now: start.addingTimeInterval(3 * 86400), calendar: utc), .overdue(days: 3))

        // A short attempt counts as partly done, and the plan moves on.
        p.record(session(s1.workout.name, seconds: 300, end: start.addingTimeInterval(3600)))
        XCTAssertEqual(p.completion(s1.id)?.outcome, .partial)
        XCTAssertEqual(p.next, p.sessions[1])
        XCTAssertEqual(p.due(p.sessions[1], now: start.addingTimeInterval(7200), calendar: utc), .upcoming(days: 2, doneToday: true))
        // The full session replaces it; a shorter copy (the other device) doesn't.
        p.record(session(s1.workout.name, seconds: Double(s1.workout.duration), end: start.addingTimeInterval(7200)))
        p.record(session(s1.workout.name, seconds: 600, end: start.addingTimeInterval(7300)))
        XCTAssertEqual(p.completion(s1.id)?.outcome, .done)
        XCTAssertEqual(p.completion(s1.id)?.averageHR, 150)
        XCTAssertEqual(p.completions.count, 1)
        XCTAssertNil(p.record(session("30-15s", seconds: 900, end: start)))

        p.mark(p.sessions[1].id, .skipped)
        XCTAssertEqual(p.next, p.sessions[2])
        XCTAssertEqual(p.doneCount, 1)
        p.unmark(p.sessions[1].id)
        XCTAssertEqual(p.next, p.sessions[1])

        // The retest is recorded from the fitness test result.
        for s in p.sessions.dropLast() { p.mark(s.id, .done) }
        XCTAssertEqual(p.next?.kind, .retest)
        var r = result(threshold: 9.5, vo2max: 47)
        r.date = start.addingTimeInterval(26 * 86400)
        XCTAssertEqual(p.record(test: r)?.kind, .retest)
        XCTAssertTrue(p.isComplete)
        XCTAssertEqual(p.progress, 1)
    }

    func testSuggestedStartLeavesARestDayAfterTheTest() {
        let today = utc.startOfDay(for: start)
        func suggested(_ daysAgo: Double) -> Date {
            TrainingPlan.suggestedStart(afterTest: start.addingTimeInterval(-daysAgo * 86400), now: start, calendar: utc)
        }
        XCTAssertEqual(suggested(0), today.addingTimeInterval(2 * 86400))
        XCTAssertEqual(suggested(1), today.addingTimeInterval(86400))
        XCTAssertEqual(suggested(2), today)
        XCTAssertEqual(suggested(30), today)
    }

    func testReschedule() throws {
        let day = 86400.0
        var p = try plan(weeks: 4)
        let before = p.sessions.map { p.date(of: $0, calendar: utc) }
        // Nothing done yet: the whole plan moves, start and all.
        p.reschedule(nextTo: start.addingTimeInterval(2 * day), calendar: utc)
        XCTAssertEqual(p.start, before[0].addingTimeInterval(2 * day))
        XCTAssertEqual(p.sessions.map { p.date(of: $0, calendar: utc) }, before.map { $0.addingTimeInterval(2 * day) })
        XCTAssertEqual(p.end(calendar: utc), before.last!.addingTimeInterval(2 * day))

        // With a session done, that one keeps its date and the rest move together, either way.
        p.mark("w1s1", .done)
        p.reschedule(nextTo: before[1].addingTimeInterval(7 * day), calendar: utc)
        XCTAssertEqual(p.date(of: p.sessions[0], calendar: utc), before[0].addingTimeInterval(2 * day))
        XCTAssertEqual(p.sessions.dropFirst().map { p.date(of: $0, calendar: utc) }, before.dropFirst().map { $0.addingTimeInterval(7 * day) })
        p.reschedule(nextTo: before[1].addingTimeInterval(3 * day), calendar: utc)
        XCTAssertEqual(p.date(of: p.sessions[1], calendar: utc), before[1].addingTimeInterval(3 * day))

        for s in p.sessions { p.mark(s.id, .done) }
        let done = p
        p.reschedule(nextTo: start, calendar: utc)
        XCTAssertEqual(p, done)
    }

    func testRoundTrip() throws {
        var p = try plan(weeks: 5, perWeek: 4)
        p.mark("w1s1", .done)
        let back = try TrainingPlan.decoder.decode(TrainingPlan.self, from: TrainingPlan.encoder.encode(p))
        XCTAssertEqual(back.sessions, p.sessions)
        XCTAssertEqual(back.completions.count, 1)
        XCTAssertEqual(back.start, p.start)
    }

    func testZoneMatcherDefaultsByType() throws {
        var p = try plan(weeks: 6, perWeek: 4)
        XCTAssertEqual(TrainingPlan.Kind.allCases.filter(p.usesZoneMatcher), [.easy, .long])
        p.setZoneMatcher(.easy, false)
        p.setZoneMatcher(.threshold, true)
        p.setZoneMatcher(.norwegian4x4, true)  // doesn't suit one
        XCTAssertEqual(TrainingPlan.Kind.allCases.filter(p.usesZoneMatcher), [.threshold, .long])
        let back = try TrainingPlan.decoder.decode(TrainingPlan.self, from: TrainingPlan.encoder.encode(p))
        XCTAssertEqual(back.zoneMatcher, p.zoneMatcher)
        p.setZoneMatcher(.easy, true)
        p.setZoneMatcher(.threshold, false)
        XCTAssertNil(p.zoneMatcher, "back to the defaults, as in plans from before the matcher")
    }

    func testZoneMatcherSteersOnlyTheMainPart() throws {
        let p = try plan(weeks: 6, perWeek: 4)
        let zones = FitnessTest.heartRateZones(maxHR: 180, restingHR: nil)
        for s in p.sessions {
            let m = p.matcher(for: s, zones: zones, maxHR: 180)
            XCTAssertEqual(m == nil, s.kind.matcherZone == nil, s.id)
            guard let m else { continue }
            XCTAssertEqual(m.low, zones[m.zone - 1].low)
            for i in s.workout.steps.indices {
                let step = s.workout.steps[i]
                let main = step.duration >= 480 && step.label != "Warm up"
                XCTAssertEqual(m.steps.contains(i), main, "\(s.id) \(step.label)")
            }
        }
        XCTAssertNil(p.matcher(for: p.sessions[1], zones: [], maxHR: nil), "no zones to go by")
    }

    func testThirtyFifteenKeepsYouRunning() throws {
        let p = try plan()
        XCTAssertEqual(p.paces.thirtyEasyKmh, 7.0)  // 55% of 12.5 is 6.9: run, don't shuffle
        let steps = try XCTUnwrap(p.sessions.first { $0.kind == .thirtyFifteen }).workout.steps
        XCTAssertEqual(steps.filter { $0.duration == 15 }.map(\.speedFrom), Array(repeating: 7.0, count: 20))
        // A walker's stays a walk, below the hard speed.
        let w = TrainingPlan.paces(thresholdKmh: 6.0, vo2max: nil)
        XCTAssertLessThanOrEqual(w.thirtyEasyKmh, 6.2)
        XCTAssertLessThan(w.thirtyEasyKmh, w.thirtyKmh)
    }

    func testOlderPlansGetTheNewThirtyFifteens() throws {
        let new = try plan(weeks: 6)
        var old = new
        for i in old.sessions.indices {  // as made before
            old.sessions[i].workout.steps = old.sessions[i].workout.steps.map { $0.duration == 15 ? Step(15, 4.5, nil, "Easy") : $0 }
        }
        let first = try XCTUnwrap(old.sessions.firstIndex { $0.kind == .thirtyFifteen })
        old.mark(old.sessions[first].id, .done)
        old.reschedule(nextTo: start.addingTimeInterval(86400), calendar: utc)
        var p = old
        p.updateThirtyFifteens()
        XCTAssertEqual(p.sessions[first], old.sessions[first], "what's done stays as it was done")
        XCTAssertEqual(p.sessions.map(\.day), old.sessions.map(\.day))
        XCTAssertNotEqual(p.sessions, old.sessions)
        for i in p.sessions.indices where i != first { XCTAssertEqual(p.sessions[i].workout, new.sessions[i].workout) }
        let once = p
        p.updateThirtyFifteens()
        XCTAssertEqual(p, once)
    }
}
