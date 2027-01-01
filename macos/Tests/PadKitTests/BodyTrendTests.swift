import XCTest
@testable import PadKit

final class BodyTrendTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_766_000_000)

    private func checkIn(_ day: Double, _ sizes: [BodyPart: Double] = [:], fat: Double? = nil, tape: [BodyPart: Double] = [:],
                         kg: Double? = nil, spread: Double? = nil) -> BodyCheckIn {
        let s = sizes.mapValues { BodySize(cm: $0, spread: spread, shots: 3) }
        let r = sizes.isEmpty && fat == nil ? nil : BodyResult(sizes: s, bodyFat: fat.map { BodyRange(value: $0, low: $0 - 4, high: $0 + 4) })
        return BodyCheckIn(date: t0.addingTimeInterval(day * 86400), profile: BodyProfile(heightCm: 180, sex: .male, weightKg: kg), result: r, tape: tape)
    }

    func testNoneAndOne() {
        XCTAssertEqual(BodyTrend([]).summary, "No check-ins yet")
        let one = BodyTrend([checkIn(0, [.waist: 85])])
        XCTAssertNil(one.change(.photo(.waist)))
        XCTAssertNil(one.hint)
        XCTAssertTrue(one.summary.hasPrefix("First check-in done"))
    }

    func testClearOnlyAboveTheScatterAndUnsortedDates() {
        let t = BodyTrend([checkIn(60, [.upperArm: 36, .thigh: 58, .waist: 86]), checkIn(0, [.upperArm: 34, .thigh: 55, .waist: 85]),
                           checkIn(30, [.upperArm: 35, .thigh: 56, .waist: 85])])
        XCTAssertEqual(t.change(.photo(.upperArm))!.delta, 2, accuracy: 1e-9)
        XCTAssertTrue(t.change(.photo(.upperArm))!.isUp)
        XCTAssertFalse(t.change(.photo(.upperArm), since: .previous)!.isClear)
        XCTAssertEqual(t.summary, "Arms and thighs up, waist steady")
        XCTAssertTrue(t.hint!.contains("sign of muscle"))
        XCTAssertTrue(t.hint!.contains("can't say for sure"))
        XCTAssertFalse(t.change(.photo(.upperArm), at: t.checkIns[1].id)!.isClear)
        XCTAssertNil(t.change(.photo(.upperArm), at: t.checkIns[0].id))
    }

    func testTapeSetsTheLevelWithoutBendingTheTrend() throws {
        // The same figures as in web/test/body.test.js.
        let t = BodyTrend([checkIn(0, tape: [.waist: 76]), checkIn(1, [.waist: 80], fat: 20), checkIn(30, [.waist: 74], fat: 18), checkIn(31, tape: [.waist: 73.26])])
        XCTAssertEqual(t.level(.waist), (0.95 + 0.99) / 2, accuracy: 1e-9)
        let r = t.readings(.photo(.waist))
        XCTAssertEqual(r[1].value / r[0].value, 74 / 80, accuracy: 1e-9)
        // Body fat goes by the waist at that level, and by the tape where there are no photos.
        let man = BodyProfile(heightCm: 180, sex: .male)
        XCTAssertEqual(try XCTUnwrap(t.checkIns[1].result?.bodyFat?.value), BodyFat.estimate(waistCm: 80 * 0.97, profile: man)!.value, accuracy: 1e-9)
        XCTAssertEqual(t.readings(.bodyFat).count, 4)
        // Too long ago to compare, or a typing mistake.
        XCTAssertFalse(BodyTrend([checkIn(0, tape: [.waist: 76]), checkIn(9, [.waist: 80])]).isLevelled(.waist))
        XCTAssertFalse(BodyTrend([checkIn(0, tape: [.waist: 7.6]), checkIn(1, [.waist: 80])]).isLevelled(.waist))
    }

    func testOneTapedThighSetsTheLevelOfBoth() {
        // Photos from before the app told left from right.
        let t = BodyTrend([checkIn(0, tape: [.thighLeft: 55]), checkIn(1, [.thigh: 50]), checkIn(40, [.thigh: 50, .thighLeft: 51, .thighRight: 49])])
        for p in [BodyPart.thigh, .thighLeft, .thighRight] { XCTAssertEqual(t.level(p), 1.1, accuracy: 1e-9, p.name) }
        let old = BodyTrend([checkIn(0, [.thigh: 50, .thighLeft: 51, .thighRight: 49], tape: [.thigh: 55])])
        XCTAssertEqual(old.level(.thighRight), 1.1, accuracy: 1e-9)
    }

    func testLeftAndRightAreOneWord() {
        let t = BodyTrend([checkIn(0, [.upperArm: 34, .upperArmRight: 34, .upperArmLeft: 34, .forearmLeft: 27, .highHips: 95]),
                           checkIn(60, [.upperArm: 36, .upperArmRight: 36.5, .upperArmLeft: 35.5, .forearmLeft: 29, .highHips: 92])])
        XCTAssertEqual(t.summary, "Arms and forearms up")
        XCTAssertFalse(t.change(.photo(.upperArmLeft))!.isClear)  // one arm is less certain than both
        XCTAssertEqual(BodyTrend([checkIn(0, tape: [.neck: 38, .thighLeft: 55]), checkIn(60, tape: [.neck: 36, .thighLeft: 57])]).summary, "Thighs up, neck down")
    }

    func testNoClearChange() {
        let t = BodyTrend([checkIn(0, [.upperArm: 34, .waist: 85], fat: 20), checkIn(30, [.upperArm: 35, .waist: 83], fat: 18.5)])
        XCTAssertEqual(t.summary, "No clear change yet")
        XCTAssertNil(t.hint)
        XCTAssertFalse(t.change(.bodyFat)!.isClear)
    }

    func testNoMuscleHintWhenTheWaistGrowsOrIsMissing() {
        XCTAssertNil(BodyTrend([checkIn(0, [.upperArm: 34, .waist: 85]), checkIn(30, [.upperArm: 36, .waist: 90])]).hint)
        XCTAssertNil(BodyTrend([checkIn(0, [.upperArm: 34, .waist: 85]), checkIn(30, [.upperArm: 36])]).hint?.isEmpty ?? nil)
    }

    func testFatLossHintNeedsLowerWeight() {
        let a = [.waist: 92.0] as [BodyPart: Double], b = [.waist: 86.0] as [BodyPart: Double]
        XCTAssertTrue(BodyTrend([checkIn(0, a, kg: 84), checkIn(60, b, kg: 80)]).hint!.contains("fat loss"))
        XCTAssertNil(BodyTrend([checkIn(0, a, kg: 84), checkIn(60, b, kg: 84)]).hint)
        XCTAssertNil(BodyTrend([checkIn(0, a), checkIn(60, b)]).hint)
        XCTAssertEqual(BodyTrend([checkIn(0, a), checkIn(60, b)]).summary, "Waist down")
    }

    func testLearnsScatterFromRepeats() {
        let steady = [34.0, 34.2, 33.9, 34.1, 34.0].enumerated().map { checkIn(Double($0.offset) * 0.5, [.upperArm: $0.element]) }
        let t = BodyTrend(steady + [checkIn(60, [.upperArm: 34.9])])
        XCTAssertTrue(t.isLearned(.photo(.upperArm)))
        XCTAssertEqual(t.repeats, 5)
        XCTAssertLessThan(t.needed(.photo(.upperArm)), 0.6)
        XCTAssertTrue(t.change(.photo(.upperArm))!.isUp)
        // Three repeats, or repeats spread over a month, teach it nothing.
        XCTAssertFalse(BodyTrend(Array(steady.prefix(3))).isLearned(.photo(.upperArm)))
        XCTAssertFalse(BodyTrend((0..<5).map { checkIn(Double($0) * 7, [.upperArm: 34]) }).isLearned(.photo(.upperArm)))
        // Wild repeats raise the bar above the default.
        let wild = [34.0, 36, 33, 35.5].enumerated().map { checkIn(Double($0.offset) * 0.5, [.upperArm: $0.element]) }
        XCTAssertGreaterThan(BodyTrend(wild).needed(.photo(.upperArm)), 1.4)
        // Identical repeats still don't promise more than a few millimetres.
        XCTAssertEqual(BodyTrend((0..<4).map { checkIn(Double($0) * 0.1, [.upperArm: 34]) }).needed(.photo(.upperArm)), 0.3)
    }

    func testShotsThatDisagreeRaiseTheBar() {
        let t = BodyTrend([checkIn(0, [.upperArm: 34], spread: 2), checkIn(30, [.upperArm: 36], spread: 2)])
        XCTAssertEqual(t.change(.photo(.upperArm))!.needed, 1.96 * (8.0 / 3).squareRoot(), accuracy: 1e-9)
        XCTAssertFalse(t.change(.photo(.upperArm))!.isClear)
    }

    func testTapeIsItsOwnSeries() {
        // The tape reads 2 cm less than the photos: not a change.
        let mixed = BodyTrend([checkIn(0, [.upperArm: 36]), checkIn(30, tape: [.upperArm: 34])])
        XCTAssertNil(mixed.change(.photo(.upperArm)))
        XCTAssertNil(mixed.change(.tape(.upperArm)))
        let tape = BodyTrend([checkIn(0, tape: [.upperArm: 34, .waist: 85]), checkIn(30, tape: [.upperArm: 35.2, .waist: 85.4])])
        XCTAssertEqual(tape.summary, "Arms up, waist steady")
        XCTAssertEqual(tape.repeats, 0)
        // Repeats by tape don't lower its 1 cm.
        XCTAssertEqual(BodyTrend((0..<5).map { checkIn(Double($0) * 0.1, tape: [.waist: 85]) }).needed(.tape(.waist)), 1)
    }

    func testBetweenTwoChosenOnes() {
        let a = checkIn(0, [.waist: 90]), b = checkIn(30, [.waist: 84])
        XCTAssertTrue(BodyTrend([b, a]).change(.photo(.waist), from: a.id, to: b.id)!.isDown)
        XCTAssertNil(BodyTrend([a, b]).change(.tape(.waist), from: a.id, to: b.id))
    }

    func testCheckInSurvivesJSON() throws {
        let c = checkIn(0, [.waist: 90], fat: 21, tape: [.thigh: 55], kg: 80)
        let d = try JSONEncoder().encode(c)
        XCTAssertTrue(String(decoding: d, as: UTF8.self).contains("\"waist\""))
        XCTAssertEqual(try JSONDecoder().decode(BodyCheckIn.self, from: d), c)
    }

    /// Sizes from the first version of the measuring are never compared with those from this one.
    func testOlderWaysOfMeasuringAreLeftOut() throws {
        let p = BodyProfile(heightCm: 180, sex: .male, weightKg: 80), json = #"{"sizes":{"waist":{"cm":84,"shots":3}}}"#
        let old = try JSONDecoder().decode(BodyResult.self, from: Data(json.utf8))
        XCTAssertFalse(old.isComparable)
        let new = BodyResult(sizes: [.waist: BodySize(cm: 90)]), start = Date(timeIntervalSince1970: 0)
        let t = BodyTrend([BodyCheckIn(date: start, profile: p, result: old, tape: [.waist: 88]), BodyCheckIn(date: start + 60, profile: p, result: new)])
        XCTAssertEqual(t.readings(.photo(.waist)).map(\.value), [88])  // the new one alone, at the level of the tape
        XCTAssertEqual(t.readings(.tape(.waist)).map(\.value), [88])
        XCTAssertNil(t.change(.photo(.waist)))
        XCTAssertEqual(t.repeats, 1)
    }
}
