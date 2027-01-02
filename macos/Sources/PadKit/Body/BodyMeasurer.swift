import Foundation

/// The person in a mask as runs of pixels, row by row from crown to feet. Specks away from the body are left out.
struct BodyShape {
    struct Run { var from: Int, to: Int; var width: Int { to - from }; var middle: Double { Double(from + to) / 2 } }  // `to` is one past the end
    var rows: [[Run]]
    /// Rows above the crown in the photo.
    private(set) var top: Int
    let maskWidth: Int, maskHeight: Int
    var height: Int { rows.count }
    let pixels: Int
    /// The furthest left and right pixels.
    let left: Int, right: Int

    init?(_ mask: BodyMask) {
        let w = mask.width, h = mask.height
        var all: [(row: Int, run: Run)] = []
        mask.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                var x = y * w
                let start = x, end = x + w
                while x < end {
                    while x < end, !p[x] { x += 1 }
                    guard x < end else { break }
                    let a = x
                    while x < end, p[x] { x += 1 }
                    all.append((y, Run(from: a - start, to: x - start)))
                }
            }
        }
        guard !all.isEmpty else { return nil }
        // Join runs that touch from one row to the next; the biggest piece is the person.
        var parent = Array(all.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        var above = 0
        for i in all.indices {
            while above < i, all[above].row < all[i].row - 1 { above += 1 }
            var j = above
            while j < i, all[j].row == all[i].row - 1 {
                if all[j].run.from < all[i].run.to, all[i].run.from < all[j].run.to { parent[root(j)] = root(i) }
                j += 1
            }
        }
        var size: [Int: Int] = [:]
        for i in all.indices { size[root(i), default: 0] += all[i].run.width }
        guard let best = size.max(by: { $0.value < $1.value }) else { return nil }
        let kept = all.indices.filter { root($0) == best.key }.map { all[$0] }
        // A single row or two of hair or noise isn't the crown: start and end at two pixels or more.
        guard let first = kept.first(where: { $0.run.width > 1 })?.row, let last = kept.last(where: { $0.run.width > 1 })?.row, last > first else { return nil }
        rows = Array(repeating: [], count: last - first + 1)
        for k in kept where k.row >= first && k.row <= last { rows[k.row - first].append(k.run) }
        top = first; maskWidth = w; maskHeight = h; pixels = best.value
        left = kept.map(\.run.from).min()!; right = kept.map(\.run.to).max()!
    }

    /// The same person with crown and feet somewhere else, also outside the photo.
    func reframed(top new: Int, height: Int) -> BodyShape {
        var s = self
        s.rows = (0..<height).map { y in let i = y + new - top; return rows.indices.contains(i) ? rows[i] : [] }
        s.top = new
        return s
    }

    /// Where joints usually are, and where they are here, as shares of the height. A leaning phone, a raised chin or
    /// toes nearer the camera move every level of the body up or down the photo; the joints move with them.
    var levels: [(usual: Double, here: Double)] = []

    /// Rows from `a` to `b` percent of the way from crown to feet.
    func band(_ a: Double, _ b: Double) -> Range<Int> {
        let lo = min(max(Int(level(a / 100) * Double(height)), 0), height)
        return lo..<max(lo, min(Int(level(b / 100) * Double(height)), height))
    }

    private func level(_ v: Double) -> Double {
        guard !levels.isEmpty else { return v }
        let stops = [(usual: 0.0, here: 0.0)] + levels + [(usual: 1.0, here: 1.0)]
        let i = max(1, stops.firstIndex { v <= $0.usual } ?? stops.count - 1), a = stops[i - 1], b = stops[i]
        return a.here + (b.here - a.here) * (v - a.usual) / (b.usual - a.usual)
    }

    /// The body's width just above the hips.
    func waistWidth(centre c: Double) -> Double? {
        let w = band(40, 46).compactMap { y in rows[y].first { Double($0.from) <= c && c < Double($0.to) }?.width }.sorted()
        return w.isEmpty ? nil : Double(w[w.count / 2])
    }

    /// From one side of the hips or thighs to the other in a row, also where the legs have parted. Arms and hands
    /// that stand clear are left out. `usual` is the width just above.
    func acrossHips(_ y: Int, centre c: Double, usual w: Double) -> Double? {
        let mine = rows[y].filter { abs($0.middle - c) < w / 2 }
        guard let a = mine.map(\.from).min(), let b = mine.map(\.to).max() else { return nil }
        return Double(b - a)
    }

    /// Gaps in the outline with body all round them, as a share of the body.
    var holes: Double {
        let w = right - left + 2, h = height + 2  // a clear edge all round, to walk in from
        var done = [Bool](repeating: false, count: w * h)
        for (y, runs) in rows.enumerated() { for r in runs { for x in r.from..<r.to { done[(y + 1) * w + x - left + 1] = true } } }
        let body = done.reduce(0) { $0 + ($1 ? 1 : 0) }
        var next = [0], outside = 1
        done[0] = true
        while let i = next.popLast() {
            let x = i % w
            for (j, ok) in [(i - 1, x > 0), (i + 1, x < w - 1), (i - w, i >= w), (i + w, i < w * (h - 1))] where ok && !done[j] {
                done[j] = true
                outside += 1
                next.append(j)
            }
        }
        return Double(w * h - outside - body) / Double(max(body, 1))
    }

    /// Which way someone standing sideways looks in the photo, by their feet: toes reach further from the shin than heels.
    var facesRight: Bool {
        let h = Double(height), shins = rows[Int(0.78 * h)..<Int(0.86 * h)].compactMap { r in r.first.map { Double($0.from + r.last!.to) / 2 } }.sorted()
        let feet = rows[Int(0.86 * h)...].flatMap { $0 }
        guard !shins.isEmpty, let a = feet.map(\.from).min(), let b = feet.map(\.to).max() else { return true }
        return Double(a + b) / 2 >= shins[shins.count / 2]
    }

    /// Something sticking out behind someone standing sideways, between the shoulder blades and the thighs: a door
    /// handle, furniture or a hand. A back and a bottom curve gently; this is short, or starts suddenly. About
    /// 80 of 2,604 side outlines in BodyM have one: hands behind the body and torn outlines, not anyone's own shape.
    var bumpBehind: Bool {
        let h = Double(height), right = facesRight
        // How far back the body reaches in each row.
        let back = rows.map { r in r.isEmpty ? -Double(maskWidth) : right ? -Double(r[0].from) : Double(r.last!.to) }
        let half = Int(0.03 * h), step = max(1, Int(0.012 * h)), part = Int(0.26 * h)..<Int(0.64 * h)
        if part.contains(where: { abs(back[$0 + step] - back[$0]) > 0.025 * h }) { return true }
        func around(_ y: Int, _ v: [Double], _ pick: (Double, Double) -> Double) -> Double {
            let near = v[max(y - half, 0)...min(y + half, v.count - 1)]
            return near.dropFirst().reduce(near.first!, pick)
        }
        // Without anything shorter than 6% of the height.
        let least = back.indices.map { around($0, back, min) }
        return part.contains { back[$0] - around($0, least, max) > 0.016 * h }
    }

    /// The middle of the body, left to right: the middle of the widest run between the ribs and the hips.
    var centre: Double {
        let m = band(34, 46).compactMap { rows[$0].max { $0.width < $1.width }?.middle }.sorted()
        return m.isEmpty ? Double(left + right) / 2 : m[m.count / 2]
    }

    /// One arm in the front view, from the armpit down: the first row it shows apart from the body, and its run in each row.
    struct Arm { var from: Int; var runs: [(row: Int, run: Run)] }

    func arms(centre c: Double) -> [Arm] {
        let speck = 0.012 * Double(height), limit = Int(0.02 * Double(height))
        return [false, true].compactMap { onRight in
            var found: [(row: Int, run: Run)] = []
            for y in band(22, 55) {
                guard let torso = rows[y].first(where: { Double($0.from) <= c && c < Double($0.to) }) else { continue }
                let out = rows[y].filter { Double($0.width) >= speck && (onRight ? $0.from >= torso.to : $0.to <= torso.from) }
                if let r = out.min(by: { abs($0.middle - c) < abs($1.middle - c) }) { found.append((y, r)) }
                else if found.count < limit { found = [] }  // a fold in the clothes, not the armpit
            }
            guard let first = found.first, found.count > height / 10 else { return nil }
            return Arm(from: first.row, runs: found)
        }
    }
}

