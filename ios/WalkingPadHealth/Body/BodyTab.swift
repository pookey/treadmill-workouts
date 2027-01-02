import Charts
import PadKit
import SwiftUI

/// Body tracking: check-ins from photos (and a tape measure), what has changed, and where.
struct BodyTab: View {
    @ObservedObject var model: AppModel
    @StateObject private var store = BodyStore()
    @State private var sheet: Sheet?
    @State private var asking: Ask?
    @Environment(\.scenePhase) private var phase

    enum Sheet: Identifiable {
        case setup(thenCheckIn: Bool), checkIn, tape, compare, video, body, help, detail(UUID)
        var id: String {
            switch self {
            case .setup: "setup"
            case .checkIn: "checkIn"
            case .tape: "tape"
            case .compare: "compare"
            case .video: "video"
            case .body: "body"
            case .help: "help"
            case let .detail(id): id.uuidString
            }
        }
    }
    enum Ask { case photos, everything }

    private var ready: Bool { store.heightCm != nil && store.sex != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if store.checkIns.isEmpty { empty } else { summary }
                buttons
                if !store.checkIns.isEmpty {
                    if store.trend.repeats < BodyTrend.repeatsAdvised { repeatsCard }
                    if !store.trend.readings(.bodyFat).isEmpty { fatCard }
                    ForEach(BodyPart.allCases) { part in
                        if hasCard(part) {
                            BodyPartCard(part: part, trend: store.trend)
                        }
                    }
                    list
                }
                if ready { settings }
            }
            .padding(16)
        }
        .onAppear { store.load() }
        .onChange(of: phase) { _, p in if p == .active { store.load() } }
        .sheet(item: $sheet) { s in
            switch s {
            case let .setup(then):
                BodySetupView(model: model, store: store) { saved in
                    sheet = saved && then ? .checkIn : nil
                }
            case .checkIn: BodyNewCheckIn(model: model, store: store)
            case .tape: BodyTapeView(store: store, checkIn: nil, age: age)
            case .compare: BodyCompareView(store: store)
            case .video:
                if let h = store.heightCm, let s = store.sex {
                    BodyTurnTestView(store: store, profile: BodyProfile(heightCm: h, sex: s, age: age))
                }
            case .body:
                if let scene = newest {
                    NavigationStack {
                        Body3DPage(scene: scene).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil } } }
                    }
                }
            case .help: BodyHelpView()
            case let .detail(id): BodyDetailView(store: store, id: id, age: age)
            }
        }
        .alert("Body Tracking", isPresented: Binding(get: { store.problem != nil && sheet == nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.problem ?? "") }
        .confirmationDialog(asking == .photos ? "Delete all body photos?" : "Delete all body tracking?",
                            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible) {
            if asking == .photos {
                Button("Delete Photos", role: .destructive) { store.deletePhotos() }
            } else {
                Button("Delete Everything", role: .destructive) { store.deleteEverything() }
            }
        } message: {
            Text(asking == .photos
                 ? "The measurements and outlines stay. This can't be undone."
                 : "Every check-in, photo, test video and tape measurement goes, along with what was saved to Apple Health. This can't be undone.")
        }
    }

    /// An average of left and right has a card only while some check-ins have nothing finer.
    private func hasCard(_ p: BodyPart) -> Bool {
        let photo = store.trend.readings(.photo(p)).count, tape = store.trend.readings(.tape(p)).count
        return tape > 0 || photo > (p.sides.map { store.trend.readings(.photo($0)).count }.min() ?? 0)
    }

    private var age: Int? { model.age > 0 ? model.age : nil }

    // MARK: Starting

    private var empty: some View {
        Card {
            Label("See where your body is changing", systemImage: "figure.arms.open").font(.title3.bold())
            Text("Take front and side photos every two to four weeks, and the app works out your chest, waist, hips, and each arm, thigh and calf, with a rough range for body fat.")
            Text("Small changes get lost in the scatter between photos, and shape can't tell muscle from fat. It isn't medical advice.")
            Text("Everything stays on this iPhone. Photos are encrypted and never sent anywhere.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    /// The newest check-in with sizes, in 3D.
    private var newest: Body3DScene? { store.checkIns.lazy.compactMap { Body3DScene($0, trend: store.trend) }.first }

    /// The camera and the voice prompts would get in the way of a workout.
    private var busy: Bool { model.runner != nil || model.localActive || model.remote != nil }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { sheet = ready ? .checkIn : .setup(thenCheckIn: true) } label: { Label("New Check-In", systemImage: "camera.fill") }
                .buttonStyle(PillButtonStyle(colour: PillButtonStyle.green))
                .disabled(busy)
            if busy { Text("Finish your workout first.").font(.footnote).foregroundStyle(.secondary) }
            if ready {
                HStack(spacing: 10) {
                    Button { sheet = .tape } label: { Label("Tape Only", systemImage: "ruler").frame(maxWidth: .infinity) }
                    if store.checkIns.filter({ $0.result?.isComparable ?? false }).count > 1 {
                        Button { sheet = .compare } label: { Label("Compare", systemImage: "square.on.square.dashed").frame(maxWidth: .infinity) }
                    }
                }
                .buttonStyle(.bordered).controlSize(.large)
                if newest != nil {
                    Button { sheet = .body } label: { Label("Your Body in 3D", systemImage: "rotate.3d").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).controlSize(.large)
                }
                Button { sheet = .video } label: { Label("Video Test", systemImage: "video").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large).disabled(busy)
            }
            Button { sheet = .help } label: { Label("How It Works", systemImage: "questionmark.circle").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered).controlSize(.large)
        }
    }

    // MARK: Results

    private var summary: some View {
        Card {
            Text(store.trend.summary).font(.title3.bold())
            if let first = store.trend.checkIns.first, store.checkIns.count > 1 {
                Text("Since \(first.date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
            }
            if let hint = store.trend.hint { Text(hint).font(.callout).foregroundStyle(.secondary) }
            if let kg = store.checkIns.first(where: { $0.profile.weightKg != nil })?.profile.weightKg {
                LabeledContent("Weight", value: String(format: "%.1f kg", kg)
                               + (store.trend.weightChange.map { String(format: " (%+.1f)", $0) } ?? ""))
                    .font(.callout)
            }
        }
    }

    private var repeatsCard: some View {
        let n = store.trend.repeats, all = BodyTrend.repeatsAdvised
        return Card {
            Label("Teach the app your own scatter", systemImage: "scope").font(.headline)
            ProgressView(value: Double(n), total: Double(all)).tint(.green)
                .accessibilityLabel("Repeat check-ins").accessibilityValue("\(n) of \(all)")
            Text("\(n) of \(all) check-ins close together. "
                 + (n < BodyTrend.repeatsNeeded
                    ? "Do about ten over two or three days, while your body hasn't changed. Until then the app uses typical figures for how much photos vary."
                    : "The app is already using your own scatter. More repeats make it surer."))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var fatCard: some View {
        let points = store.trend.checkIns.compactMap { c in BodyTrend.bodyFat(c).map { FatPoint(id: c.id, date: c.date, range: $0) } }
        return Card {
            HStack(alignment: .firstTextBaseline) {
                Text("Body fat, rough range").font(.headline)
                Spacer()
                if let r = points.last?.range { Text(bodyFatText(r)).font(.headline.monospacedDigit()).foregroundStyle(MetricColour.energy) }
            }
            BodyChangeText(change: store.trend.change(.bodyFat), unit: "points")
            if points.count > 1 {
                Chart(points) { p in
                    RuleMark(x: .value("Date", p.date), yStart: .value("Low", p.range.low), yEnd: .value("High", p.range.high))
                        .lineStyle(.init(lineWidth: 10, lineCap: .round))
                        .foregroundStyle(MetricColour.energy.opacity(0.7))
                        .accessibilityLabel(p.date.formatted(date: .abbreviated, time: .omitted))
                        .accessibilityValue(bodyFatText(p.range))
                }
                .chartYScale(domain: max(0, (points.map(\.range.low).min() ?? 5) - 2)...((points.map(\.range.high).max() ?? 40) + 2))
                .chartXScale(range: .plotDimension(padding: 12))
                .chartYAxisLabel("%")
                .frame(height: 130)
            }
            Text("An estimate from your waist, height and sex, so it won't show muscle gain. Watch the direction rather than the figure.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Check-ins").font(.headline)
            ForEach(store.checkIns) { c in
                Button { sheet = .detail(c.id) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: c.result == nil ? "ruler" : "figure.arms.open").foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())).font(.headline)
                            Text(line(c)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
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

    private func line(_ raw: BodyCheckIn) -> String {
        if let r = raw.result, !r.isComparable { return "Measured the old way, not compared" }
        let c = store.trend.checkIn(raw.id) ?? raw
        var out: [String] = []
        if let w = c.result?.sizes[.waist] { out.append("Waist \(cmText(w.cm))") }
        if let f = BodyTrend.bodyFat(c) { out.append("Body fat \(bodyFatText(f))") }
        if !c.tape.isEmpty { out.append("\(c.tape.count) by tape") }
        return out.isEmpty ? "No measurements" : out.joined(separator: " · ")
    }

    // MARK: Settings

    private var settings: some View {
        Card {
            Text("Body settings").font(.headline)
            Button("Height and Sex…") { sheet = .setup(thenCheckIn: false) }
            Divider()
            if store.health.available {
                Toggle("Save to Apple Health", isOn: Binding(get: { store.savesToHealth }, set: { on in
                    guard on else { store.setSavesToHealth(false); return }
                    Task {
                        if store.isDemo { store.setSavesToHealth(true); return }
                        if await store.health.allowSaving() { store.setSavesToHealth(true) }
                        else { store.problem = "Apple Health isn't letting this app save waist or body fat. You can allow it in the Health app, under your profile › Apps › Walking Pad." }
                    }
                }))
                Text("Saves the waist and body fat of every check-in, including earlier ones. The body fat is a rough estimate, and Health will show it as a single figure. Deleting a check-in removes its figures.")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
            }
            Toggle("Keep photos", isOn: Binding(get: { store.keepPhotos }, set: { store.setKeepPhotos($0) }))
            Text("Kept encrypted in the app, out of your photo library and your backups. Without them you can still compare outlines.")
                .font(.footnote).foregroundStyle(.secondary)
            if store.hasPhotos { Button("Delete All Photos…", role: .destructive) { asking = .photos } }
            Button("Delete All Body Tracking…", role: .destructive) { asking = .everything }
        }
    }
}

private struct FatPoint: Identifiable {
    var id: UUID
    var date: Date
    var range: BodyRange
}

func cmText(_ cm: Double) -> String { String(format: "%.1f cm", cm) }
func bodyFatText(_ r: BodyRange) -> String { "\(Int(r.low.rounded()))–\(Int(r.high.rounded()))%" }

/// "+1.6 cm since the start", or that it's too small to tell.
struct BodyChangeText: View {
    let change: BodyTrend.Change?
    var unit = "cm"
    var since = "since the start"
    /// Without the size a change would need.
    var brief = false

    var body: some View {
        if let c = change {
            Label {
                Text(c.isClear
                     ? String(format: "%+.1f \(unit) \(since)", c.delta)
                     : brief ? "No clear change" : String(format: "No clear change \(since) (under %.1f \(unit) can be scatter)", c.needed))
            } icon: {
                Image(systemName: c.isUp ? "arrow.up.right" : c.isDown ? "arrow.down.right" : "equal")
            }
            .font(.callout)
            .foregroundStyle(c.isClear ? .primary : .secondary)
        }
    }
}

/// One part of the body over time: the photos as a line, the tape as points, and the band that could just be scatter.
struct BodyPartCard: View {
    let part: BodyPart
    let trend: BodyTrend

    var body: some View {
        let photo = trend.readings(.photo(part)), tape = trend.readings(.tape(part))
        let needed = trend.needed(.photo(part))
        let band: [Double] = photo.first.map { [$0.value - needed, $0.value + needed] } ?? []
        let values: [Double] = photo.map(\.value) + tape.map(\.value) + band
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(part.name).font(.headline)
                Spacer()
                if let last = photo.last ?? tape.last {
                    Text(cmText(last.value) + (photo.isEmpty ? " by tape" : "")).font(.headline.monospacedDigit()).foregroundStyle(MetricColour.distance)
                }
            }
            if !photo.isEmpty { BodyChangeText(change: trend.change(.photo(part))) }
            if tape.count > 1 { BodyChangeText(change: trend.change(.tape(part)), since: "by tape since the start") }
            if photo.count + tape.count > 1, let lo = values.min(), let hi = values.max() {
                Chart {
                    if photo.count > 1, let first = photo.first, let last = photo.last {
                        RectangleMark(xStart: .value("From", first.date), xEnd: .value("To", last.date),
                                      yStart: .value("Low", first.value - needed), yEnd: .value("High", first.value + needed))
                            .foregroundStyle(Color.white.opacity(0.10))
                            .accessibilityHidden(true)
                    }
                    ForEach(photo) { r in
                        LineMark(x: .value("Date", r.date), y: .value("cm", r.value), series: .value("Kind", "Photos"))
                            .lineStyle(.init(lineWidth: 2)).foregroundStyle(MetricColour.distance)
                        PointMark(x: .value("Date", r.date), y: .value("cm", r.value))
                            .symbolSize(40).foregroundStyle(MetricColour.distance)
                            .accessibilityLabel("Photos, \(r.date.formatted(date: .abbreviated, time: .omitted))")
                            .accessibilityValue(cmText(r.value))
                    }
                    ForEach(tape) { r in
                        PointMark(x: .value("Date", r.date), y: .value("cm", r.value))
                            .symbol(.diamond).symbolSize(70).foregroundStyle(MetricColour.time)
                            .accessibilityLabel("Tape, \(r.date.formatted(date: .abbreviated, time: .omitted))")
                            .accessibilityValue(cmText(r.value))
                    }
                }
                .chartYScale(domain: (lo - 1)...(hi + 1))
                .chartXScale(range: .plotDimension(padding: 12))
                .chartYAxisLabel("cm")
                .frame(height: 140)
                VStack(alignment: .leading, spacing: 2) {
                    if photo.count > 1 {
                        Text("Grey band: could just be photo scatter" + (trend.isLearned(.photo(part)) ? ", from your own repeats." : ", from typical figures."))
                    }
                    if !tape.isEmpty { Text(trend.isLevelled(part)
                         ? "Yellow diamonds: tape. It sets the level of the photos, which show the change."
                         : "Yellow diamonds: tape. Take photos within three days of it, and it sets the level of the photos.") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
