import Charts
import MapKit
import PadKit
import SwiftUI

/// What you've done: this week, the last weeks, time in heart-rate zones, fitness over time, every workout.
struct HistoryView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var history: HistoryStore
    @State private var shown: WorkoutSummary?
    @State private var tests: [FitnessTest.Result] = []
    @State private var measure = Measure.time

    enum Measure: String, CaseIterable, Identifiable { case time = "Time", distance = "Distance"; var id: String { rawValue } }

    var body: some View {
        let weeks = History.weeks(history.all, count: 8)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if history.all.isEmpty {
                    ContentUnavailableView("No workouts yet", systemImage: "figure.walk",
                                           description: Text("Workouts of a minute or more show up here."))
                } else {
                    let row = compactLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                    row {
                        weeksCard(weeks)
                        if let zones = model.hrZones { zonesCard(zones) }
                    }
                    if tests.filter({ $0.vo2max != nil }).count > 1 { fitnessCard }
                    list
                }
            }
            .padding(compactLayout ? 16 : 24)
        }
        .onAppear { tests = model.loadTests(); history.refresh() }
        .sheet(item: $shown) { WorkoutDetail(model: model, summary: $0) }
    }

    // MARK: Cards

    private func weeksCard(_ weeks: [History.Week]) -> some View {
        let now = weeks.last
        return Card {
            HStack {
                Text("This week").font(.headline)
                Spacer()
                Picker("Show", selection: $measure) { ForEach(Measure.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 170)
            }
            Text("\(now?.workouts ?? 0) workout\(now?.workouts == 1 ? "" : "s") · \(formatDuration(now?.seconds ?? 0)) · \(km(Int(now?.distanceM ?? 0)))")
                .font(.title3.bold())
            Chart(weeks) { w in
                BarMark(x: .value("Week", w.start, unit: .weekOfYear),
                        y: .value(measure == .time ? "Minutes" : "km", measure == .time ? w.seconds / 60 : w.distanceM / 1000),
                        width: .fixed(18))
                    .cornerRadius(4)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(w.start.formatted(.dateTime.day().month()))
                    .accessibilityValue("\(CuePlanner.spokenDuration(Int(w.seconds))), \(km(Int(w.distanceM)))")
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) }
            }
            .chartYAxisLabel(measure == .time ? "minutes a week" : "km a week")
            .frame(height: 150)
        }
    }

    private func zonesCard(_ zones: [FitnessTest.Zone]) -> some View {
        let since = Date().addingTimeInterval(-28 * 86400)
        let seconds = History.seconds(inZones: zones, history.all.filter { $0.start > since })
        return VStack(alignment: .leading, spacing: 6) {
            ZoneBars(zones: zones, seconds: seconds)
            Text("Last 4 weeks").font(.caption).foregroundStyle(.secondary).padding(.leading, 14)
        }
    }

    private var fitnessCard: some View {
        // Worked out again with the max heart rate you know, so the points compare.
        let points = tests.compactMap { t in
            let r = model.knownMax != nil || t.maxHRKnown == true ? FitnessTest.reanalysed(t, knownMaxHR: model.knownMax, restingHR: t.restingHR) : t
            return r.vo2max.map { (date: t.date, vo2: $0) }
        }
        let low = (points.map(\.vo2).min() ?? 30) - 3, high = (points.map(\.vo2).max() ?? 50) + 3
        return Card {
            Text("VO2max estimate").font(.headline)
            Chart(points, id: \.date) { p in
                LineMark(x: .value("Date", p.date), y: .value("VO2max", p.vo2)).lineStyle(.init(lineWidth: 2))
                PointMark(x: .value("Date", p.date), y: .value("VO2max", p.vo2)).symbolSize(70)
                    .annotation(position: .top) { Text(String(format: "%.0f", p.vo2)).font(.caption).foregroundStyle(.secondary) }
            }
            .chartYScale(domain: low...high)
            .frame(height: 150)
            Text("From your fitness tests, in ml/kg/min. Each is good to about ±10–15%.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var list: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            Text("Workouts").font(.headline)
            ForEach(history.all) { s in
                Button { shown = s } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).font(.headline).lineLimit(1)
                            Text(s.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                                .font(.caption).foregroundStyle(.secondary)
                            if s.outdoor == true { OutsideLabel().font(.caption) }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(formatDuration(s.activeSeconds)).font(.callout.bold().monospacedDigit())
                            Text(km(Int(s.distanceM)) + (s.outdoor == true ? " · \(Pace.text(s.averageSpeedKmh)) /km" : "") + (s.averageHR.map { " · \($0) bpm" } ?? "")).font(.caption).foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            }
        }
    }
}

/// Marks a workout that wasn't on the treadmill.
struct OutsideLabel: View {
    var body: some View { Label("Outside", systemImage: "figure.run").foregroundStyle(.green) }
}

/// A rounded panel, as on the other screens.
struct Card<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }
}

