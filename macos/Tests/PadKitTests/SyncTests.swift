import XCTest
@testable import PadKit

final class SyncTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_766_000_000)
    private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    func testSettings() {
        let mine: [String: SyncPacket.Setting] = ["age": .init(value: 40, at: at(0)), "rest": .init(value: 0, at: .distantPast), "max": .init(value: 180, at: at(50))]
        let theirs: [String: SyncPacket.Setting] = ["age": .init(value: 41, at: at(10)), "rest": .init(value: 55, at: .distantPast),
                                                    "max": .init(value: 170, at: at(20)), "new": .init(value: 1, at: at(1))]
        XCTAssertEqual(Set(Sync.newer(theirs, than: mine).keys), ["age", "rest", "new"])
        XCTAssertTrue(Sync.newer(mine, than: theirs).keys.sorted() == ["max"])
    }

    func testWorkoutFiles() {
        // First sight of the folder, then an edit and a deletion.
        var known = Sync.track([:], folder: ["a.txt": .init(text: "1", at: at(0)), "b.txt": .init(text: "2", at: at(0))], now: at(5))
        known = Sync.track(known, folder: ["a.txt": .init(text: "1b", at: at(100))], now: at(200))
        XCTAssertEqual(known["a.txt"], .init(text: "1b", at: at(100)))
        XCTAssertEqual(known["b.txt"], .init(text: nil, at: at(200)))
        let other: [String: SyncPacket.File] = ["a.txt": .init(text: "1", at: at(0)), "b.txt": .init(text: "2", at: at(0)), "c.zwo": .init(text: "3", at: at(0))]
        XCTAssertEqual(Set(Sync.newer(known, than: other).keys), ["a.txt", "b.txt"])
        XCTAssertEqual(Set(Sync.newer(other, than: known).keys), ["c.zwo"], "the deleted file doesn't come back")
        for bad in ["../x.txt", ".hidden.txt", "x.sh", "a/b.txt"] {
            XCTAssertTrue(Sync.newer([bad: SyncPacket.File(text: "x", at: at(0))], than: [:]).isEmpty, bad)
        }
    }

    private func plan() throws -> TrainingPlan {
        let r = FitnessTest.Result(date: at(-1000), mode: .maximal, age: 40, restingHR: nil, maxHR: 180, maxHRMeasured: true, vo2max: 45, fitR2: 1,
                                   thresholdKmh: 9, peakKmh: 12, stages: [], hrZones: [], notes: [])
        return try TrainingPlan(test: r, weeks: 4, sessionsPerWeek: 3, start: t0, created: t0)
    }

    func testPlanKeepsWhatWasDoneOnEitherSide() throws {
        var a = try plan(), b = a
        XCTAssertEqual(a.testMode, .maximal)
        a.mark("w1s1", .done, at: at(100))
        b.mark("w1s2", .done, at: at(200))
        let m = try XCTUnwrap(Sync.merge(.init(plan: a, at: at(100)), .init(plan: b, at: at(200)))?.plan)
        XCTAssertTrue(m.isFinished("w1s1") && m.isFinished("w1s2"))
        // Cleared on one side after it was done: it stays cleared, whichever side merges.
        var c = m
        c.unmark("w1s1", at: at(300))
        for r in [Sync.merge(.init(plan: m, at: at(200)), .init(plan: c, at: at(300))), Sync.merge(.init(plan: c, at: at(300)), .init(plan: m, at: at(400)))] {
            XCTAssertEqual(r?.plan?.isFinished("w1s1"), false)
            XCTAssertEqual(r?.plan?.isFinished("w1s2"), true)
        }
        // Deleted later: gone.
        XCTAssertNil(try XCTUnwrap(Sync.merge(.init(plan: m, at: at(200)), .init(plan: nil, at: at(500)))).plan)
    }

    func testPacketTravels() throws {
        var p = SyncPacket()
        p.settings["age"] = .init(value: 40, at: t0)
        p.plan = .init(plan: try plan(), at: t0)
        p.files["a.txt"] = .init(text: "5m 3", at: t0)
        var a = Fit.Activity(start: t0)
        a.samples = (0...90).map { Fit.Sample(time: at(Double($0)), distanceM: Double($0), speedKmh: 3.6, heartRate: 100) }
        p.history = [WorkoutSummary(HealthSession(activity: a, name: "Walk"))]
        var buffer = try LiveLink.frame(.sync(p))
        guard case let .sync(back)? = LiveLink.unframe(&buffer).first else { return XCTFail("no message") }
        XCTAssertEqual(back, p)
        XCTAssertFalse(LiveMessage.sync(p).forWatch)
    }
}
