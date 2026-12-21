import PadKit
import SwiftUI

enum Zones {
    static let colours: [Color] = [
        Color(red: 0.56, green: 0.56, blue: 0.58),  // 1 grey
        Color(red: 0.18, green: 0.55, blue: 1.00),  // 2 blue
        Color(red: 0.20, green: 0.78, blue: 0.35),  // 3 green
        Color(red: 1.00, green: 0.84, blue: 0.04),  // 4 yellow
        Color(red: 1.00, green: 0.62, blue: 0.04),  // 5 orange
        Color(red: 1.00, green: 0.23, blue: 0.19),  // 6 red
    ]
    static func colour(_ zone: Int) -> Color { colours[max(1, min(6, zone)) - 1] }
}

/// The workout's shape: one block per step (height = speed, colour = zone), ramps as slopes.
/// With `clock`, the finished part is dimmed and a cursor marks the current position.
struct ProfileChart: View {
    let workout: Workout
    var clock: Double? = nil
    var trace: [(t: Double, speed: Double, hr: Int?)] = []
    var showAxes = false

    var body: some View {
        Canvas { ctx, size in
            let total = max(1, Double(workout.duration))
            let top = max(workout.peakKmh, trace.map(\.speed).max() ?? 0, 1) * 1.12
            let bottomPad: CGFloat = showAxes ? 16 : 0
            let h = size.height - bottomPad
            func x(_ t: Double) -> CGFloat { CGFloat(t / total) * size.width }
            func y(_ v: Double) -> CGFloat { h - CGFloat(v / top) * (h - 4) }

            if showAxes {
                let step = top > 8 ? 2.0 : 1.0
                var v = step
                while v < top {
                    var p = Path(); p.move(to: CGPoint(x: 0, y: y(v))); p.addLine(to: CGPoint(x: size.width, y: y(v)))
                    ctx.stroke(p, with: .color(.white.opacity(0.08)), lineWidth: 1)
                    v += step
                }
            }

            var t0 = 0.0
            for (si, s) in workout.steps.enumerated() {
                let d = Double(s.duration)
                let slices = s.isRamp ? max(1, Int((d / 10).rounded(.up))) : 1
                for i in 0..<slices {
                    let a = t0 + d * Double(i) / Double(slices), b = t0 + d * Double(i + 1) / Double(slices)
                    let va = s.speed(at: a - t0), vb = s.speed(at: b - t0)
                    var p = Path()
                    p.move(to: CGPoint(x: x(a), y: h))
                    p.addLine(to: CGPoint(x: x(a), y: y(va)))
                    p.addLine(to: CGPoint(x: x(b) + 0.5, y: y(vb)))
                    p.addLine(to: CGPoint(x: x(b) + 0.5, y: h))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(Zones.colour(workout.zone((va + vb) / 2, step: si))))
                }
                if t0 > 0 {
                    var sep = Path(); sep.move(to: CGPoint(x: x(t0), y: y(max(s.speedFrom, s.speedEnd)))); sep.addLine(to: CGPoint(x: x(t0), y: h))
                    ctx.stroke(sep, with: .color(.black.opacity(0.45)), lineWidth: 1.2)
                }
                t0 += d
            }

            if showAxes {
                let tick: Double = total > 2400 ? 600 : total > 900 ? 300 : 60
                var t = tick
                while t < total {
                    ctx.draw(Text(formatDuration(t)).font(.system(size: 10)).foregroundStyle(.secondary),
                             at: CGPoint(x: x(t), y: size.height - 6))
                    t += tick
                }
                var v = top > 8 ? 2.0 : 1.0
                while v < top {
                    // Above its line, or below it when there's no room at the top.
                    let ly = y(v) < 14 ? y(v) + 7 : y(v) - 7
                    ctx.draw(Text("\(Int(v)) km/h").font(.system(size: 10)).foregroundStyle(.secondary),
                             at: CGPoint(x: 4, y: ly), anchor: .leading)
                    v += top > 8 ? 2.0 : 1.0
                }
            }

            guard let clock else { return }
            let cx = x(clock)
            ctx.fill(Path(CGRect(x: 0, y: 0, width: cx, height: h)), with: .color(.black.opacity(0.5)))

            // Heart rate (dashed, 40–200 bpm over the chart height) and actual belt speed.
            let hrPts = trace.compactMap { p in p.hr.map { CGPoint(x: x(p.t), y: h - CGFloat(min(max(Double($0) - 40, 0), 160) / 160) * (h - 4)) } }
            if hrPts.count > 1 {
                var p = Path(); p.addLines(hrPts)
                ctx.stroke(p, with: .color(Color(red: 1, green: 0.22, blue: 0.37)), style: StrokeStyle(lineWidth: 2, lineJoin: .round, dash: [4, 3]))
            }
            if trace.count > 1 {
                var p = Path(); p.addLines(trace.map { CGPoint(x: x($0.t), y: y($0.speed)) })
                ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
            }
            var cur = Path(); cur.move(to: CGPoint(x: cx, y: 0)); cur.addLine(to: CGPoint(x: cx, y: h))
            ctx.stroke(cur, with: .color(.white), lineWidth: 2)
            let dotY = y(trace.last?.speed ?? workout.target(at: clock) ?? 0)
            ctx.fill(Path(ellipseIn: CGRect(x: cx - 6, y: dotY - 6, width: 12, height: 12)), with: .color(.white))
        }
    }
}
