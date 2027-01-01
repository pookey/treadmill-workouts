import XCTest
@testable import PadKit

final class BodyTurnTests: XCTestCase {
    /// A made-up body (the app's 3D figure) turning once, as a camera 2.5 m away sees it: uneven speed, a little
    /// sway, joints up to a pixel off. `truth` is the tape's length round the figure at each level.
    private struct Fixture: Decodable {
        struct Frame: Decodable { var time: Double, runs: [Int], joints: [String: [Double]] }
        var heightCm: Double, width: Int, height: Int, truth: [String: Double], limbs: [String: Double], frames: [Frame]
    }
    private static let fixture: Fixture = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/body-turn.json")
        return try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }()
    private static let samples: [BodyTurn.Sample] = fixture.frames.map { f in
        var on = false, pixels: [Bool] = []
        for n in f.runs { pixels += Array(repeating: on, count: n); on.toggle() }
        var joints: [BodyJoint: BodyPoint] = [:]
        for (k, p) in f.joints { joints[BodyJoint(rawValue: k)!] = BodyPoint(x: p[0], y: p[1]) }
        return .init(time: f.time, frame: BodyFrame(view: .front, mask: BodyMask(width: fixture.width, height: fixture.height, pixels: pixels)!, joints: joints))
    }
    private var profile: BodyProfile { BodyProfile(heightCm: Self.fixture.heightCm, sex: .male) }

    func testTorsoSizesFollowTheTape() throws {
        let r = try BodyTurn.measure(Self.samples, profile: profile)
        for (name, cm) in Self.fixture.truth where name != "chest" {
            XCTAssertEqual(try XCTUnwrap(r.sizes[BodyPart(rawValue: name)!]), cm, accuracy: 0.025 * cm, name)
        }
    }

    func testTheWayRound() throws {
        let n = Self.samples.count
        let angle = try XCTUnwrap(BodyTurn.angles(Self.samples))
        for (i, a) in angle.enumerated() {
            let real = 2 * Double.pi * min(max(Double(i) / Double(n - 1) + 0.02 * sin(Double(i)), 0), 1)
            XCTAssertEqual(a, real, accuracy: 0.35, "frame \(i)")
        }
        XCTAssertEqual(angle, angle.sorted())
    }

    func testCountsTheQuarters() {
        let s = Self.samples, n = s.count
        XCTAssertEqual(BodyTurn.quarters(Array(s[..<4])), 0)
        XCTAssertEqual(BodyTurn.quarters(Array(s[..<(n * 3 / 10)])), 1)
        XCTAssertEqual(BodyTurn.quarters(Array(s[..<(n * 55 / 100)])), 2)
        XCTAssertEqual(BodyTurn.quarters(Array(s[..<(n * 8 / 10)])), 3)
        XCTAssertEqual(BodyTurn.quarters(s), 4)
    }

    func testRefusesHalfATurnAndTooFewMoments() {
        let s = Self.samples
        XCTAssertThrowsError(try BodyTurn.measure(Array(s[..<26]), profile: profile)) { XCTAssertEqual($0 as? BodyTurn.Problem, .notRound) }
        XCTAssertThrowsError(try BodyTurn.measure(Array(s[..<10]), profile: profile)) { XCTAssertEqual($0 as? BodyTurn.Problem, .tooFew) }
    }

    func testAnArmAgainstTheBodyDoesNotCount() throws {
        // An ellipse 34 by 24, arms joining for a tenth of the turn on each side.
        var w: [(angle: Double, width: Double)] = []
        for i in 0..<80 {
            let a = Double(i) / 79 * 2 * Double.pi, x = 17 * cos(a), y = 12 * sin(a)
            let arm = (10..<14).contains(i) || (50..<54).contains(i)
            w.append((a, 2 * (x * x + y * y).squareRoot() + (arm ? 8 : 0)))
        }
        XCTAssertEqual(try XCTUnwrap(BodyTurn.meanWidth(w)) * .pi, 91.9, accuracy: 0.6)
    }

    func testScatterIsWithinADay() throws {
        let day = Date(timeIntervalSince1970: 1_800_000_000), p = profile
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        var rounds: [BodyTurnRound] = [], checkIns: [BodyCheckIn] = []
        // Two days, with a waist 4 cm smaller on the second: that isn't scatter.
        for (i, off) in [-1.0, 0, 1, -1, 0, 1].enumerated() {
            let date = day.addingTimeInterval(Double(i) * 300 + (i > 2 ? 86400 * 3 : 0)), waist = i > 2 ? 84.0 : 88.0
            let c = BodyCheckIn(date: date, profile: p, result: BodyResult(sizes: [.waist: BodySize(cm: waist + 2 * off, spread: nil, shots: 5)], bodyFat: nil, front: BodyOutline(rings: []), side: BodyOutline(rings: [])), tape: [:])
            checkIns.append(c)
            rounds.append(BodyTurnRound(date: date, arms: .out, profile: p, checkIn: c.id, result: .init(sizes: [.waist: waist + off], asPhotos: [:], frames: 80)))
        }
        rounds.append(BodyTurnRound(date: day, arms: .behindHead, profile: p, result: .init(sizes: [.chest: 99, .waist: 70], asPhotos: [:], frames: 80)))
        let t = BodyTurnTest(rounds: rounds, checkIns: checkIns, calendar: calendar)
        XCTAssertEqual(t.rows.map(\.part), [.waist])
        XCTAssertEqual(try XCTUnwrap(t.videoScatter), 1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(t.photoScatter), 2, accuracy: 0.001)
        XCTAssertEqual(t.rows[0].video?.count, 6)
        XCTAssertEqual(t.chestBehindHead?.mean, 99)
    }
}
