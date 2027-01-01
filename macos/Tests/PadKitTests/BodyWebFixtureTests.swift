import Foundation
import XCTest
@testable import PadKit

/// The web page (web/js/body.js) has its own copy of the measuring. Both are checked against the same file, so one
/// can't change without the other: after a change here, run with WRITE_WEB_FIXTURES=1, then `node --test web/test/`.
final class BodyWebFixtureTests: XCTestCase {
    private struct Case: Codable {
        struct Frame: Codable { var view: BodyView, width: Int, height: Int, runs: [Int], joints: [String: [Double]], problem: String? }
        var profile: BodyProfile, frames: [Frame]
        /// Without the joints' levels: the web page's joints come from another model.
        var sizes: [String: Double], bodyFat: Double?, frontPoints: Int?, sidePoints: Int?
    }

    private var file: URL { URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../web/test/fixtures.json").standardized }

    /// How long each stretch of background and person is, in turn.
    private func runs(_ m: BodyMask) -> [Int] {
        var out = [0], on = false
        for p in m.pixels { if p != on { on = p; out.append(0) }; out[out.count - 1] += 1 }
        return out
    }

    private func round(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

    private func cases() -> [Case] {
        let people: [(BodyProfile, [BodyPart: Double], Int)] = [
            (BodyProfile(heightCm: 180, sex: .male, age: 45, weightKg: 82), [:], 1),
            (BodyProfile(heightCm: 165, sex: .female, age: 40), [:], 3),
            (BodyProfile(heightCm: 158, sex: .female, weightKg: 75), [.hips: 112, .thigh: 62], 1),
        ]
        var out: [Case] = people.map { p, sizes, n in
            made(p, (0..<n).flatMap { i in BodyView.allCases.map { BodySimulator.frame(view: $0, profile: p, sizes: sizes, jitter: n == 1 ? 0 : UInt64(5 + i)) } })
        }
        // One of everything that gets refused or measured in part.
        let p = people[0].0, good = BodyView.allCases.map { BodySimulator.frame(view: $0, profile: p) }
        var turned = good[1]; turned.view = .front
        var arms = good[0]
        for y in 200..<360 {
            let row = (0..<480).filter { good[0].mask.pixels[y * 480 + $0] }
            for x in row.first!...row.last! { arms.mask.pixels[y * 480 + x] = true }
        }
        var torn = good[1]
        for y in 200..<240 { for x in 225..<255 { torn.mask.pixels[y * 480 + x] = false } }
        var cut = good[0]
        for i in 0..<(600 * 480) { cut.mask.pixels[i] = good[0].mask.pixels[min(i + 60 * 480, 640 * 480 - 1)] }
        cut.joints = [:]
        out.append(made(p, [arms, good[1]]))
        out.append(made(p, [turned, torn, cut]))
        var handle = good[1]
        for y in 310..<330 { for x in 170..<240 { handle.mask.pixels[y * 480 + x] = true } }
        var arm = good[1]
        arm.joints[.rightElbow]!.x -= 40
        out.append(made(p, [good[0], handle, arm]))
        return out
    }

    private func made(_ p: BodyProfile, _ frames: [BodyFrame]) -> Case {
        let r = BodyMeasurer.measure(frames.map { BodyFrame(view: $0.view, mask: $0.mask) }, profile: p)
        return Case(profile: p, frames: frames.map { f in
            .init(view: f.view, width: f.mask.width, height: f.mask.height, runs: runs(f.mask),
                  joints: Dictionary(uniqueKeysWithValues: f.joints.map { ($0.rawValue, [round($1.x), round($1.y)]) }),
                  problem: BodyShotCheck.problem(in: f).map { "\($0)" })
        }, sizes: Dictionary(uniqueKeysWithValues: (r?.sizes ?? [:]).map { ($0.rawValue, round($1.cm)) }), bodyFat: (r?.bodyFat?.value).map(round),
        frontPoints: r?.front?.rings.reduce(0) { $0 + $1.count }, sidePoints: r?.side?.rings.reduce(0) { $0 + $1.count })
    }

    func testTheWebPageIsCheckedAgainstWhatThisMeasures() throws {
        let now = cases()
        if ProcessInfo.processInfo.environment["WRITE_WEB_FIXTURES"] != nil {
            let e = JSONEncoder()
            e.outputFormatting = .sortedKeys
            try e.encode(now).write(to: file)
        }
        let kept = try JSONDecoder().decode([Case].self, from: Data(contentsOf: file))
        XCTAssertEqual(kept.count, now.count)
        for (a, b) in zip(kept, now) {
            XCTAssertEqual(a.frames.map(\.problem), b.frames.map(\.problem))
            XCTAssertEqual(a.sizes.keys.sorted(), b.sizes.keys.sorted())
            for (k, v) in a.sizes { XCTAssertEqual(try XCTUnwrap(b.sizes[k]), v, accuracy: 0.01, k) }
        }
    }
}
