import XCTest
@testable import PadKit

final class CueTests: XCTestCase {
    let w = Workout(name: "T", steps: [Step(60, 4.0, nil, "Warm up"), Step(30, 9.0), Step(6, 5.5), Step(90, 3.0, 5.0, "Cool down")])

    /// Every cue from walking the whole workout in half-second ticks, in order.
    private func walk(_ w: Workout, dt: Double = 0.5) -> [Cue] {
        var out: [Cue] = [], t = 0.0
        while t < Double(w.duration) + 1 { out += CuePlanner.cues(for: w, from: t, to: t + dt); t += dt }
        return out
    }

    func testWholeWorkout() {
        XCTAssertEqual(walk(w), [
            .say("Next: 30 seconds at 9 kilometres per hour"), .countdown(3), .countdown(2), .countdown(1), .stepStarted(1),
            .say("Next: 6 seconds at 5.5 kilometres per hour"), .countdown(3), .countdown(2), .countdown(1), .stepStarted(2),
            // 6 s step: announced as it starts, then 3-2-1.
            .say("Next: Cool down, 1 minute 30 seconds rising from 3 to 5 kilometres per hour"),
            .countdown(3), .countdown(2), .countdown(1), .stepStarted(3),
            .say("Last 10 seconds"), .countdown(3), .countdown(2), .countdown(1), .stepStarted(4),
        ])
    }

    func testOneSecondTicksGiveTheSameCues() {
        XCTAssertEqual(walk(w, dt: 1), walk(w))
        XCTAssertEqual(walk(w, dt: 1.3), walk(w))
    }

    func testCountdownTimes() {
        XCTAssertEqual(CuePlanner.cues(for: w, from: 56.9, to: 57.0), [.countdown(3)])
        XCTAssertEqual(CuePlanner.cues(for: w, from: 58.5, to: 59.2), [.countdown(1)])
        XCTAssertEqual(CuePlanner.cues(for: w, from: 59.5, to: 60.0), [.stepStarted(1)])
        XCTAssertEqual(CuePlanner.cues(for: w, from: 49.5, to: 50.0), [.say("Next: 30 seconds at 9 kilometres per hour")])
        XCTAssertEqual(CuePlanner.cues(for: w, from: 20, to: 21), [])
    }

    func testSkipGivesOnlyTheStepChange() {
        XCTAssertEqual(CuePlanner.cues(for: w, from: 12, to: 60), [.stepStarted(1)])
        XCTAssertEqual(CuePlanner.cues(for: w, from: 100, to: 186), [.stepStarted(4)])
        XCTAssertEqual(CuePlanner.cues(for: w, from: 10, to: 10), [])
        XCTAssertEqual(CuePlanner.cues(for: w, from: 10, to: 5), [])
    }

    func testTinySteps() {
        let t = Workout(name: "Tiny", steps: [Step(2, 3), Step(1, 4), Step(10, 5)])
        let cues = walk(t)
        XCTAssertEqual(cues.filter { if case .stepStarted = $0 { true } else { false } }, [.stepStarted(1), .stepStarted(2), .stepStarted(3)])
        XCTAssertEqual(cues.first, .say("Next: 1 second at 4 kilometres per hour"))
    }

    func testSpokenWords() {
        XCTAssertEqual(CuePlanner.spokenDuration(1), "1 second")
        XCTAssertEqual(CuePlanner.spokenDuration(60), "1 minute")
        XCTAssertEqual(CuePlanner.spokenDuration(125), "2 minutes 5 seconds")
        XCTAssertEqual(CuePlanner.spoken(9.0), "9")
        XCTAssertEqual(CuePlanner.spoken(5.25), "5.3")
        XCTAssertEqual(CuePlanner.describe(Step(45, 6.0, nil, "Stage 3")), "45 seconds at 6 kilometres per hour")
    }
}
