import Foundation
import XCTest
@testable import PadKit

final class BodyMeasurerTests: XCTestCase {
    let man = BodyProfile(heightCm: 180, sex: .male, age: 45, weightKg: 82)

    func shots(_ p: BodyProfile, _ sizes: [BodyPart: Double] = [:], _ n: Int = 1, from seed: UInt64 = 0) -> [BodyFrame] {
        (0..<n).flatMap { i in BodyView.allCases.map { BodySimulator.frame(view: $0, profile: p, sizes: sizes, jitter: seed == 0 ? 0 : seed + UInt64(i)) } }
    }

    func testFindsTheSizesOfASimulatedBody() throws {
        for (p, sizes): (BodyProfile, [BodyPart: Double]) in [
            (man, [:]), (man, [.upperArm: 38, .chest: 112, .waist: 84, .hips: 101, .thigh: 60, .calf: 40]),
            (BodyProfile(heightCm: 165, sex: .female), [:]), (BodyProfile(heightCm: 172, sex: .male, weightKg: 105), [:]),
        ] {
            let r = try XCTUnwrap(BodyMeasurer.measure(shots(p, sizes), profile: p))
            for (part, cm) in BodySimulator.usual(p).merging(sizes, uniquingKeysWith: { $1 }) {
                XCTAssertEqual(try XCTUnwrap(r.sizes[part], part.name).cm, cm, accuracy: 0.03 * cm, "\(part.name), \(p)")
            }
        }
    }

    func testAPartThatGrowsMeasuresBiggerAndTheOthersHardlyMove() throws {
        let base = BodySimulator.usual(man)
        for part in BodyPart.original {
            let found = try [0.0, 2, 4, 6].map { more in try XCTUnwrap(BodyMeasurer.measure(shots(man, [part: base[part]! + more]), profile: man)) }
            for (a, b) in zip(found, found.dropFirst()) {
                XCTAssertGreaterThan(b.sizes[part]!.cm, a.sizes[part]!.cm + 0.5, part.name)
            }
            for other in BodyPart.original where other != part {
                XCTAssertEqual(found[3].sizes[other]!.cm, found[0].sizes[other]!.cm, accuracy: 2, "\(other.name) when the \(part.name) grows")
            }
        }
    }

    func testEachLimbOnItsOwn() throws {
        let both = shots(man), r = try XCTUnwrap(BodyMeasurer.measure(both, profile: man)).sizes
        for p in [BodyPart.upperArm, .thigh, .calf] {
            for s in p.sides { XCTAssertEqual(try XCTUnwrap(r[s], s.name).cm, r[p]!.cm, accuracy: 1, s.name) }
        }
        XCTAssertTrue((15...40).contains(try XCTUnwrap(r[.forearmLeft]).cm))
        XCTAssertTrue((60...130).contains(try XCTUnwrap(r[.highHips]).cm))
        // A thicker arm on the left of the photo is the person's right.
        var front = both[0]
        for y in 0..<640 {
            guard let x = (0..<480).first(where: { front.mask.pixels[y * 480 + $0] }), x > 3, x < 165 else { continue }
            for i in 1...3 { front.mask.pixels[y * 480 + x - i] = true }
        }
        let wider = try XCTUnwrap(BodyMeasurer.measure([front, both[1]], profile: man)).sizes
        XCTAssertGreaterThan(wider[.upperArmRight]!.cm, r[.upperArmRight]!.cm + 1)
        XCTAssertEqual(wider[.upperArmLeft]!.cm, r[.upperArmLeft]!.cm, accuracy: 0.3)
    }

    func testAnAverageIsListedOnlyWithoutItsSides() {
        XCTAssertEqual(BodyPart.listed { [.waist, .thigh, .calf, .calfLeft, .calfRight].contains($0) }, [.waist, .thigh, .calfRight, .calfLeft])
    }

