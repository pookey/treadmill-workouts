import Foundation

/// Sizes from someone turning once on the spot in front of the camera. Being tried out beside the photos
/// (see BodyTurnTest): nothing else in the app uses it yet.
///
/// A tape round a body follows its convex outline, and the length of that is pi times the body's width averaged over
/// every direction it's seen from. So the waist and hips come straight from the turn, with no factors fitted on other
/// people. So does the chest, but only with the hands behind the head: with the arms at the sides, they join its
/// outline for most of the turn. Arms and legs hide each other too: they get the photos' sums, over many more frames.
public enum BodyTurn {
    /// Goes up when a turn measures differently: turns are only compared once all are measured the same way.
    public static let method = 2

    /// One moment of the turn. The frame's `view` doesn't matter.
    public struct Sample: Sendable {
        public var time: Double
        public var frame: BodyFrame
        public init(time: Double, frame: BodyFrame) { self.time = time; self.frame = frame }
    }

    public enum Arms: String, Codable, CaseIterable, Sendable {
        /// Away from the sides, as in the photos.
        case out
        case behindHead
    }

    public enum Problem: Error, Equatable, Sendable {
        /// Not once round, as far as the shoulders show.
        case notRound
        /// Too few moments with the whole person in view.
        case tooFew
    }

    public struct Result: Codable, Equatable, Sendable {
        public var sizes: [BodyPart: Double]
        /// The body by the photos' sums over the turn's frames, to tell what the angles add from what more frames add.
        public var asPhotos: [BodyPart: Double]
        public var frames: Int
        public init(sizes: [BodyPart: Double], asPhotos: [BodyPart: Double], frames: Int) {
            self.sizes = sizes; self.asPhotos = asPhotos; self.frames = frames
        }
    }

    // MARK: How far round

    /// How far apart the shoulders look, as a share of the height. Left and right don't matter: seen from behind,
    /// they're easily mixed up. Sideways, one hides the other and often isn't found at all: that counts as none.
    static func across(_ f: BodyFrame) -> Double? {
        guard f.joints.count >= 5 else { return nil }
        guard let l = f.joints[.leftShoulder], let r = f.joints[.rightShoulder] else { return 0 }
        let ys = f.joints.values.map(\.y)
        guard let top = ys.min(), let bottom = ys.max(), bottom > top else { return nil }
        return abs(l.x - r.x) / (bottom - top)
    }

    /// Facing, sideways, back, sideways, facing: the indices of each in turn, as far as the turn has got.
    private static func phases(_ u: [Double]) -> [Range<Int>] {
        var out: [Range<Int>] = [], start = 0, last = 0
        for (i, v) in u.enumerated() {
            let wide = out.count % 2 == 0
            if wide ? v > 0.8 : v < 0.5 { if start < 0 { start = i }; last = i }
            else if start >= 0, last >= start, wide ? v < 0.5 : v > 0.8 {
                out.append(start..<(last + 1))
                start = i; last = i
            }
        }
        if start >= 0, last >= start, let v = u.last, out.count % 2 == 0 ? u[start] > 0.8 : v < 0.8 { out.append(start..<(last + 1)) }
        return out
    }

    /// The shoulders' width as a share of their widest, without jumps shorter than half a second or so.
    private static func widths(_ a: [Double], _ t: [Double]) -> [Double] {
        let smooth = a.indices.map { i in
            var from = i, to = i
            while from > 0, t[i] - t[from - 1] < 0.65 { from -= 1 }
            while to < a.count - 1, t[to + 1] - t[i] < 0.65 { to += 1 }
            let w = a[from...to].sorted()
            return w[w.count / 2]
        }
        let widest = smooth.sorted()[min(smooth.count - 1, Int(Double(smooth.count) * 0.9))]
        return widest > 0 ? smooth.map { min($0 / widest, 1) } : smooth
    }

    /// Quarters of the turn done so far, 0 to 4. Starts from facing the camera.
    public static func quarters(_ samples: [Sample]) -> Int {
        let seen = samples.compactMap { s in across(s.frame).map { (t: s.time, a: $0) } }
        return seen.count < 5 ? 0 : min(max(phases(widths(seen.map(\.a), seen.map(\.t))).count - 1, 0), 4)
    }

