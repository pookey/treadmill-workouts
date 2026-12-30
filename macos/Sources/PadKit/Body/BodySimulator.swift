import Foundation

/// A made-up person in front of a made-up camera, for the Simulator, sample data and tests. The body is shaped so
/// that `BodyMeasurer` finds the sizes asked for; `jitter` stands them a little differently, as between real shots.
public enum BodySimulator {
    static let width = 480, height = 640

    /// Widths as a share of height for every 2% from 24% down: the middle of the 1,218 men in BodyM.
    private static let torso = [0.279, 0.289, 0.285, 0.215, 0.181, 0.175, 0.174, 0.176, 0.177, 0.179, 0.185, 0.191, 0.196, 0.200, 0.203, 0.204]
    private static let depth = [0.141, 0.144, 0.143, 0.142, 0.141, 0.139, 0.138, 0.138, 0.137, 0.137, 0.140, 0.144, 0.145, 0.141, 0.134, 0.124, 0.116, 0.109,
                                0.103, 0.097, 0.090, 0.086, 0.083, 0.080, 0.077, 0.075, 0.074, 0.073, 0.070, 0.067, 0.067, 0.077, 0.087]
    private static let legs = [0.205, 0.196, 0.182, 0.167, 0.153, 0.143, 0.134, 0.124, 0.121, 0.123, 0.126, 0.122, 0.111, 0.097, 0.082, 0.070, 0.065]  // both, from 56%
    private static let armpit = 0.31, crotch = 0.56, armSlope = 0.42

    /// How much wider than the average man each part is.
    private struct Build { var scale: [BodyPart: Double] = Dictionary(uniqueKeysWithValues: BodyPart.allCases.map { ($0, 1) }) }

    /// Sizes for someone of this height and weight, where none are given.
    static func usual(_ p: BodyProfile) -> [BodyPart: Double] {
        let men: [BodyPart: Double] = [.upperArm: 31.2, .chest: 103.9, .waist: 91.5, .hips: 102, .thigh: 53.7, .calf: 37.7]
        let women: [BodyPart: Double] = [.upperArm: 27.9, .chest: 94.2, .waist: 82, .hips: 99.2, .thigh: 52.4, .calf: 35.9]
        let (sizes, h, bmi) = p.sex == .male ? (men, 176.0, 25.2) : (women, 163.2, 23.6)
        let m = p.heightCm / 100, own = p.weightKg.map { $0 / (m * m) } ?? bmi
        let k = p.heightCm / h * min(max(own / bmi, 0.6), 1.8).squareRoot()
        return sizes.mapValues { $0 * k }
    }

    public static func frame(view: BodyView, profile: BodyProfile, sizes: [BodyPart: Double] = [:], jitter: UInt64 = 0) -> BodyFrame {
        let want = usual(profile).merging(sizes) { $1 }
        // Shape, measure, adjust. Parts next to each other share a little, so it takes a few rounds.
        var build = Build()
        for _ in 0..<12 {
            let got = BodyMeasurer.sizes(front(build), side(build), profile)
            for part in BodyPart.allCases {
                guard let w = want[part], let g = got[part] else { continue }
                build.scale[part] = min(max(build.scale[part]! * (1 + 1.1 * (w / g - 1)), 0.4), 2.2)
            }
        }
        var rng = Dice(state: jitter)
        func wobble(_ by: Double) -> Double { jitter == 0 ? 0 : (rng.next() * 2 - 1) * by }
        for p in BodyPart.allCases { build.scale[p]! *= 1 + wobble(0.012) }
        return draw(view, build, tall: 540 * (1 + wobble(0.02)), x: Double(width) / 2 + wobble(12), arms: armSlope * (1 + wobble(0.15)))
    }

    // MARK: Shape

    /// Between two of the 2% steps, each standing for the middle of its band.
    private static func at(_ v: Double, _ table: [Double], from: Double) -> Double {
        let i = min(max((v - from - 0.01) / 0.02, 0), Double(table.count - 1)), a = Int(i), b = min(a + 1, table.count - 1)
        return table[a] + (table[b] - table[a]) * (i - Double(a))
    }

    /// How much wider the body is at a height, blending from part to part.
    private static func scale(_ v: Double, _ b: Build) -> Double {
        let stops: [(Double, BodyPart)] = [(0.30, .chest), (0.41, .waist), (0.48, .hips), (0.57, .thigh), (0.68, .thigh), (0.74, .calf)]
        guard let i = stops.firstIndex(where: { v < $0.0 }) else { return b.scale[.calf]! }
        guard i > 0 else { return b.scale[.chest]! }
        let (a, p) = stops[i - 1], (z, q) = stops[i], t = (v - a) / (z - a)
        return b.scale[p]! * (1 - t) + b.scale[q]! * t
    }

    private static func torsoWidth(_ v: Double, _ b: Build) -> Double {
        if v < 0.24 {  // shoulders up to the neck
            let t = min(max((v - 0.165) / 0.075, 0), 1)
            return 0.07 + (0.272 * scale(v, b) - 0.07) * (1 - (1 - t) * (1 - t)).squareRoot()
        }
        return at(v, torso, from: 0.24) * scale(v, b)
    }
    private static func depthAt(_ v: Double, _ b: Build) -> Double {
        if v < 0.24 { return 0.075 + (0.141 * scale(v, b) - 0.075) * min(max((v - 0.15) / 0.09, 0), 1) }
        return at(v, depth, from: 0.24) * scale(v, b)
    }
    private static func legWidth(_ v: Double, _ b: Build) -> Double { at(v, legs, from: 0.56) / 2 * scale(v, b) }