    func testShotsAreAveragedAndSingleShotsHaveNoSpread() throws {
        let one = try XCTUnwrap(BodyMeasurer.measure(shots(man), profile: man))
        XCTAssertNil(one.sizes[.waist]?.spread)
        XCTAssertEqual(one.sizes[.waist]?.shots, 1)
        let three = try XCTUnwrap(BodyMeasurer.measure(shots(man, [:], 3, from: 7), profile: man))
        let waist = try XCTUnwrap(three.sizes[.waist])
        XCTAssertEqual(waist.shots, 3)
        XCTAssertGreaterThan(try XCTUnwrap(waist.spread), 0)
        XCTAssertLessThan(try XCTUnwrap(waist.spread), 3)
    }

    func testNeedsBothViewsAndAWholePerson() {
        let both = shots(man)
        XCTAssertNil(BodyMeasurer.measure([], profile: man))
        XCTAssertNil(BodyMeasurer.measure([both[0]], profile: man))
        XCTAssertNil(BodyMeasurer.measure([both[1]], profile: man))
        XCTAssertNil(BodyMeasurer.measure([crop(both[0], bottom: 120), both[1]], profile: man))
        let blank = BodyFrame(view: .side, mask: BodyMask(width: 480, height: 640, pixels: .init(repeating: false, count: 480 * 640))!)
        XCTAssertNil(BodyMeasurer.measure([both[0], blank], profile: man))
    }

    func testSpecksAreIgnored() throws {
        let clean = shots(man)
        var dirty = clean
        for i in dirty.indices { for y in 5..<15 { for x in 5..<15 { dirty[i].mask.pixels[y * 480 + x] = true } } }
        XCTAssertEqual(BodyMeasurer.measure(clean, profile: man), BodyMeasurer.measure(dirty, profile: man))
    }

    func testBodyFat() throws {
        let f = try XCTUnwrap(BodyFat.estimate(waistCm: 90, profile: man))
        XCTAssertEqual(f.value, 24, accuracy: 0.01)  // 64 − 20 × 180 ÷ 90
        XCTAssertGreaterThanOrEqual(f.high - f.low, 6)
        XCTAssertGreaterThan(try XCTUnwrap(BodyFat.estimate(waistCm: 95, profile: man)).value, f.value)
        XCTAssertNil(BodyFat.estimate(waistCm: 40, profile: man))
        XCTAssertNil(BodyFat.estimate(waistCm: 90, profile: BodyProfile(heightCm: 180, sex: .male, age: 15)))
        XCTAssertNotNil(BodyMeasurer.measure(shots(BodyProfile(heightCm: 170, sex: .female)), profile: BodyProfile(heightCm: 170, sex: .female))?.bodyFat)
    }

    func testOutlineIsScaledToTheBody() throws {
        let r = try XCTUnwrap(BodyMeasurer.measure(shots(man), profile: man))
        for o in try [XCTUnwrap(r.front), XCTUnwrap(r.side)] {
            let p = o.rings.flatMap { $0 }
            XCTAssertEqual(o.rings.count, 1)
            XCTAssertEqual(p.map(\.y).min()!, 0, accuracy: 0.004)
            XCTAssertEqual(p.map(\.y).max()!, 1, accuracy: 0.004)
            XCTAssertLessThan(p.map(\.x).min()!, 0)
            XCTAssertGreaterThan(p.map(\.x).max()!, 0)
            XCTAssertLessThan(p.count, 400)
            XCTAssertGreaterThan(p.count, 30)
        }
    }

    func testShotCheck() {
        let front = shots(man)[0], side = shots(man)[1]
        XCTAssertNil(BodyShotCheck.problem(in: front))
        XCTAssertNil(BodyShotCheck.problem(in: side))
        for i in 1...10 { for f in shots(man, [:], 1, from: UInt64(i)) { XCTAssertNil(BodyShotCheck.problem(in: f), "jitter \(i), \(f.view)") } }
        for (f, view, joints, problem): (BodyFrame, BodyView, Bool, BodyShotProblem) in [
            (side, .front, true, .notFacing), (side, .front, false, .notFacing),
            (front, .side, true, .notSideways), (front, .side, false, .notSideways),
        ] {
            XCTAssertEqual(BodyShotCheck.problem(in: BodyFrame(view: view, mask: f.mask, joints: joints ? f.joints : [:])), problem)
        }
        XCTAssertEqual(BodyShotCheck.problem(in: crop(front, bottom: 120)), .cutOff)
        XCTAssertEqual(BodyShotCheck.problem(in: crop(front, top: 80, bottom: 120)), .tooClose)
        XCTAssertEqual(BodyShotCheck.problem(in: small(front)), .tooFar)
        var empty = front
        empty.mask.pixels = .init(repeating: false, count: 480 * 640)
        XCTAssertEqual(BodyShotCheck.problem(in: empty), .nobody)
        var leaning = front
        leaning.joints[.leftShoulder]!.y += 30
        XCTAssertEqual(BodyShotCheck.problem(in: leaning), .tilted)
        // Arms against the body: fill in from arm to arm.
        var arms = front
        for y in 200..<360 {
            let row = (0..<480).filter { front.mask.pixels[y * 480 + $0] }
            for x in row.first!...row.last! { arms.mask.pixels[y * 480 + x] = true }
        }
        XCTAssertEqual(BodyShotCheck.problem(in: arms), .armsIn)
        XCTAssertNil(BodyMeasurer.measure([arms, side], profile: man)?.sizes[.upperArm])
    }