    /// Each sample's direction in radians: 0 facing, pi with the back to the camera, 2 pi facing again.
    static func angles(_ samples: [Sample]) -> [Double]? {
        let seen = samples.indices.compactMap { i in across(samples[i].frame).map { (i: i, a: $0) } }
        guard seen.count >= 12 else { return nil }
        let t = seen.map { samples[$0.i].time }, u = widths(seen.map(\.a), t), p = phases(u)
        guard p.count >= 5 else { return nil }
        // The middle of each phase is known; between them, the shoulders' width says how far.
        func middle(_ r: Range<Int>) -> Double { (t[r.lowerBound] + t[r.upperBound - 1]) / 2 }
        var known: [(time: Double, angle: Double)] = [(t[0], 0)]
        for quarter in 1...3 { known.append((middle(p[quarter]), Double(quarter) * Double.pi / 2)) }
        known.append((t[t.count - 1], 2 * Double.pi))
        let mids = known.map(\.time)
        for k in t.indices where u[k] > 0.35 && u[k] < 0.9 {
            let off = acos(u[k])
            switch mids.lastIndex(where: { $0 <= t[k] }) ?? 0 {
            case 0: known.append((t[k], off))
            case 1: known.append((t[k], .pi - off))
            case 2: known.append((t[k], .pi + off))
            default: known.append((t[k], 2 * .pi - off))
            }
        }
        known.sort { ($0.time, $0.angle) < ($1.time, $1.angle) }
        let angle = rising(known.map(\.angle))
        return samples.map { s in
            guard let j = known.firstIndex(where: { $0.time >= s.time }) else { return angle[angle.count - 1] }
            guard j > 0 else { return angle[0] }
            let a = known[j - 1].time, b = known[j].time
            return b > a ? angle[j - 1] + (angle[j] - angle[j - 1]) * (s.time - a) / (b - a) : angle[j]
        }
    }

    /// The nearest run of numbers that never falls: nobody turns back.
    private static func rising(_ v: [Double]) -> [Double] {
        var blocks: [(sum: Double, n: Int)] = []
        for x in v {
            blocks.append((x, 1))
            while blocks.count > 1, blocks[blocks.count - 2].sum / Double(blocks[blocks.count - 2].n) > blocks[blocks.count - 1].sum / Double(blocks[blocks.count - 1].n) {
                let b = blocks.removeLast()
                blocks[blocks.count - 1].sum += b.sum; blocks[blocks.count - 1].n += b.n
            }
        }
        return blocks.flatMap { b in Array(repeating: b.sum / Double(b.n), count: b.n) }
    }

    // MARK: Sizes

    /// Percent of the way from crown to feet.
    private static let bands: [BodyPart: (Double, Double)] = [.chest: (25, 28), .waist: (37, 41), .highHips: (42, 46), .hips: (48, 52)]

