import XCTest
@testable import PadKit

final class WorkoutTallyTests: XCTestCase {
    private let id = UUID()
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func status(_ clock: Double, hr: Int? = nil, id: UUID? = nil) -> LiveStatus {
        LiveStatus(sessionID: id ?? self.id, device: "iPhone", workout: Workout(name: "4x4", steps: [Step(600, 5)]), isTest: false,
                   state: "running", message: "", clock: clock, speedKmh: 5, distanceM: Int(clock), steps: 0, kcal: 0,
                   cadence: 0, heartRate: hr)
    }

    func testTimeAndAverageHeartRate() {
        var t = WorkoutTally(status(0), at: start)
        t.add(status(10, hr: 100), at: start.addingTimeInterval(10))
        t.add(status(40, hr: 140), at: start.addingTimeInterval(40))
        XCTAssertEqual(t.movingSeconds, 40)
        XCTAssertEqual(t.averageHeartRate, 130)
        XCTAssertEqual(t.last.distanceM, 40)
    }

    func testASkippedStepIsNotMovingTime() {
        var t = WorkoutTally(status(0), at: start)
        t.add(status(300), at: start.addingTimeInterval(2))
        XCTAssertEqual(t.movingSeconds, 2)
    }

    func testAPauseAndALostLink() {
        var t = WorkoutTally(status(0), at: start)
        t.add(status(0), at: start.addingTimeInterval(60))    // paused
        t.add(status(90), at: start.addingTimeInterval(150))  // no updates for a minute and a half
        XCTAssertEqual(t.movingSeconds, 90)
    }

    func testNoAverageWhenMostOfItWasMissed() {
        var t = WorkoutTally(status(500), at: start)  // the Watch joined late
        t.add(status(510, hr: 150), at: start.addingTimeInterval(10))
        XCTAssertEqual(t.movingSeconds, 510)
        XCTAssertNil(t.averageHeartRate)
    }

    func testAnotherWorkoutIsIgnored() {
        var t = WorkoutTally(status(5), at: start)
        t.add(status(50, id: UUID()), at: start.addingTimeInterval(45))
        XCTAssertEqual(t.last.clock, 5)
    }
}