/// Sizes around the body from a front and a side outline.
///
/// Each size is worked out from widths near that part only, so growth shows where it happens: a body-wide model
/// is a little steadier, but lets a bigger waist move the arm figure. Every width counts upwards, never down.
/// The factors were fitted on one photo each of 2,018 people in Amazon's BodyM set (CC BY-NC 4.0, silhouettes with
/// 3D-scan sizes), and checked on 87 other people photographed about 18 times each.
public enum BodyMeasurer {
    /// Widths as a share of the person's height in the photo, by band: percent of the way from crown to feet.
    struct Front {
        /// Across the body itself.
        var torso: [Int: Double] = [:]
        /// Both legs together.
        var legs: [Int: Double] = [:]
        /// One lower leg. Missing when they touch.
        var calf: [Int: Double] = [:]
        /// One upper arm, square to its own line. Missing when the arms touch the body.
        var arm: Double?
        /// The body at the top of the hips.
        var high: Double?
        /// Each limb on its own, as in the photo: left first. Facing the camera, that's the person's right.
        var sides = [Limbs(), Limbs()]
    }
    struct Limbs {
        var leg: Double?, calf: [Int: Double] = [:], arm: Double?, forearm: Double?
    }
    struct Side { var depth: [Int: Double] = [:] }

    static func front(_ s: BodyShape) -> Front {
        let h = Double(s.height), speck = 0.012 * h, c = s.centre
        var out = Front()
        let above = s.waistWidth(centre: c)
        for b in [24, 28, 32, 36, 40, 44, 48, 50, 52] {
            let w = s.band(Double(b), Double(b + 4)).compactMap { y -> Double? in
                // The legs part near the lowest of these: always both of them, never one.
                if b >= 48, let above { return s.acrossHips(y, centre: c, usual: above) }
                return s.rows[y].first { Double($0.from) <= c && c < Double($0.to) && Double($0.width) >= speck }.map { Double($0.width) }
            }
            if let m = mean(w) { out.torso[b] = m / h }
        }
        out.legs[66] = mean(s.band(66, 70).map { y in
            s.rows[y].filter { abs($0.middle - c) < 0.2 * h }.reduce(0) { $0 + Double($1.width) }
        }).map { $0 / h }
        // Each leg on its own, only where they stand apart.
        let pairs = s.band(66, 70).map { y in s.rows[y].filter { abs($0.middle - c) < 0.2 * h && Double($0.width) >= speck } }.filter { $0.count == 2 }
        if Double(pairs.count) > 0.02 * h { for i in 0...1 { out.sides[i].leg = mean(pairs.map { Double($0[i].width) }).map { $0 / h } } }
        for b in [72, 76] {
            let both = [-1.0, 1.0].map { side in
                mean(s.band(Double(b), Double(b + 4)).compactMap { y in
                    s.rows[y].filter { ($0.middle - c) * side > 0.01 * h && !(Double($0.from) <= c && c < Double($0.to)) && Double($0.width) >= speck }
                        .min { abs($0.middle - c) < abs($1.middle - c) }.map { Double($0.width) }
                })
            }
            for i in 0...1 { if let v = both[i] { out.sides[i].calf[b] = v / h } }
            if let m = mean(both.compactMap { $0 }) { out.calf[b] = m / h }
        }
        // The first 6% of the height below the armpit, corrected for the arm's slant.
        func across(_ part: [(row: Int, run: BodyShape.Run)]) -> Double? {
            let k = slope(part.map { (Double($0.row), $0.run.middle) })
            return mean(part.map { Double($0.run.width) }).map { $0 / (1 + k * k).squareRoot() }
        }
        out.arm = mean(s.arms(centre: c).compactMap { arm in
            let i = arm.runs[0].run.middle > c ? 1 : 0, n = arm.runs.count
            // The forearm's widest stretch: 20 to 40% of the way from the armpit to the fingertips.
            if n > 40 {
                let four = (4...7).compactMap { across(Array(arm.runs[($0 * n / 20)..<(($0 + 1) * n / 20)])) }.sorted()
                out.sides[i].forearm = mean(Array(four[1...2])).map { $0 / h }
            }
            let part = arm.runs.filter { Double($0.row - arm.from) < 0.06 * h }
            guard part.count > 8, let v = across(part) else { return nil }
            out.sides[i].arm = v / h
            return v
        }).map { $0 / h }
        out.high = mean(s.band(42, 46).compactMap { y in s.rows[y].first { Double($0.from) <= c && c < Double($0.to) }.map { Double($0.width) } }).map { $0 / h }
        return out
    }