    public static func measure(_ samples: [Sample], arms: Arms = .out, profile: BodyProfile) throws -> Result {
        // Which way round comes from every moment, also those with the head out of the picture.
        let all = angles(samples)
        let framed = framed(samples)
        guard framed.count >= 24 else { throw Problem.tooFew }
        guard let all else { throw Problem.notRound }
        let angle = framed.map { all[$0.index] }
        var seen = try placed(framed.map { (sample: samples[$0.index], shape: $0.shape, neck: $0.neck, span: $0.span) }, angle)

        // One set of levels for the whole turn, from the moments facing the camera.
        let facing = seen.indices.filter { abs(cos(angle[$0])) > 0.9 }
        let levels = BodyMeasurer.levels(facing.map { i in var f = seen[i].sample.frame; f.view = .front; return (f, seen[i].shape) })
        for i in seen.indices { seen[i].shape.levels = levels }

        // The photos' sums: everything within about 25 degrees of facing, turned away or sideways.
        var fronts: [BodyMeasurer.Front] = [], sides: [BodyMeasurer.Side] = []
        for i in seen.indices {
            if abs(cos(angle[i])) > 0.9 {
                var f = BodyMeasurer.front(seen[i].shape)
                if cos(angle[i]) < 0 { f.sides.swapAt(0, 1) }  // from behind, the person's right is on the right
                fronts.append(f)
            } else if abs(sin(angle[i])) > 0.9 { sides.append(BodyMeasurer.side(seen[i].shape)) }
        }
        guard !fronts.isEmpty, !sides.isEmpty else { throw Problem.notRound }
        let depth = BodyMeasurer.Side(depth: middles(sides.map(\.depth)))
        let each = fronts.map { BodyMeasurer.sizes($0, depth, profile) }
        var out = Result(sizes: [:], asPhotos: middles(each), frames: seen.count)
        out.sizes = out.asPhotos

        if arms == .behindHead { for p in [BodyPart.chest, .upperArm, .forearmRight, .forearmLeft] + BodyPart.upperArm.sides { out.sizes[p] = nil } }

        for (part, band) in bands where part != .chest || arms == .behindHead {
            let w = seen.indices.compactMap { i -> (angle: Double, width: Double)? in
                let s = seen[i].shape, c = s.centre, above = part == .hips ? s.waistWidth(centre: c) : nil
                let h = Double(s.height), from = Int(band.0 / 100 * h), to = Int(band.1 / 100 * h)
                let rows = (from..<max(from, to)).compactMap { y -> Double? in
                    if let above { return s.acrossHips(y, centre: c, usual: above) }
                    return s.rows[y].first { Double($0.from) <= c && c < Double($0.to) }.map { Double($0.width) }
                }
                return rows.isEmpty ? nil : (angle[i], rows.reduce(0, +) / Double(rows.count) / h)
            }
            out.sizes[part] = meanWidth(w).map { .pi * $0 * profile.heightCm }
        }
        return out
    }

    /// The moments that can be measured: where the neck is, and how far the ankles are below it. Side-on, often only
    /// the near shoulder is found, which looks higher than the far one; so the neck comes from the moments just before
    /// and after that show both, and the ankles too. Feet out of the picture don't do, and neither does a stoop.
    private static func framed(_ samples: [Sample]) -> [(index: Int, shape: BodyShape, neck: Double, span: Double)] {
        func middle(_ a: BodyJoint, _ b: BodyJoint) -> [(time: Double, y: Double)] {
            samples.compactMap { s in
                guard let a = s.frame.joints[a], let b = s.frame.joints[b] else { return nil }
                return (s.time, (a.y + b.y) / 2)
            }
        }
        let necks = middle(.leftShoulder, .rightShoulder), ankles = middle(.leftAnkle, .rightAnkle)
        guard necks.count >= 12, ankles.count >= 12 else { return [] }
        let neck = steady(necks), ankle = steady(ankles)
        return samples.indices.compactMap { i in
            guard let s = BodyShape(samples[i].frame.mask), s.height >= 150, s.top + s.height < s.maskHeight else { return nil }
            let t = samples[i].time, n = at(t, neck), span = at(t, ankle) - n
            guard span > 0.5 * Double(s.height), span < Double(s.height) else { return nil }
            if let here = necks.first(where: { $0.time == t }), abs(here.y - n) > 0.06 * span { return nil }
            return (i, s, n, span)
        }
    }

    /// Without what lasts shorter than half a second or so.
    private static func steady(_ v: [(time: Double, y: Double)]) -> [(time: Double, y: Double)] {
        v.map { p in
            let near = v.filter { abs($0.time - p.time) < 0.65 }.map(\.y).sorted()
            return (p.time, (near[(near.count - 1) / 2] + near[near.count / 2]) / 2)
        }
    }

    private static func at(_ t: Double, _ v: [(time: Double, y: Double)]) -> Double {
        guard let j = v.firstIndex(where: { $0.time >= t }) else { return v[v.count - 1].y }
        guard j > 0, v[j].time > v[j - 1].time else { return v[j].y }
        return v[j - 1].y + (v[j].y - v[j - 1].y) * (t - v[j - 1].time) / (v[j].time - v[j - 1].time)
    }

