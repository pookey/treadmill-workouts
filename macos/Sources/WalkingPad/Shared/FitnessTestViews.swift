import PadKit
import SwiftUI

extension FitnessTest.Mode {
    var colour: Color { self == .maximal ? .orange : Color(red: 0.35, green: 0.68, blue: 1) }
}

/// Set-up sheet for the fitness test. The two tests run the same speeds and differ in what ends them, so
/// that's what the cards show. Neither is picked for you: it's easy to miss that
/// the wrong one is on until it stops you early.
struct FitnessTestSetup: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var mode: FitnessTest.Mode?
    @Environment(\.dynamicTypeSize) private var textSize

    /// Too few steps up to top speed to work anything out from.
    private var tooSlow: Bool { model.pad.topSpeedKmh < FitnessTest.minTopKmh }
    private var ageValid: Bool { (10...100).contains(model.age) }

    /// The heart rate that ends the gentle test, once there's a max to work it out from.
    private var stopBpm: Int? {
        if let k = model.knownMax { return FitnessTest.stopHeartRate(maxHR: Double(k)) }
        return ageValid ? FitnessTest.stopHeartRate(maxHR: FitnessTest.predictedMaxHR(age: model.age)) : nil
    }

    var body: some View {
        #if os(iOS)
        VStack(spacing: 0) {
            ScrollView { sheet.padding(20) }
            buttons.padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
        }
        #else
        VStack(spacing: 18) { sheet; buttons }.padding(24).frame(width: 580)
        #endif
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Fitness test").font(.title.bold())
                Text("The belt gets faster in steps. Choose when it stops.").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let cards = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            cards {
                card(.maximal, ends: "You stop it", detail: "Keeps going until you press Stop Test. Only if you're used to hard exercise.")
                card(.submaximal, ends: stopBpm.map { "Stops at \($0) bpm" } ?? "Stops at 85%",
                     detail: "Ends by itself at 85% of your max heart rate, with plenty left in the tank.")
            }
            .fixedSize(horizontal: false, vertical: true)
            TestReadiness(pad: model.pad, hr: model.hr)
            details
            Text("Stop at once if you feel dizzy, faint, have chest pain or unusual shortness of breath. The \(model.pad.kind == .r3 ? "remote's" : "treadmill's own") pause always works. This is an estimate, not a medical test.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ m: FitnessTest.Mode, ends: String, detail: String) -> some View {
        let picked = mode == m
        return Button { mode = m } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(m.title).font(.headline)
                    Spacer(minLength: 4)
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle").font(.title3)
                        .foregroundStyle(picked ? m.colour : .secondary)
                }
                TestShape(mode: m, topKmh: model.pad.topSpeedKmh).frame(height: 96)
                Label(ends, systemImage: m == .maximal ? "flag.checkered" : "heart.fill")
                    .font(.subheadline.bold()).foregroundStyle(m.colour).lineLimit(1).minimumScaleFactor(0.7)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(m.technicalName).font(.caption2).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 16).fill(picked ? m.colour.opacity(0.16) : Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(picked ? m.colour : .white.opacity(0.12), lineWidth: picked ? 2.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }

    private var age: Binding<Int?> { Binding(get: { model.age > 0 ? model.age : nil }, set: { model.age = $0 ?? 0 }) }
    private var resting: Binding<Int?> { Binding(get: { model.restingHR > 0 ? model.restingHR : nil }, set: { model.restingHR = $0 ?? 0 }) }

    #if os(iOS)
    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Age") { TextField("years", value: age, format: .number).frame(width: 80) }
            LabeledContent("Resting heart rate (optional)") { TextField("bpm", value: resting, format: .number).frame(width: 80) }
            KnownMaxHRField(model: model)
        }
        .textFieldStyle(.roundedBorder)
        .keyboardType(.numberPad)
    }
    #else
    /// Side by side, so the sheet fits the smallest window.
    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                field("Age", "years", age)
                field("Resting heart rate (optional)", "bpm", resting)
                field("Max heart rate, if you know it", "bpm", KnownMaxHRField.value(model))
            }
            Text(KnownMaxHRField.explanation(model)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .textFieldStyle(.roundedBorder)
    }

    private func field(_ title: String, _ prompt: String, _ value: Binding<Int?>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).lineLimit(1).minimumScaleFactor(0.8)
            TextField(prompt, value: value, format: .number).accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    private var buttons: some View {
        VStack(spacing: 8) {
            if mode == nil || !ageValid {
                Text(mode == nil ? "Choose a test to start" : "Enter your age to start: it sets your predicted max heart rate")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Button { isPresented = false } label: { Label("Back", systemImage: "chevron.left") }
                    .buttonStyle(PillButtonStyle(colour: PillButtonStyle.red))
                    .keyboardShortcut(.cancelAction)
                Button {
                    guard let mode else { return }
                    isPresented = false
                    model.startFitnessTest(mode: mode)
                } label: { Label("Start", systemImage: "play.fill") }
                    .buttonStyle(PillButtonStyle(colour: PillButtonStyle.green))
                    .keyboardShortcut(.defaultAction)
                    .disabled(mode == nil || !ageValid || tooSlow)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }
}

/// A wide pill with a drop shadow. The colours are dark enough for white text.
struct PillButtonStyle: ButtonStyle {
    static let red = Color(red: 0.80, green: 0.16, blue: 0.18)
    static let green = Color(red: 0.08, green: 0.52, blue: 0.24)
    let colour: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(.white.opacity(enabled ? 1 : 0.55))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: compactLayout ? 52 : 40)
            .background(Capsule().fill(enabled ? colour : Color.white.opacity(0.12))
                .shadow(color: .black.opacity(enabled ? 0.45 : 0), radius: 6, y: 3))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// The strap and the handle: what the test needs before it can run.
private struct TestReadiness: View {
    @ObservedObject var pad: PadClient
    @ObservedObject var hr: HeartRateMonitor

    var body: some View {
        let hasHR = hr.connected || hr.current != nil
        VStack(alignment: .leading, spacing: 8) {
            line(hasHR, "heart.fill", hasHR ? hr.current.map { "Heart rate: \($0) bpm" } ?? "Heart-rate strap connected"
                 : "No heart rate yet. Put on your strap, or your Watch.")
            if !pad.hasHandle {
                let slow = pad.topSpeedKmh < FitnessTest.minTopKmh
                line(pad.connected && !slow, "speedometer",
                     slow ? String(format: "The test needs a top speed of at least %.0f km/h.", FitnessTest.minTopKmh)
                     : !pad.connected ? "The treadmill isn't connected yet."
                     : String(format: "The test goes up to %.1f km/h at most. Change that in Settings.", pad.topSpeedKmh))
            } else {
                line(pad.connected && !pad.limited, "arrow.up.to.line", !pad.connected ? "Lift the pad's handle, so it can go above 6 km/h."
                     : pad.limited ? String(format: "The handle is down (max %.0f km/h). Lift it.", pad.maxSpeedKmh) : "Handle is up")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }

    private func line(_ ok: Bool, _ symbol: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if ok { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        }
        .font(.callout)
        .foregroundStyle(ok ? Color.primary : .orange)
        .accessibilityElement(children: .combine)
    }
}

/// A sketch of a test: the belt's speed as steps, and a heart rate climbing to what ends it. The gentle test
/// leaves the steps it never reaches as outlines. The heart rate is an example, not a prediction.
private struct TestShape: View {
    let mode: FitnessTest.Mode
    let topKmh: Double

    var body: some View {
        Canvas { ctx, size in
            // The hold at top speed can last half an hour: a short stretch of it is enough here.
            let steps = FitnessTest.protocolWorkout(maxKmh: topKmh).steps.map { s in
                (kmh: s.speedFrom, seconds: s.label == FitnessTest.holdLabel ? 240.0 : Double(s.duration), cool: s.label == "Cool down")
            }
            let total = steps.reduce(0) { $0 + $1.seconds }
            let hard = total - (steps.last?.seconds ?? 0)
            let warm = Double(FitnessTest.warmupSeconds)
            let limit = FitnessTest.submaxStopFraction
            // Heart rate as a fraction of max: half at the start, all of it at the end of the hold.
            func heart(_ t: Double) -> Double { t < warm ? 0.5 + 0.08 * t / warm : 0.58 + 0.42 * (t - warm) / (hard - warm) }
            let end = mode == .maximal ? hard : warm + (limit - 0.58) / 0.42 * (hard - warm)

            let floor = size.height - 1
            func x(_ t: Double) -> CGFloat { CGFloat(t / total) * size.width }
            func speedY(_ v: Double) -> CGFloat { floor - CGFloat(v / max(topKmh, 1)) * size.height * 0.62 }
            func heartY(_ f: Double) -> CGFloat { floor - CGFloat((f - 0.4) / 0.6) * (size.height - 14) }

            var t0 = 0.0
            for s in steps where !s.cool {
                let bar = CGRect(x: x(t0) + 0.5, y: speedY(s.kmh), width: x(t0 + s.seconds) - x(t0) - 1, height: floor - speedY(s.kmh))
                let shape = Path(roundedRect: bar, cornerRadius: 1.5)
                ctx.stroke(shape, with: .color(.white.opacity(0.16)), lineWidth: 0.8)
                var done = ctx
                done.clip(to: Path(CGRect(x: 0, y: 0, width: x(end), height: size.height)))
                done.fill(shape, with: .color(mode.colour.opacity(0.55)))
                t0 += s.seconds
            }

            // Where it ends.
            let stop = CGPoint(x: x(end), y: heartY(heart(end)))
            if mode == .submaximal {
                var line = Path(); line.move(to: CGPoint(x: 0, y: stop.y)); line.addLine(to: CGPoint(x: size.width, y: stop.y))
                ctx.stroke(line, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ctx.draw(Text("85%").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.8)), at: CGPoint(x: 1, y: stop.y - 7), anchor: .leading)
            }
            var pulse = Path()
            pulse.move(to: CGPoint(x: 0, y: heartY(heart(0))))
            for t in stride(from: 0.0, to: end, by: 20) { pulse.addLine(to: CGPoint(x: x(t), y: heartY(heart(t)))) }
            pulse.addLine(to: stop)
            ctx.stroke(pulse, with: .color(Zones.heartRed), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

            var drop = Path(); drop.move(to: stop); drop.addLine(to: CGPoint(x: stop.x, y: floor))
            ctx.stroke(drop, with: .color(.white), lineWidth: 1.5)
            let r: CGFloat = 9
            ctx.fill(Path(ellipseIn: CGRect(x: stop.x - r, y: stop.y - r, width: 2 * r, height: 2 * r)), with: .color(.white))
            ctx.draw(Text(Image(systemName: mode == .maximal ? "hand.raised.fill" : "stop.fill")).font(.system(size: 10, weight: .bold)).foregroundStyle(.black), at: stop)
        }
        .accessibilityHidden(true)
    }
}

/// The max heart rate you know, if any. It overrides the test peak and the age formula.
struct KnownMaxHRField: View {
    @ObservedObject var model: AppModel

    static func value(_ model: AppModel) -> Binding<Int?> {
        Binding(get: { model.knownMaxHR > 0 ? model.knownMaxHR : nil }, set: { model.knownMaxHR = $0 ?? 0 })
    }

    static func explanation(_ model: AppModel) -> String {
        model.knownMax != nil
            ? "Used instead of the test peak and the age formula, for VO2max and every zone. Clear it to go back."
            : "From a race or a hard effort. It's more accurate than the age formula, and the test on this pad may not get you to your maximum."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Max heart rate, if you know it") {
                TextField("bpm", value: Self.value(model), format: .number)
                    .frame(width: 80)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
            }
            Text(Self.explanation(model))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Results of a fitness test.
struct FitnessTestResultView: View {
    @ObservedObject var model: AppModel
    let shown: FitnessTest.Result
    var onClose: () -> Void

    init(model: AppModel, result: FitnessTest.Result, onClose: @escaping () -> Void) {
        self.model = model; self.shown = result; self.onClose = onClose
    }

    var body: some View {
        #if os(iOS)
        ScrollView { sheet }
        #else
        sheet
        #endif
    }

    /// The result worked out again if you've changed your known max heart rate since.
    private var result: FitnessTest.Result {
        if let t = model.latestTest, t.date == shown.date { return t }
        return shown
    }

    private var maxTitle: String {
        if result.maxHRKnown == true { return "Max HR (yours)" }
        return result.maxHRMeasured ? "Max HR (measured)" : "Max HR (age-predicted)"
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fitness test results").font(.title.bold())
            Text(result.mode == .maximal ? "Full test, ended by you" : "Gentle test, stops at 85% of your max heart rate")
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compactLayout ? 140 : 180), spacing: 14)], spacing: 14) {
                Tile(title: "VO2max estimate", value: result.vo2max.map { String(format: "%.0f", $0) } ?? "–", size: 48)
                Tile(title: maxTitle, value: "\(result.maxHR)", size: 48,
                     valueColour: Color(red: 1, green: 0.22, blue: 0.37))
                Tile(title: "Threshold speed", value: result.thresholdKmh.map { String(format: "%.1f", $0) } ?? "–", size: 48)
            }
            Text("VO2max in ml/kg/min, from your heart rate across \(result.stages.count) stages (ACSM equations, extrapolated to max HR). Expect ±10–15%. Threshold speed is where your heart rate reaches about 88% of max.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if result.thresholdKmh != nil, model.thresholdFromTest {
                Text("Your workouts now go by this threshold speed.").font(.callout).foregroundStyle(.green)
            }
            Text("Heart-rate zones" + (result.restingHR != nil ? " (heart-rate reserve)" : " (% of max)")).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(Array(result.hrZones.enumerated()), id: \.offset) { i, z in
                    VStack(alignment: .leading) {
                        Text(z.name).font(.caption.bold())
                        Text("\(z.low)–\(z.high)").font(.title3.monospacedDigit())
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Zones.colour([1, 2, 3, 5, 6][i]).opacity(0.35)))
                }
            }
            ForEach(result.notes, id: \.self) { Label($0, systemImage: "info.circle").font(.callout) }
            KnownMaxHRField(model: model)
            HStack {
                Spacer()
                Button("Close") { onClose() }
                if result.thresholdKmh != nil, !model.thresholdFromTest {
                    Button("Use This Threshold") { model.thresholdFromTest = true; onClose() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 640)
        #endif
    }
}
