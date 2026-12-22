import XCTest
@testable import PadKit

final class WatchHandoffTests: XCTestCase {
    private let id = UUID()
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private var start: LiveMessage { .workoutStarted(sessionID: id, name: "4x4", run: true) }
    private var end: LiveMessage { .workoutEnded(sessionID: id) }

    func testJoiningARunningWorkout() {
        var h = WatchHandoff()
        h.workoutStarted(start, opening: true)
        XCTAssertEqual(h.joined(at: now), [start])
        XCTAssertEqual(h.joined(at: now), [], "told once")
    }

    func testWorkoutOverBeforeTheWatchJoins() {
        var h = WatchHandoff()
        h.workoutStarted(start, opening: true)
        h.workoutEnded(end, at: now)
        XCTAssertEqual(h.joined(at: now.addingTimeInterval(5)), [start, end])
    }

    func testALaterWatchWorkoutIsLeftAlone() {
        var h = WatchHandoff()
        h.workoutStarted(start, opening: true)
        h.workoutEnded(end, at: now)
        XCTAssertEqual(h.joined(at: now.addingTimeInterval(WatchHandoff.grace + 1)), [])

        h.workoutStarted(start, opening: false)
        h.workoutEnded(end, at: now)
        XCTAssertEqual(h.joined(at: now), [], "the Watch was never asked to open")
    }

    func testNextWorkoutReplacesTheLast() {
        var h = WatchHandoff()
        h.workoutStarted(start, opening: true)
        h.workoutEnded(end, at: now)
        let next = LiveMessage.workoutStarted(sessionID: UUID(), name: "Free walk", run: false)
        h.workoutStarted(next, opening: true)
        XCTAssertEqual(h.joined(at: now), [next])
    }
}