    /// Crown and feet by the joints. People come nearer as they turn, until their head leaves the picture; an elbow
    /// can be higher than the crown; and toes pointing at the camera look lower than they are. So how far the crown is
    /// above the neck, and the soles below the ankles, comes from the moments facing the camera that show all of it.
    private static func placed(_ f: [(sample: Sample, shape: BodyShape, neck: Double, span: Double)], _ angle: [Double]) throws -> [(sample: Sample, shape: BodyShape)] {
        let whole = f.indices.filter { cos(angle[$0]) > 0.9 && f[$0].shape.isWhole }.map { f[$0] }
        guard whole.count >= 3 else { throw Problem.tooFew }
        func usual(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        let above = usual(whole.map { ($0.neck - Double($0.shape.top)) / $0.span })
        let below = usual(whole.map { (Double($0.shape.top + $0.shape.height) - $0.neck) / $0.span })
        return f.map { (sample: $0.sample, shape: $0.shape.reframed(top: Int(($0.neck - above * $0.span).rounded()), height: Int(((above + below) * $0.span).rounded()))) }
    }

    /// The middle value for each key that's there in most of them.
    private static func middles<K: Hashable>(_ all: [[K: Double]]) -> [K: Double] {
        var out: [K: Double] = [:]
        for k in Set(all.flatMap(\.keys)) {
            let v = all.compactMap { $0[k] }.sorted()
            if v.count * 2 > all.count { out[k] = v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2 }
        }
        return out
    }

    /// The width averaged over every direction. A body's width changes smoothly as it turns, and is the same from
    /// opposite sides, so a few waves describe it. An arm in front of or behind the body can only add to the width:
    /// what sticks out above the curve counts half, and what sticks out far not at all.
    static func meanWidth(_ w: [(angle: Double, width: Double)]) -> Double? {
        guard w.count >= 24 else { return nil }
        let rows = w.map { [1, cos(2 * $0.angle), sin(2 * $0.angle), cos(4 * $0.angle)] }
        // Someone who pauses shouldn't count for more in that direction.
        let share = w.indices.map { i in min(max((w[min(i + 1, w.count - 1)].angle - w[max(i - 1, 0)].angle) / 2, 0.01), 0.3) }
        var say = [Double](repeating: 1, count: w.count), mean = 0.0
        for _ in 0..<30 {
            guard let fit = solved(rows, w.map(\.width), zip(say, share).map(*)) else { return nil }
            mean = fit[0]
            let off = w.indices.map { i in w[i].width - zip(fit, rows[i]).reduce(0) { $0 + $1.0 * $1.1 } }
            // How much the widths scatter without the arms: from what's below the curve.
            let below = off.filter { $0 < 0 }.map { -$0 }.sorted()
            guard !below.isEmpty else { break }
            let far = max(6 * below[below.count / 2], 0.02 * mean)
            say = off.map { o in let v = o / far; return abs(v) < 1 ? (1 - v * v) * (1 - v * v) * (o > 0 ? 0.5 : 1) : o > 0 ? 0 : 0.05 }
        }
        return mean
    }

    /// Weighted least squares.
    private static func solved(_ x: [[Double]], _ y: [Double], _ w: [Double]) -> [Double]? {
        let n = x[0].count
        var a = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n)
        for (k, r) in x.enumerated() { for i in 0..<n { for j in 0..<n { a[i][j] += w[k] * r[i] * r[j] }; a[i][n] += w[k] * r[i] * y[k] } }
        for i in 0..<n {
            guard let p = (i..<n).max(by: { abs(a[$0][i]) < abs(a[$1][i]) }), abs(a[p][i]) > 1e-9 else { return nil }
            a.swapAt(i, p)
            for r in 0..<n where r != i { let k = a[r][i] / a[i][i]; for c in i...n { a[r][c] -= k * a[i][c] } }
        }
        return (0..<n).map { a[$0][n] / a[$0][$0] }
    }
}