    static func side(_ s: BodyShape) -> Side {
        var out = Side()
        for b in [24, 28, 32, 36, 42, 44, 50, 52, 58] {
            out.depth[b] = mean(s.band(Double(b), Double(b + 4)).compactMap { y in s.rows[y].map(\.width).max().map(Double.init) }).map { $0 / Double(s.height) }
        }
        return out
    }

    /// cm = Σ factor × width in cm + height × `perCm` + `base` (+ `male` for men).
    private struct Fit {
        var torso: [Int: Double] = [:], legs: [Int: Double] = [:], calf: [Int: Double] = [:], arm = 0.0, depth: [Int: Double] = [:]
        var perCm: Double, male: Double, base: Double
        /// Anything outside this isn't a person's: something went wrong.
        var possible: ClosedRange<Double>
    }
    private static let fits: [BodyPart: Fit] = [
        .upperArm: Fit(arm: 2.928, perCm: 0.0166, male: 0.94, base: 0.35, possible: 15...65),
        .chest: Fit(torso: [24: 0.451, 28: 0.048, 32: 0.062, 36: 0.568], depth: [24: 1.415, 32: 0.064, 36: 0.328], perCm: -0.0057, male: 0.93, base: 14.61, possible: 60...180),
        .waist: Fit(torso: [36: 0.423, 40: 1.470, 44: 0.432], depth: [36: 0.618, 44: 0.327], perCm: -0.0768, male: 4.80, base: 3.96, possible: 45...200),
        .hips: Fit(torso: [44: 0.781, 48: 0.669, 52: 0.452], depth: [44: 0.524, 52: 0.378], perCm: -0.0036, male: 1.54, base: 14.33, possible: 60...200),
        .thigh: Fit(torso: [50: 0.801], legs: [66: 0.741], depth: [50: 0.161, 58: 0.063], perCm: 0.0353, male: 0.49, base: -4.75, possible: 30...110),
        .calf: Fit(calf: [72: 0.718, 76: 1.776], perCm: 0.0328, male: -0.05, base: 4.84, possible: 20...75),
    ]
    private static let forearm = Fit(arm: 1.846, perCm: 0.031, male: 1.01, base: 3.29, possible: 13...50)

