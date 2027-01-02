import XCTest
@testable import PadKit

final class ZoneGoalTests: XCTestCase {
    private func goal(_ seconds: Int = 1800) -> ZoneGoal {
        ZoneGoal(zone: 2, low: 120, high: 133, step: 1, plannedSeconds: 1500, seconds: seconds)
    }

    func testSuggestsThePlannedLengthToFiveMinutes() {
        for (planned, minutes) in [(1500, 25), (2220, 35), (2520, 40), (300, 10), (9000, 90)] {
            XCTAssertEqual(ZoneGoal(zone: 2, low: 120, high: 133, step: 1, plannedSeconds: planned).seconds, minutes * 60)
        }
    }

    func testOnlyTheZoneCounts() {
        var g = goal()
        for (i, hr) in [119, 120, 133, 134].enumerated() { g.advance(1, into: Double(i + 1), hr: hr) }
        XCTAssertEqual(g.inZone, 2)
        XCTAssertEqual(g.left, 1798)
        XCTAssertFalse(g.counting)
    }

    func testStopsAtTheLimit() {
        var g = goal()
        XCTAssertEqual(g.maxSeconds, 2700)
        for i in 1...2699 { g.advance(1, into: Double(i), hr: 100) }
        XCTAssertEqual(g.left, 1)
        XCTAssertTrue(g.counting, "the last stretch before the limit runs down, so the end is announced")
        g.advance(1, into: 2700, hr: 100)
        XCTAssertEqual(g.left, 0)
        XCTAssertEqual(g.inZone, 0)
    }

    /// Each cue once, however often the time left stops on the way, on a device that only hears once a second.
    func testCuesPlayOnceAsTheEndMoves() {
        var g = goal(600)
        var w = Workout(name: "Easy", steps: [Step(60, 4, nil, "Warm up"), Step(600, 6, nil, "Easy"), Step(60, 4, nil, "Cool down")])
        func status(_ clock: Double) -> LiveStatus {
            var s = LiveStatus(sessionID: UUID(), device: "", workout: w, isTest: false, state: "running", message: "", clock: clock,
                               speedKmh: 6, distanceM: 0, steps: 0, kcal: 0, cadence: 0, heartRate: nil)
            s.zoneGoal = g
            return s
        }
        var was = status(60), cues: [Cue] = [], into = 0.0
        while into < 1400 {
            into += 1.03
            if was.goalNow != nil {
                g.advance(1.03, into: into, hr: Int(into) % 5 < 2 && into > 30 ? 140 : 125)
                w.steps[1].duration = g.left > 0 ? Int((into + g.left).rounded(.up)) : max(1, Int(into))
            }
            let now = status(60 + into)
            cues += CuePlanner.cues(from: was, to: now)
            was = now
            if now.goalNow == nil { break }
        }
        XCTAssertEqual(cues.filter { $0 != .countdown(1) },
                       [.say("Next: Cool down, 1 minute at 4 kilometres per hour"), .countdown(3), .countdown(2), .stepStarted(2)])
        XCTAssertEqual(cues.filter { $0 == .countdown(1) }.count, 1)
    }

    func testStatusFromOlderVersions() throws {
        var s = LiveStatus(sessionID: UUID(), device: "", workout: Workout(name: "", steps: [Step(60, 4)]), isTest: false, state: "running",
                           message: "", clock: 20, speedKmh: 4, distanceM: 0, steps: 0, kcal: 0, cadence: 0, heartRate: nil)
        XCTAssertEqual(s.stepLeft, 40)
        XCTAssertFalse(s.waitingForZone)
        s.zoneGoal = goal()
        guard case let .status(back) = try LiveMessage.decode(LiveMessage.status(s).encoded()) else { return XCTFail() }
        XCTAssertEqual(back, s)
    }
}
