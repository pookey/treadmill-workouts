import XCTest
@testable import PadKit

final class PaceGuideTests: XCTestCase {
    /// Runs one step at the speeds given, half a second at a time. Returns each nudge with its second.
    private func nudges(_ g: inout PaceGuide, step: Int = 0, from: Double = 0, duration: Double, target: Double?, easy: Bool = false,
                        speed: (Double) -> Double?) -> [(Double, PaceHint)] {
        var out: [(Double, PaceHint)] = []
        for t in stride(from: 0.0, to: duration, by: 0.5) {
            let o = g.update(.init(time: from + t, step: step, into: t, duration: duration, target: target, speed: speed(t), easy: easy))
            if let n = o.nudge { XCTAssertEqual(o.hint, n); out.append((t, n)) }
        }
        return out
    }

    func testTooSlowIsSaidAfterSettlingAndRepeatedSparingly() {
        var g = PaceGuide()
        let n = nudges(&g, duration: 240, target: 12) { _ in 10.5 }
        XCTAssertEqual(n.map(\.1), Array(repeating: .faster, count: n.count))
        XCTAssertEqual(n.map(\.0), [28.0, 68, 108, 148, 188])
    }

    func testOnPaceIsSaidOnce() {
        var g = PaceGuide()
        let n = nudges(&g, duration: 240, target: 12) { $0 < 40 ? 13.5 : 12.1 }
        XCTAssertEqual(n.map(\.1), [.slower, .onPace])
        XCTAssertEqual(n[1].0, 44, accuracy: 1)
    }

    func testCloseEnoughIsLeftAlone() {
        var g = PaceGuide()
        XCTAssertTrue(nudges(&g, duration: 240, target: 12) { 12 + 0.55 * sin($0 / 7) }.isEmpty)
        XCTAssertTrue(nudges(&g, step: 1, from: 240, duration: 240, target: 5) { _ in 5.35 }.isEmpty, "at least 0.4 km/h")
    }

    func testBriefWobbleIsLeftAlone() {
        var g = PaceGuide()
        XCTAssertTrue(nudges(&g, duration: 240, target: 12) { Int($0) % 20 < 7 ? 13.5 : 12 }.isEmpty)
    }

    func testShortStepsAndNoSpeedAndFree() {
        var g = PaceGuide()
        XCTAssertTrue(nudges(&g, duration: 30, target: 14) { _ in 8 }.isEmpty)
        XCTAssertTrue(nudges(&g, step: 1, from: 30, duration: 300, target: 14) { _ in nil }.isEmpty)
        XCTAssertTrue(nudges(&g, step: 2, from: 330, duration: 300, target: nil) { _ in 8 }.isEmpty)
    }

    func testEasyStepsOnlyEaseOff() {
        var g = PaceGuide()
        XCTAssertTrue(nudges(&g, duration: 180, target: 8, easy: true) { _ in 4 }.isEmpty)
        XCTAssertTrue(nudges(&g, step: 1, from: 180, duration: 180, target: 10, easy: true) { _ in 10.9 }.isEmpty)
        XCTAssertEqual(nudges(&g, step: 2, from: 360, duration: 60, target: 10, easy: true) { _ in 11.5 }.map(\.1), [.slower])
        XCTAssertEqual(nudges(&g, step: 3, from: 420, duration: 180, target: 10, easy: true) { $0 < 40 ? 11.5 : 5 }.map(\.1), [.slower],
                       "walking isn't on pace")
    }

    func testLongerQuietAfterABigChange() {
        var g = PaceGuide()
        _ = nudges(&g, duration: 60, target: 7, easy: true) { _ in 7 }
        let n = nudges(&g, step: 1, from: 60, duration: 240, target: 13) { _ in 11 }
        XCTAssertEqual(n.first?.0 ?? 0, 43, accuracy: 1)
    }

    func testStandingAtACrossing() {
        var g = PaceGuide()
        let n = nudges(&g, duration: 240, target: 12) { t in
            switch t { case ..<60: 12; case ..<100: 0; case ..<112: (t - 100); default: 12 }
        }
        XCTAssertTrue(n.isEmpty, "\(n)")
    }

    func testAdjustingGivesTimeToFollow() {
        var g = PaceGuide(), said: [Double] = []
        for t in stride(from: 0.0, to: 200, by: 0.5) {
            let o = g.update(.init(time: t, step: 0, into: t, duration: 200, target: t < 100 ? 12 : 13, speed: 12, easy: false))
            if o.nudge != nil { said.append(t) }
        }
        XCTAssertEqual(said.first ?? 0, 123, accuracy: 1)
    }

    func testRampKeepsItsGuidance() {
        var g = PaceGuide(), said: [PaceHint] = []
        for t in stride(from: 0.0, to: 120, by: 0.5) {
            let o = g.update(.init(time: t, step: 0, into: t, duration: 120, target: ((3 + 2 * t / 120) * 10).rounded() / 10, speed: 8, easy: true))
            if let n = o.nudge { said.append(n) }
        }
        XCTAssertEqual(said, [.slower, .slower])
    }

    func testRepeatedStepStartsAfresh() {
        var g = PaceGuide()
        _ = nudges(&g, duration: 30 + 30, target: 12) { _ in 10 }
        XCTAssertGreaterThanOrEqual(nudges(&g, from: 60, duration: 100, target: 12) { _ in 10 }.first?.0 ?? 0, 28)
    }

    func testWhatIsEasy() {
        let w = Workout(name: "", steps: [Step(600, 6, 9, "Warm up"), Step(240, 12.7, nil, "Hard"), Step(180, 7, nil, "Easy"),
                                          Step(600, 10, 12), Step(60, 12, nil, "Cool down"), Step(60, 11)], thresholdKmh: 12)
        XCTAssertEqual((0..<6).map(w.isEasy), [true, false, true, true, true, false])
    }

    func testSpokenPace() {
        let w = Workout(name: "", steps: [Step(60, 5, 9, "Warm up"), Step(240, 11), Step(15, 6, nil, "Easy"), Step(300, 9, 5, "Cool down")],
                        thresholdKmh: 12)
        XCTAssertEqual(CuePlanner.describeOutside(w.steps[0], in: w), "Warm up, 1 minute, building from a walk or jog to 6 minutes 40 per kilometre")
        XCTAssertEqual(CuePlanner.announcement(after: 0, in: w, outdoor: true), "Next: 4 minutes at 5 minutes 27 per kilometre")
        XCTAssertEqual(CuePlanner.announcement(after: 1, in: w, outdoor: true), "Next: Easy, 15 seconds, walk or jog")
        XCTAssertEqual(CuePlanner.announcement(after: 2, in: w, outdoor: true),
                       "Next: Cool down, 5 minutes, easing from 6 minutes 40 to a walk or jog")
        XCTAssertEqual(CuePlanner.announcement(after: 3, in: w, outdoor: true), "Last 10 seconds")
        XCTAssertEqual(CuePlanner.announcement(after: 1, in: w), "Next: Easy, 15 seconds at 6 kilometres per hour")
        // Somebody whose hard is 6 km/h wants to know how fast.
        let walk = Workout(name: "", steps: [Step(60, 3), Step(60, 6)], thresholdKmh: 6)
        XCTAssertEqual(CuePlanner.announcement(after: 0, in: walk, outdoor: true), "Next: 1 minute at 10 minutes per kilometre")
        XCTAssertEqual(CuePlanner.spoken(.faster), "Speed up")
    }
}