    static func sizes(_ f: Front, _ s: Side, _ p: BodyProfile) -> [BodyPart: Double] {
        var out: [BodyPart: Double] = [:]
        for (part, fit) in fits { out[part] = fitted(fit, f, s, p) }
        // The same sums with one limb's widths.
        for (i, limb) in f.sides.enumerated() {
            var one = f
            one.legs = limb.leg.map { [66: 2 * $0] } ?? [:]
            one.calf = limb.calf
            one.arm = limb.arm
            for part in [BodyPart.upperArm, .thigh, .calf] { out[part.sides[i]] = fitted(fits[part]!, one, s, p) }
            one.arm = limb.forearm
            out[i == 0 ? .forearmRight : .forearmLeft] = fitted(forearm, one, s, p)
        }
        // No fit for the top of the hips (the set has no such size): round an oval as wide and as deep as the body there.
        if let high = f.high, let deep = s.depth[42] {
            let a = high * p.heightCm / 2, b = deep * p.heightCm / 2, k = 3 * ((a - b) / (a + b)) * ((a - b) / (a + b))
            out[.highHips] = Double.pi * (a + b) * (1 + k / (10 + (4 - k).squareRoot()))
        }
        return out
    }

    private static func fitted(_ fit: Fit, _ f: Front, _ s: Side, _ p: BodyProfile) -> Double? {
        var cm = fit.base + fit.perCm * p.heightCm + (p.sex == .male ? fit.male : 0)
        var whole = true
        func add(_ factors: [Int: Double], _ widths: [Int: Double]) {
            for (band, k) in factors { if let w = widths[band] { cm += k * w * p.heightCm } else { whole = false } }
        }
        add(fit.torso, f.torso); add(fit.legs, f.legs); add(fit.calf, f.calf); add(fit.depth, s.depth)
        if fit.arm > 0 { if let a = f.arm { cm += fit.arm * a * p.heightCm } else { whole = false } }
        return whole && fit.possible.contains(cm) ? cm : nil
    }

    /// Where Vision puts the joints in someone standing in front of a level phone. Knees and ankles are left out: the
    /// widest part of a calf doesn't move with them.
    private static let usualLevels: [BodyView: [(joints: [BodyJoint], at: Double)]] = [
        .front: [([.leftShoulder, .rightShoulder], 0.200), ([.leftHip, .rightHip], 0.446)],
        .side: [([.leftShoulder, .rightShoulder], 0.162), ([.leftHip, .rightHip], 0.466)],
    ]