    /// The widths `BodyMeasurer` would read off this body.
    private static func front(_ b: Build) -> BodyMeasurer.Front {
        func mean(_ from: Int, _ f: (Double, Build) -> Double) -> Double { (0..<8).reduce(0) { $0 + f((Double(from) + 0.25 + Double($1) / 2) / 100, b) } / 8 }
        var out = BodyMeasurer.Front()
        for x in [24, 28, 32, 36, 40, 44, 48, 50, 52] { out.torso[x] = mean(x, torsoWidth) }
        out.legs[66] = 2 * mean(66, legWidth)
        for x in [72, 76] { out.calf[x] = mean(x, legWidth) }
        out.arm = 0.052 * b.scale[.upperArm]!
        return out
    }
    private static func side(_ b: Build) -> BodyMeasurer.Side {
        var out = BodyMeasurer.Side()
        for x in [24, 28, 32, 36, 44, 50, 52, 58] { out.depth[x] = (0..<8).reduce(0) { $0 + depthAt((Double(x) + 0.25 + Double($1) / 2) / 100, b) } / 8 }
        return out
    }

    // MARK: Drawing

    private static func draw(_ view: BodyView, _ b: Build, tall h: Double, x mid: Double, arms k: Double) -> BodyFrame {
        var px = [Bool](repeating: false, count: width * height)
        let top = (Double(height) - h) / 2
        func fill(_ y: Int, _ centre: Double, _ w: Double) {
            let a = max(Int((mid + (centre - w / 2) * h).rounded()), 0), z = min(Int((mid + (centre + w / 2) * h).rounded()), width)
            if a < z { for x in (y * width + a)..<(y * width + z) { px[x] = true } }
        }
        let armWide = 0.052 * b.scale[.upperArm]!, slant = (1 + k * k).squareRoot()
        func legX(_ v: Double) -> Double { legWidth(crotch, b) / 2 + 0.004 + (v - crotch) * 0.11 }
        /// The middle of an arm, starting just clear of the body at the armpit.
        let armX0 = torsoWidth(armpit + 0.01, b) / 2 + armWide * slant / 2 + 0.002
        func armX(_ v: Double) -> Double { armX0 + (v - armpit) * k }
        for y in max(Int(top.rounded()), 0)..<min(Int((top + h).rounded()), height) {
            let v = (Double(y) + 0.5 - top) / h
            let head = { (wide: Double) -> Double in v < 0.13 ? wide * max(1 - pow((v - 0.065) / 0.066, 2), 0).squareRoot() : 0 }
            switch view {
            case .front:
                if v < 0.165 { fill(y, 0, max(head(0.088), v > 0.09 ? 0.062 : 0)) }
                else if v < crotch { fill(y, 0, torsoWidth(v, b)) }
                else { for s in [-1.0, 1] { fill(y, s * legX(v), legWidth(v, b) + (v > 0.96 ? 0.012 : 0)) } }
                if v >= armpit, v < 0.52 {
                    let thin = v < 0.40 ? 1 : 1 - (v - 0.40) * 2.6
                    for s in [-1.0, 1] { fill(y, s * armX(v), armWide * thin * slant) }
                }
            case .side:
                if v < 0.15 { fill(y, 0.012, max(head(0.115), v > 0.09 ? 0.07 : 0)) }
                else { fill(y, v > 0.95 ? 0.02 : 0, depthAt(v, b)) }
            }
        }
        func point(_ x: Double, _ v: Double) -> BodyPoint { BodyPoint(x: mid + x * h, y: top + v * h) }
        // Facing the camera, the person's right is on the left of the photo.
        let flat = view == .side ? 0.1 : 1.0
        let (shoulder, hip, knee, ankle) = view == .side ? (0.162, 0.466, 0.676, 0.926) : (0.200, 0.446, 0.669, 0.891)  // as Vision places them
        var j: [BodyJoint: BodyPoint] = [.neck: point(0, 0.17)]
        for (s, left) in [(-1.0, false), (1.0, true)] {
            let f = s * flat
            j[left ? .leftShoulder : .rightShoulder] = point(f * 0.10, shoulder)
            j[left ? .leftElbow : .rightElbow] = point(f * armX(0.39), 0.39)
            j[left ? .leftWrist : .rightWrist] = point(f * armX(0.49), 0.49)
            j[left ? .leftHip : .rightHip] = point(f * 0.05, hip)
            j[left ? .leftKnee : .rightKnee] = point(f * legX(knee), knee)
            j[left ? .leftAnkle : .rightAnkle] = point(f * legX(ankle), ankle)
        }
        return BodyFrame(view: view, mask: BodyMask(width: width, height: height, pixels: px)!, joints: j)
    }

    /// The same numbers every time for the same seed (SplitMix64).
    private struct Dice {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }
}
