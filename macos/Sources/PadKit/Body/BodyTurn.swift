import Foundation

/// Sizes from someone turning once on the spot in front of the camera. Being tried out beside the photos
/// (see BodyTurnTest): nothing else in the app uses it yet.
///
/// A tape round a body follows its convex outline, and the length of that is pi times the body's width averaged over
/// every direction it's seen from. So the waist and hips come straight from the turn, with no factors fitted on other
/// people. So does the chest, but only with the hands behind the head: with the arms at the sides, they join its
/// outline for most of the turn. Arms and legs hide each other too: they get the photos' sums, over many more frames.
public enum BodyTurn {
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
    /// they're easily mixed up.
    static func across(_ f: BodyFrame) -> Double? {
        guard let l = f.joints[.leftShoulder], let r = f.joints[.rightShoulder] else { return nil }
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

    /// The shoulders' width as a share of their widest, without single jumps.
    private static func widths(_ a: [Double]) -> [Double] {
        let smooth = a.indices.map { i in let w = a[max(0, i - 2)...min(a.count - 1, i + 2)].sorted(); return w[w.count / 2] }
        let widest = smooth.sorted()[min(smooth.count - 1, Int(Double(smooth.count) * 0.9))]
        return widest > 0 ? smooth.map { min($0 / widest, 1) } : smooth
    }

    /// Quarters of the turn done so far, 0 to 4. Starts from facing the camera.
    public static func quarters(_ samples: [Sample]) -> Int {
        let a = samples.compactMap { across($0.frame) }
        return a.count < 5 ? 0 : min(max(phases(widths(a)).count - 1, 0), 4)
    }

    /// Each sample's direction in radians: 0 facing, pi with the back to the camera, 2 pi facing again.
    static func angles(_ samples: [Sample]) -> [Double]? {
        let seen = samples.indices.compactMap { i in across(samples[i].frame).map { (i: i, a: $0) } }
        guard seen.count >= 12 else { return nil }
        let u = widths(seen.map(\.a)), p = phases(u)
        guard p.count >= 5 else { return nil }
        // The middle of each phase is known; between them, the shoulders' width says how far.
        let t = seen.map { samples[$0.i].time }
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
        var seen = samples.compactMap { s in BodyShape(s.frame.mask).map { (sample: s, shape: $0) } }.filter(\.shape.isWhole)
        // Someone who ducked or was cut off is shorter than in the other frames.
        let tall = seen.map(\.shape.height).sorted()
        guard tall.count >= 24 else { throw Problem.tooFew }
        seen = seen.filter { abs(Double($0.shape.height) / Double(tall[tall.count / 2]) - 1) < 0.05 }
        guard seen.count >= 24 else { throw Problem.tooFew }
        guard let angle = angles(seen.map(\.sample)) else { throw Problem.notRound }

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

        // The toes come nearer to the camera and lower in the picture as the person turns to it, which makes them look
        // taller than they are. With their back to it, the heels are right under them: every height is brought to that.
        let waves = angle.map { [1, cos($0), cos(2 * $0)] }
        guard let g = solved(waves, seen.map { Double($0.shape.height) }, Array(repeating: 1, count: seen.count)) else { return out }
        let heights = seen.indices.map { i in
            Double(seen[i].shape.height) * (g[0] - g[1] + g[2]) / (g[0] + g[1] * waves[i][1] + g[2] * waves[i][2])
        }

        for (part, band) in bands where part != .chest || arms == .behindHead {
            let w = seen.indices.compactMap { i -> (angle: Double, width: Double)? in
                let s = seen[i].shape, c = s.centre, above = part == .hips ? s.waistWidth(centre: c) : nil
                // Counted down from the crown, which stays put.
                let from = Int(band.0 / 100 * heights[i]), to = min(Int(band.1 / 100 * heights[i]), s.height)
                let rows = (from..<max(from, to)).compactMap { y -> Double? in
                    if let above { return s.acrossHips(y, centre: c, usual: above) }
                    return s.rows[y].first { Double($0.from) <= c && c < Double($0.to) }.map { Double($0.width) }
                }
                return rows.isEmpty ? nil : (angle[i], rows.reduce(0, +) / Double(rows.count) / heights[i])
            }
            out.sizes[part] = meanWidth(w).map { .pi * $0 * profile.heightCm }
        }
        return out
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
    /// what sticks out above the curve hardly counts, and what sticks out far not at all.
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
            say = off.map { o in let v = o / far; return abs(v) < 1 ? (1 - v * v) * (1 - v * v) * (o > 0 ? 0.3 : 1) : o > 0 ? 0 : 0.05 }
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