    /// The joints' levels, the middle one of the shots: a single photo's joints can be a little off.
    static func levels(_ shots: [(frame: BodyFrame, shape: BodyShape)]) -> [(usual: Double, here: Double)] {
        guard let view = shots.first?.frame.view else { return [] }
        return (usualLevels[view] ?? []).compactMap { usual in
            let found = shots.compactMap { shot in
                mean(usual.joints.compactMap { shot.frame.joints[$0] }.map { ($0.y - Double(shot.shape.top)) / Double(shot.shape.height) })
            }
            // Further off than any phone or posture explains is a joint in the wrong place.
            guard let here = median(found), abs(here - usual.at) < 0.05 else { return nil }
            return (usual.at, here)
        }
    }

    /// Shots of one view whose widths agree. Empty when most of them don't.
    static func agreeing(_ shots: [[Int: Double]]) -> [Int] {
        guard shots.count > 2 else { return Array(shots.indices) }
        let middle = Set(shots.flatMap(\.keys)).reduce(into: [Int: Double]()) { out, b in out[b] = median(shots.compactMap { $0[b] }) }
        let kept = shots.indices.filter { i in middle.allSatisfy { b, m in shots[i][b].map { abs($0 / m - 1) < 0.08 } ?? false } }
        return kept.count * 2 > shots.count ? kept : []
    }

    /// The shots that agree, averaged. Nil unless at least one front and one side photo show a whole person.
    /// A part that can't be seen (arms against the body, say) is left out.
    public static func measure(_ frames: [BodyFrame], profile: BodyProfile) -> BodyResult? {
        guard (100...230).contains(profile.heightCm) else { return nil }
        func shapes(_ v: BodyView) -> [BodyShape] {
            let shots = frames.filter { $0.view == v }.compactMap { f in BodyShape(f.mask).map { (frame: f, shape: $0) } }.filter(\.shape.isWhole)
            let levels = levels(shots)
            return shots.map { var s = $0.shape; s.levels = levels; return s }
        }
        var fronts = shapes(.front), sides = shapes(.side)
        var f = fronts.map(front), s = sides.map(side)
        let goodFronts = agreeing(f.map(\.torso)), goodSides = agreeing(s.map { $0.depth.filter { $0.key != 42 } })  // the top of the hips has no say in which shots count
        (fronts, f) = (goodFronts.map { fronts[$0] }, goodFronts.map { f[$0] })
        (sides, s) = (goodSides.map { sides[$0] }, goodSides.map { s[$0] })
        guard !fronts.isEmpty, !sides.isEmpty else { return nil }
        let shots: [[BodyPart: Double]] = (0..<max(f.count, s.count)).map { i in sizes(f[i % f.count], s[i % s.count], profile) }
        var found: [BodyPart: BodySize] = [:]
        for part in BodyPart.allCases {
            let v: [Double] = shots.compactMap { $0[part] }
            guard let m = mean(v) else { continue }
            let squares = v.reduce(0.0) { (t: Double, x: Double) in t + (x - m) * (x - m) }
            found[part] = BodySize(cm: m, spread: v.count > 1 ? (squares / Double(v.count - 1)).squareRoot() : nil, shots: v.count)
        }
        guard !found.isEmpty else { return nil }
        return BodyResult(sizes: found, bodyFat: found[.waist].flatMap { BodyFat.estimate(waistCm: $0.cm, profile: profile) },
                          front: BodyOutline(tracing: fronts[0]), side: BodyOutline(tracing: sides[0]))
    }

    private static func median(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.sorted()[v.count / 2] }

    private static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

    /// How far x moves for each row down, by least squares.
    private static func slope(_ p: [(Double, Double)]) -> Double {
        let my = p.map(\.0).reduce(0, +) / Double(p.count), mx = p.map(\.1).reduce(0, +) / Double(p.count)
        var over = 0.0, d = 0.0
        for (y, x) in p { over += (y - my) * (x - mx); d += (y - my) * (y - my) }
        return d > 0 ? over / d : 0
    }
}

extension BodyShape {
    /// Head and feet are in the photo, and big enough to measure.
    var isWhole: Bool { height >= 150 && top > 0 && top + height < maskHeight }
}