    func testAnOutlineThatLostTheHeadOrHasHolesIsRefused() {
        let both = shots(man)
        // As on a real photo: head and chest gone, legs still there, and big enough to pass for a person.
        var headless = both[1]
        for i in 0..<(230 * 480) { headless.mask.pixels[i] = false }
        XCTAssertEqual(BodyShotCheck.problem(in: headless), .broken)
        var torn = both[1]
        for y in 200..<240 { for x in 225..<255 { torn.mask.pixels[y * 480 + x] = false } }
        XCTAssertEqual(BodyShotCheck.problem(in: torn), .broken)
    }

    func testAHandOrItsShadowAgainstTheThighIsRefused() {
        var hand = shots(man)[0]
        let y0 = 50 + Int(0.50 * 540)
        for y in y0..<(y0 + 25) {
            let edge = (240..<480).first { !hand.mask.pixels[y * 480 + $0] }!
            for x in edge..<(edge + 22) { hand.mask.pixels[y * 480 + x] = true }
        }
        XCTAssertEqual(BodyShotCheck.problem(in: hand), .armsIn)
    }

    /// Adds a block to the back edge of a side photo: in front of the camera these people look to the right.
    private func sticking(out cm: Double, from a: Double, to b: Double, _ f: BodyFrame) -> BodyFrame {
        var out = f
        let more = Int(cm / man.heightCm * 540)
        for y in (50 + Int(a * 540))..<(50 + Int(b * 540)) {
            let edge = (0..<480).first { f.mask.pixels[y * 480 + $0] }!
            for x in (edge - more)..<edge { out.mask.pixels[y * 480 + x] = true }
        }
        return out
    }

    func testAThingBehindYouIsRefusedFromTheSide() throws {
        let side = shots(man)[1]
        XCTAssertTrue(try XCTUnwrap(BodyShape(side.mask)).facesRight)
        // A door handle, and one with its shadow.
        for (a, b) in [(0.44, 0.46), (0.48, 0.52), (0.40, 0.55)] {
            let f = sticking(out: 5, from: a, to: b, side)
            XCTAssertEqual(BodyShotCheck.problem(in: f), .behind, "\(a)")
            // The other way round.
            var turned = f
            for y in 0..<640 { for x in 0..<480 { turned.mask.pixels[y * 480 + x] = f.mask.pixels[y * 480 + 479 - x] } }
            turned.joints = f.joints.mapValues { BodyPoint(x: 479 - $0.x, y: $0.y) }
            XCTAssertEqual(BodyShotCheck.problem(in: turned), .behind, "\(a), turned")
        }
        // Big hips are not a thing behind you.
        XCTAssertNil(BodyShotCheck.problem(in: shots(man, [.hips: 114])[1]))
    }

    func testAnArmHeldOutOfPlaceIsRefusedFromTheSide() {
        for (joint, by) in [(BodyJoint.rightElbow, -40.0), (.rightElbow, 30), (.rightWrist, 60), (.rightWrist, -40)] {
            var f = shots(man)[1]
            f.joints[joint]!.x += by
            XCTAssertEqual(BodyShotCheck.problem(in: f), .armsMoved, "\(joint), \(by)")
            // The far arm is hidden behind the body, so where it seems to be says little.
            f = shots(man)[1]
            f.joints[joint == .rightElbow ? .leftElbow : .leftWrist]!.x += by
            XCTAssertNil(BodyShotCheck.problem(in: f))
        }
    }

