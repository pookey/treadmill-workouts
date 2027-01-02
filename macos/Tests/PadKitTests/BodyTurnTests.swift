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
            let share = try XCTUnwrap(r.sizes[BodyPart(rawValue: name)!]) / cm
            XCTAssertTrue((0.95...1.03).contains(share), "\(name) \(share)")
        }
    }

    /// The web page's copy (web/site/js/turn.js) is tested on the same turn, and has to give what this gives.
    func testTheWebPageIsCheckedAgainstWhatThisMeasures() throws {
        let file = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../web/test/turn.json").standardized
        var now: [String: [String: Double]] = [:]
        for arms in BodyTurn.Arms.allCases {
            let r = try BodyTurn.measure(Self.samples, arms: arms, profile: profile)
            now[arms == .out ? "out" : "up"] = Dictionary(uniqueKeysWithValues: r.sizes.map { ($0.key.rawValue, ($0.value * 1000).rounded() / 1000) })
        }
        if ProcessInfo.processInfo.environment["WRITE_WEB_FIXTURES"] != nil {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .prettyPrinted]
            try e.encode(now).write(to: file)
        }
        let kept = try JSONDecoder().decode([String: [String: Double]].self, from: Data(contentsOf: file))
        for (arms, sizes) in now {
            XCTAssertEqual(kept[arms]?.keys.sorted(), sizes.keys.sorted())
            for (k, v) in sizes { XCTAssertEqual(try XCTUnwrap(kept[arms]?[k]), v, accuracy: 0.01, k) }
        }
    }

    func testStandingStillBeforeAndAfterIsNoPartOfTheTurn() throws {
        let turn = Self.samples, first = turn[0], last = turn[turn.count - 1], step = 0.6, start = 10 * step - first.time
        let all = (0..<10).map { BodyTurn.Sample(time: Double($0) * step, frame: first.frame) }
            + turn.map { BodyTurn.Sample(time: $0.time + start, frame: $0.frame) }
            + (1...12).map { BodyTurn.Sample(time: last.time + start + Double($0) * step, frame: last.frame) }
        let angle = try XCTUnwrap(BodyTurn.angles(all))
        XCTAssertTrue(angle.prefix(9).allSatisfy { $0 < 0.1 } && angle.suffix(7).allSatisfy { $0 > 2 * .pi - 0.1 }, "\(angle)")
        let still = try BodyTurn.measure(all, profile: profile), alone = try BodyTurn.measure(turn, profile: profile)
        for p in [BodyPart.waist, .highHips, .hips] { XCTAssertEqual(still.sizes[p]!, alone.sizes[p]!, accuracy: 1, p.rawValue) }
    }

    /// Nobody turns quite on the spot: coming a fifth nearer on the way round mustn't change the sizes.
    func testComingNearerChangesNothing() throws {
        let n = Self.samples.count
        let moved = Self.samples.enumerated().map { i, s -> BodyTurn.Sample in
            let k = 0.84 + 0.16 * Double(i) / Double(n - 1), m = s.frame.mask, w = m.width, h = m.height
            var out = [Bool](repeating: false, count: w * h)
            for y in 0..<h {
                let v = Int((Double(y) - 20) / k) + 20
                guard v >= 0, v < h else { continue }
                for x in 0..<w { let u = Int((Double(x - w / 2) / k).rounded()) + w / 2; if u >= 0, u < w { out[y * w + x] = m.pixels[v * w + u] } }
            }
            let joints = s.frame.joints.mapValues { BodyPoint(x: ($0.x - Double(w / 2)) * k + Double(w / 2), y: ($0.y - 20) * k + 20) }
            return .init(time: s.time, frame: BodyFrame(view: .front, mask: BodyMask(width: w, height: h, pixels: out)!, joints: joints))
        }
        let still = try BodyTurn.measure(Self.samples, profile: profile), near = try BodyTurn.measure(moved, profile: profile)
        XCTAssertEqual(near.frames, still.frames)
        for p in [BodyPart.waist, .highHips, .hips] { XCTAssertEqual(near.sizes[p]!, still.sizes[p]!, accuracy: 1.5, p.rawValue) }
    }

    /// In a small room people come so near that their head leaves the picture, each time they're side-on.
    func testTheHeadOutOfThePicture() throws {
        let n = Self.samples.count
        let cut = Self.samples.enumerated().map { i, s -> BodyTurn.Sample in
            guard abs(sin(2 * Double.pi * Double(i) / Double(n - 1))) > 0.5 else { return s }
            var s = s
            let m = s.frame.mask, off = BodyShape(m)!.top + 25
            s.frame.mask = BodyMask(width: m.width, height: m.height, pixels: Array(m.pixels[(off * m.width)...]) + Array(repeating: false, count: off * m.width))!
            s.frame.joints = s.frame.joints.mapValues { BodyPoint(x: $0.x, y: $0.y - Double(off)) }
            return s
        }
        let whole = try BodyTurn.measure(Self.samples, arms: .behindHead, profile: profile), r = try BodyTurn.measure(cut, arms: .behindHead, profile: profile)
        XCTAssertEqual(r.frames, whole.frames)
        for p in [BodyPart.waist, .highHips, .hips] { XCTAssertEqual(r.sizes[p]!, whole.sizes[p]!, accuracy: 0.5, p.rawValue) }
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

    /// Sideways, the far shoulder is often not found.
    func testAHiddenShoulderIsSideways() throws {
        let hidden = Self.samples.enumerated().map { i, s -> BodyTurn.Sample in
            var s = s
            if let a = BodyTurn.across(s.frame), a < 0.06 { s.frame.joints[i % 2 == 0 ? .leftShoulder : .rightShoulder] = nil }
            return s
        }
        XCTAssertEqual(BodyTurn.quarters(hidden), 4)
        XCTAssertEqual(try BodyTurn.measure(hidden, profile: profile).sizes[.waist]!, try BodyTurn.measure(Self.samples, profile: profile).sizes[.waist]!, accuracy: 1)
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
        for off in [-0.5, 0, 0.5] {
            rounds.append(BodyTurnRound(date: day, arms: .behindHead, profile: p, result: .init(sizes: [.waist: 90 + off], asPhotos: [:], frames: 80)))
        }
        let t = BodyTurnTest(rounds: rounds, checkIns: checkIns, calendar: calendar)
        XCTAssertEqual(t.rows.map(\.part), [.waist])
        XCTAssertEqual(try XCTUnwrap(t.videoScatter), 1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(t.photoScatter), 2, accuracy: 0.001)
        XCTAssertEqual(t.rows[0].video?.count, 6)
        XCTAssertEqual(t.rows[0].handsUp?.mean, 90)
        XCTAssertEqual(try XCTUnwrap(t.handsUpScatter), 0.5, accuracy: 0.001)
    }
}
