import Foundation

extension BodyOutline {
    /// Follows the edge of the person, then keeps only the points the shape needs.
    init(tracing s: BodyShape) {
        struct Corner: Hashable { var x: Int, y: Int }
        // Every pixel edge with the person on one side, walked with the person on the right.
        var next: [Corner: [Corner]] = [:]
        func edge(_ a: Corner, _ b: Corner) { next[a, default: []].append(b) }
        /// Edges along the line between two rows: where exactly one of them is the person.
        func between(_ above: [BodyShape.Run], _ below: [BodyShape.Run], y: Int) {
            func pieces(_ a: [BodyShape.Run], minus b: [BodyShape.Run], _ add: (Int, Int) -> Void) {
                for r in a {
                    var x = r.from
                    for q in b where q.to > r.from && q.from < r.to { if q.from > x { add(x, q.from) }; x = max(x, q.to) }
                    if x < r.to { add(x, r.to) }
                }
            }
            // Split at every corner, so that rings meet the upright edges.
            let cuts = Set((above + below).flatMap { [$0.from, $0.to] }).sorted()
            func split(_ a: Int, _ b: Int) -> [(Int, Int)] {
                let p = [a] + cuts.filter { $0 > a && $0 < b } + [b]
                return Array(zip(p, p.dropFirst()))
            }
            pieces(below, minus: above) { a, b in for (p, q) in split(a, b) { edge(Corner(x: p, y: y), Corner(x: q, y: y)) } }
            pieces(above, minus: below) { a, b in for (p, q) in split(a, b) { edge(Corner(x: q, y: y), Corner(x: p, y: y)) } }
        }
        for y in 0...s.height {
            between(y > 0 ? s.rows[y - 1] : [], y < s.height ? s.rows[y] : [], y: y)
            if y < s.height { for r in s.rows[y] {
                edge(Corner(x: r.from, y: y + 1), Corner(x: r.from, y: y))
                edge(Corner(x: r.to, y: y), Corner(x: r.to, y: y + 1))
            } }
        }
        var loops: [[Corner]] = []
        for start in next.keys.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
            while let first = next[start]?.popLast() {
                var ring = [start], at = first
                while at != start, let to = next[at]?.popLast() { ring.append(at); at = to }
                loops.append(ring)
            }
        }
        let h = Double(s.height)
        let hips = s.band(46, 52).compactMap { s.rows[$0].max { $0.width < $1.width }?.middle }
        let mid = hips.isEmpty ? s.centre : hips.reduce(0, +) / Double(hips.count)
        rings = loops.compactMap { loop in
            guard Self.area(loop.map { (Double($0.x), Double($0.y)) }) > 0.0003 * h * h else { return nil }  // a pinhole
            // Halfway along each edge takes the stairs out of a slope.
            let n = loop.count
            let p = loop.indices.map { i -> BodyPoint in
                let a = loop[i], b = loop[(i + 1) % n]
                return BodyPoint(x: (Double(a.x + b.x) / 2 - mid) / h, y: 1 - Double(a.y + b.y) / 2 / h)
            }
            return Self.simplified(p, within: 0.0012)
        }
    }

    private static func area(_ p: [(Double, Double)]) -> Double {
        abs(p.indices.reduce(0) { t, i in let a = p[i], b = p[(i + 1) % p.count]; return t + a.0 * b.1 - b.0 * a.1 }) / 2
    }

    /// Leaves out points that are less than `d` off the line between their neighbours (Douglas–Peucker).
    private static func simplified(_ p: [BodyPoint], within d: Double) -> [BodyPoint] {
        guard p.count > 8 else { return p }
        var keep = [Bool](repeating: false, count: p.count)
        let half = p.count / 2
        keep[0] = true; keep[half] = true; keep[p.count - 1] = true
        var todo = [(0, half), (half, p.count - 1)]
        while let (a, b) = todo.popLast() {
            guard b - a > 1 else { continue }
            let dx = p[b].x - p[a].x, dy = p[b].y - p[a].y, len = max((dx * dx + dy * dy).squareRoot(), 1e-9)
            var far = d, at = -1
            for i in (a + 1)..<b {
                let off = abs((p[i].x - p[a].x) * dy - (p[i].y - p[a].y) * dx) / len
                if off > far { far = off; at = i }
            }
            if at > 0 { keep[at] = true; todo.append((a, at)); todo.append((at, b)) }
        }
        // Rounded to a tenth of a millimetre or so: it's kept as text.
        return p.indices.filter { keep[$0] }.map { BodyPoint(x: (p[$0].x * 10000).rounded() / 10000, y: (p[$0].y * 10000).rounded() / 10000) }
    }
}