    func testHipsAreMeasuredAcrossBothLegsWhereTheyPart() throws {
        let both = shots(man), whole = try XCTUnwrap(BodyMeasurer.measure(both, profile: man))
        // The legs part a little higher, right under the middle of the body, or a few pixels to either side of it.
        for shift in [-6, 0, 6] {
            var parted = both[0]
            for y in (50 + Int(0.51 * 540))..<(50 + Int(0.56 * 540)) { for x in (238 + shift)..<(242 + shift) { parted.mask.pixels[y * 480 + x] = false } }
            let r = try XCTUnwrap(BodyMeasurer.measure([parted, both[1]], profile: man))
            for p in [BodyPart.hips, .thigh] { XCTAssertEqual(try XCTUnwrap(r.sizes[p]).cm, whole.sizes[p]!.cm, accuracy: 0.5, "\(p.name), \(shift)") }
        }
    }

    func testLevelsFollowTheJoints() throws {
        let frame = shots(man)[0]
        var shape = try XCTUnwrap(BodyShape(frame.mask))
        let h = Double(shape.height), before = shape.band(44, 48)
        func at(_ v: Double) -> BodyPoint { BodyPoint(x: 240, y: Double(shape.top) + v * h) }
        var moved = frame
        moved.joints = [.leftShoulder: at(0.200), .rightShoulder: at(0.200), .leftHip: at(0.426), .rightHip: at(0.426)]
        shape.levels = BodyMeasurer.levels([(moved, shape)])
        XCTAssertEqual(Double(shape.band(44, 48).lowerBound), Double(before.lowerBound) - 0.02 * h, accuracy: 0.004 * h)
        // A joint that is nowhere near is left out.
        moved.joints[.leftHip] = at(0.3)
        moved.joints[.rightHip] = at(0.3)
        XCTAssertEqual(BodyMeasurer.levels([(moved, shape)]).count, 1)
    }

    func testAShotThatDisagreesIsDroppedAndTooManySpoilTheSet() throws {
        let five = shots(man, [:], 5, from: 20)
        let clean = try XCTUnwrap(BodyMeasurer.measure(five, profile: man))
        func fat(_ f: BodyFrame) -> BodyFrame { BodySimulator.frame(view: f.view, profile: man, sizes: [.chest: 125, .waist: 118]) }
        var one = five
        one[3] = fat(five[3])
        XCTAssertEqual(try XCTUnwrap(BodyMeasurer.measure(one, profile: man)?.sizes[.waist]).cm, clean.sizes[.waist]!.cm, accuracy: 1)
        var many = five
        for i in [1, 3, 5] { many[i] = five[i]; many[i] = BodySimulator.frame(view: .side, profile: man, sizes: [.chest: [100, 116, 132][i / 2], .waist: [80, 100, 122][i / 2]]) }
        XCTAssertNil(BodyMeasurer.measure(many, profile: man))
    }

    func testSixPhotosTakeWellUnderASecond() {
        let f = shots(man, [:], 3, from: 3), t = Date()
        XCTAssertNotNil(BodyMeasurer.measure(f, profile: man))
        XCTAssertLessThan(Date().timeIntervalSince(t), 1)
    }

    /// Cuts rows off, so the body runs out of the picture.
    private func crop(_ f: BodyFrame, top: Int = 0, bottom: Int = 0) -> BodyFrame {
        let w = f.mask.width, h = f.mask.height - top - bottom
        return BodyFrame(view: f.view, mask: BodyMask(width: w, height: h, pixels: Array(f.mask.pixels[(top * w)..<((top + h) * w)]))!)
    }

    /// Half as big in the same picture.
    private func small(_ f: BodyFrame) -> BodyFrame {
        var out = f
        for y in 0..<640 { for x in 0..<480 { out.mask.pixels[y * 480 + x] = y < 320 && x < 240 && f.mask.pixels[y * 2 * 480 + x * 2] } }
        out.joints = [:]
        return out
    }
}