/// One workout from the history: totals, time in zone, and heart rate and speed over time.
struct WorkoutDetail: View {
    @ObservedObject var model: AppModel
    let summary: WorkoutSummary
    @State private var session: HealthSession?
    @State private var loaded = false
    @Environment(\.dismiss) private var dismiss
    private var outside: Bool { summary.outdoor == true }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(summary.name).font(.title2.bold())
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Text(summary.start.formatted(date: .complete, time: .shortened)).foregroundStyle(.secondary)
                if outside { OutsideLabel().font(.callout) }
                if let route = session?.route { RouteMap(route: route) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    Tile(title: "Total Time", value: formatDuration(summary.activeSeconds), valueColour: MetricColour.time)
                    Tile(title: "Distance", value: km(Int(summary.distanceM)), valueColour: MetricColour.distance)
                    Tile(title: "Active Energy", value: "\(Int(summary.kcal)) kcal", valueColour: MetricColour.energy)
                    if let a = summary.averageHR, let m = summary.maxHR {
                        Tile(title: "Heart Rate", value: "\(a) avg · \(m) max", valueColour: Zones.heartRed)
                    }
                    Tile(title: "Steps", value: "\(summary.steps)", valueColour: MetricColour.steps)
                    if let up = summary.ascentM, up >= 1 { Tile(title: "Climbed", value: "\(Int(up.rounded())) m") }
                    if outside {
                        Tile(title: "Avg. Pace", value: "\(Pace.text(summary.averageSpeedKmh)) /km") {
                            Text(String(format: "%.1f km/h", summary.averageSpeedKmh)).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Tile(title: "Avg. Speed", value: String(format: "%.1f km/h", summary.averageSpeedKmh))
                    }
                }
                if let zones = model.hrZones, !summary.secondsAtBpm.isEmpty { ZoneBars(zones: zones, seconds: summary.secondsInZones(zones)) }
                if let session {
                    line("Heart rate, bpm", Self.thin(session.heartRate.map { ($0.t, $0.value) }), Zones.heartRed, zero: false)
                    line(outside ? "Pace, min/km" : "Speed, km/h", Self.speeds(session), .accentColor, zero: true, pace: outside)
                } else if loaded {
                    Text("The minute-by-minute recording is on the device that ran this workout.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(compactLayout ? 16 : 24)
        }
        #if os(macOS)
        .frame(width: 640, height: 680)
        #endif
        .task { session = await model.history.detail(summary); loaded = true }
    }

    /// `pace`: the points are speeds, with the axis marked in minutes per km. Up is still faster.
    @ViewBuilder private func line(_ title: String, _ points: [(Date, Double)], _ colour: Color, zero: Bool, pace: Bool = false) -> some View {
        if points.count > 2 {
            let lo = points.map(\.1).min()!, hi = points.map(\.1).max()!
            let name = { (v: Double) in pace ? Pace.text(v) : "\(Int(v.rounded()))" }
            Card {
                Text(title).font(.headline)
                let chart = Chart(Array(points.enumerated()), id: \.offset) { _, p in
                    LineMark(x: .value("Minutes", p.0.timeIntervalSince(summary.start) / 60), y: .value(title, p.1))
                        .lineStyle(.init(lineWidth: 2)).foregroundStyle(colour)
                }
                .chartYScale(domain: (zero ? 0 : (lo - 5))...(hi + (zero ? 1 : 5)))
                .chartXAxisLabel("minutes")
                .frame(height: 140)
                .accessibilityLabel("\(title) over the workout, \(name(lo)) to \(name(hi))")
                if pace {
                    chart.chartYAxis {
                        AxisMarks { v in
                            AxisGridLine()
                            AxisValueLabel { if let kmh = v.as(Double.self), kmh >= 2 { Text(Pace.text(kmh)) } }
                        }
                    }
                } else {
                    chart
                }
            }
        }
    }

    /// At most a few hundred points: the mean of each stretch.
    static func thin(_ p: [(Date, Double)], to n: Int = 240) -> [(Date, Double)] {
        guard p.count > n else { return p }
        let k = (p.count + n - 1) / n
        return stride(from: 0, to: p.count, by: k).map { i in
            let s = p[i..<min(i + k, p.count)]
            return (s[s.startIndex].0, s.reduce(0) { $0 + $1.1 } / Double(s.count))
        }
    }

    /// Speed over stretches of at least 30 s, because the pad counts distance 10 m at a time.
    static func speeds(_ s: HealthSession) -> [(Date, Double)] {
        var out: [(Date, Double)] = []
        guard var a = s.distance.first else { return [] }
        for b in s.distance where b.t.timeIntervalSince(a.t) >= 30 {
            out.append((a.t, (b.value - a.value) / b.t.timeIntervalSince(a.t) * 3.6))
            a = b
        }
        return out
    }
}

/// Where you went. The map comes from Apple; the route itself stays in the app.
struct RouteMap: View {
    let route: [GeoPoint]

    var body: some View {
        let way = route.filter { $0.hAcc >= 0 }.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        if way.count > 1 {
            // Not interactive, so it doesn't catch the scrolling. It frames the whole route by itself.
            Map(initialPosition: .automatic, interactionModes: []) {
                MapPolyline(coordinates: way).stroke(MetricColour.distance, lineWidth: 4)
                Marker("Start", systemImage: "figure.run", coordinate: way[0]).tint(.green)
                Marker("End", systemImage: "flag.checkered", coordinate: way[way.count - 1]).tint(.red)
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .frame(height: 260)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Map of your route")
        }
    }
}
