import PadKit
import SwiftUI

extension TrainingPlan.Kind {
    var symbol: String {
        switch self {
        case .norwegian4x4: "flame.fill"
        case .thirtyFifteen: "bolt.fill"
        case .threshold: "gauge.with.dots.needle.67percent"
        case .easy: "figure.walk"
        case .long: "road.lanes"
        case .retest: "heart.text.square"
        }
    }
    var colour: Color {
        switch self {
        case .norwegian4x4, .thirtyFifteen: Zones.colour(6)
        case .threshold: Zones.colour(5)
        case .easy, .long: Zones.colour(3)
        case .retest: .pink
        }
    }
}

extension TrainingPlan.Outcome {
    var symbol: String { self == .done ? "checkmark.circle.fill" : self == .partial ? "circle.lefthalf.filled" : "forward.circle" }
    var colour: Color { self == .done ? .green : self == .partial ? .yellow : .secondary }
    var title: String { self == .done ? "Done" : self == .partial ? "Partly done" : "Skipped" }
}

private func dueText(_ plan: TrainingPlan, _ s: TrainingPlan.Session) -> String {
    let date = dayText(plan.date(of: s))
    switch plan.due(s) {
    case .today: return "Today's session"
    case let .overdue(days): return "Catch up: planned for \(date) (\(days) day\(days == 1 ? "" : "s") ago)"
    case let .upcoming(days, doneToday):
        return (doneToday ? "Done for today. " : "") + "Next session: \(date)" + (days == 1 ? " (tomorrow)" : "") + ". You can do it now."
    }
}

/// The library's "today" card: the plan's next session with a Start button, or a way to make a plan.
struct TodayCard: View {
    @ObservedObject var model: AppModel
    @Binding var showPlan: Bool
    @Binding var showSetup: Bool
    @Binding var showMove: Bool
    @Binding var showTest: Bool

    var body: some View {
        if model.plan == nil {
            unlock
        } else if let plan = model.plan {
            if let s = plan.next {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(dueText(plan, s).uppercased()).font(.caption.bold()).foregroundStyle(.secondary)
                        Spacer()
                        Text("Week \(s.week) of \(plan.weeks) · \(plan.doneCount)/\(plan.sessions.count) done").font(.caption).foregroundStyle(.secondary)
                    }
                    ProgressView(value: plan.progress).tint(.green)
                    let row = compactLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
                    row {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(s.kind.title, systemImage: s.kind.symbol).font(.title2.bold()).foregroundStyle(s.kind.colour)
                            Text("\(formatDuration(Double(s.workout.duration))) · \(s.detail)")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if s.kind != .retest {
                            ProfileChart(workout: s.workout).frame(height: 56).frame(maxWidth: compactLayout ? .infinity : 320)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    let buttons = compactLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                    buttons {
                        Button { model.startPlanSession(s) } label: {
                            Label(s.kind == .retest ? "Start Retest" : "Start", systemImage: "play.fill").frame(maxWidth: compactLayout ? .infinity : nil)
                        }
                        .buttonStyle(.borderedProminent).tint(.green)
                        HStack(spacing: 10) {
                            Button("Skip") { model.markPlan(s.id, .skipped) }
                            Button("Plan") { showPlan = true }
                            Button("Reschedule") { showMove = true }
                        }
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .buttonStyle(.bordered)
                    }
                    .controlSize(.large)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
            } else {
                HStack {
                    Label("Training plan complete: \(plan.doneCount) of \(plan.sessions.count) sessions done.", systemImage: "trophy.fill")
                        .foregroundStyle(.yellow)
                    Spacer()
                    Button("See Progress") { showPlan = true }
                    Button("New Plan") { showSetup = true }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
            }
        }
    }
}

extension TodayCard {
    /// No plan yet: say how to get one (a fitness test with heart rate, then Create Training Plan).
    @ViewBuilder var unlock: some View {
        let hasThreshold = model.latestTest?.thresholdKmh != nil
        let row = compactLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 16))
        row {
            Image(systemName: hasThreshold ? "calendar.badge.plus" : "lock.fill").font(.title).foregroundStyle(hasThreshold ? .green : .pink)
            VStack(alignment: .leading, spacing: 4) {
                Text(hasThreshold ? "Your training plan is ready to build" : "Do the fitness test to unlock a training plan").font(.headline)
                Text(hasThreshold
                     ? "A 4 to 8 week plan of Norwegian 4×4s, 30/15s and easy sessions, with speeds set from your test."
                     : model.latestTest != nil
                        ? "Your last test had no threshold speed. Redo it wearing your heart-rate strap to get a 4 to 8 week plan with speeds set for you."
                        : "About half an hour with your heart-rate strap. It sets your zones and builds a 4 to 8 week plan of Norwegian 4×4s, 30/15s and easy sessions.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !compactLayout { Spacer() }
            if hasThreshold {
                Button { showSetup = true } label: { Label("Create Training Plan", systemImage: "calendar.badge.plus") }
                    .buttonStyle(.borderedProminent).tint(.green)
            } else {
                Button { showTest = true } label: { Label("Fitness Test", systemImage: "heart.text.square") }
                    .buttonStyle(.borderedProminent).tint(.pink)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }
}

private func dayText(_ d: Date) -> String { d.formatted(.dateTime.weekday(.wide).day().month()) }

/// Days a plan's session can be put on: today or later.
private var plannable: PartialRangeFrom<Date> { Calendar.current.startOfDay(for: Date())... }

/// Choose the plan's length and days, from the latest fitness test, and look through it before creating it.
struct PlanSetup: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var weeks = 6
    @State private var perWeek = 3
    @State private var start: Date
    @State private var previewing = false
    @State private var error: String?

    init(model: AppModel, isPresented: Binding<Bool>) {
        self.model = model
        _isPresented = isPresented
        _start = State(initialValue: TrainingPlan.suggestedStart(afterTest: model.latestTest?.date ?? .distantPast))
    }

    var body: some View {
        if previewing, let draft {
            preview(draft)
        } else {
            #if os(iOS)
            ScrollView { sheet }
            #else
            sheet
            #endif
        }
    }

    private var draft: TrainingPlan? { try? model.draftPlan(weeks: weeks, sessionsPerWeek: perWeek, start: start) }

    private func create() {
        do { try model.createPlan(weeks: weeks, sessionsPerWeek: perWeek, start: start); isPresented = false }
        catch { self.error = error.localizedDescription; previewing = false }
    }

    private var startPicker: some View { DatePicker("Start date", selection: $start, in: plannable, displayedComponents: .date) }

    /// Every week and session as they'd be with these choices. Nothing is saved until Create Plan.
    private func preview(_ plan: TrainingPlan) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Plan preview").font(.title.bold())
                    Text("\(plan.weeks) weeks, \(plan.sessions.count) sessions, from \(dayText(plan.start)) to \(dayText(plan.end())).")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    startPicker
                    PlanWeeks(plan: plan) { PlanSessionRow(plan: plan, session: $0, preview: true) { EmptyView() } }
                }
                .padding(24)
            }
            Divider()
            HStack {
                Button("Back") { previewing = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create Plan", action: create).buttonStyle(.borderedProminent).tint(.green).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(16)
        }
        #if os(macOS)
        .frame(width: 680, height: 720)
        #endif
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Training plan").font(.title.bold())
            if let t = model.latestTest, let th = t.thresholdKmh {
                Text("Built from your fitness test on \(t.date.formatted(date: .abbreviated, time: .omitted)): threshold speed \(String(format: "%.1f", th)) km/h" + (t.vo2max.map { String(format: ", VO2max %.0f", $0) } ?? "") + ". Each week has a Norwegian 4×4, an easy session and either 30/15s or threshold intervals. Sessions get longer week by week, week 4 is easier on plans of 6 weeks or more, and the last week ends with a retest.")
                    .fixedSize(horizontal: false, vertical: true)
                Stepper("Length: \(weeks) weeks", value: $weeks, in: TrainingPlan.weekRange)
                Picker("Sessions a week", selection: $perWeek) {
                    Text("3 a week").tag(3)
                    Text("4 a week (adds a long easy session)").tag(4)
                }
                #if os(macOS)
                .pickerStyle(.radioGroup)
                #endif
                startPicker
                if let draft {
                    Text(startNote(t.date) + "The last session is on \(dayText(draft.end())).")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                let p = TrainingPlan.paces(thresholdKmh: th, vo2max: t.vo2max, maxKmh: model.pad.topSpeedKmh)
                Text("Speeds").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    pace("Recovery", p.recoveryKmh, 2)
                    pace("Easy", p.easyKmh, 3)
                    pace("Threshold", p.thresholdKmh, 4)
                    pace("4×4", p.fourByFourKmh, 5)
                    pace("30/15s", p.thirtyKmh, 6)
                }
                if p.capped {
                    Label("Your hardest speeds are above the top speed of \(String(format: "%.1f", model.pad.topSpeedKmh)) km/h, so they're held there. Push the effort with good form; heart rate is what counts.", systemImage: "info.circle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if model.pad.hasHandle, max(p.fourByFourKmh, p.thirtyKmh) > 6 {
                    Label("Lift the handle for speeds over 6 km/h.", systemImage: "info.circle").font(.callout)
                }
                if model.plan != nil {
                    Label("This replaces your current plan and its progress.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if let error { Text(error).foregroundStyle(.red) }
            } else {
                Text("Do a fitness test with your heart-rate strap first. The plan's speeds come from its threshold speed.")
            }
            if model.latestTest?.thresholdKmh != nil {
                Button { previewing = true } label: {
                    Label("Preview Plan", systemImage: "calendar").frame(maxWidth: compactLayout ? .infinity : nil)
                }
                .buttonStyle(.bordered).controlSize(.large)
            }
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Create Plan", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.latestTest?.thresholdKmh == nil)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 560)
        #endif
    }

    /// Why the date starts where it does, or a caution when it's sooner than that.
    private func startNote(_ test: Date) -> String {
        let suggested = TrainingPlan.suggestedStart(afterTest: test)
        guard suggested > Calendar.current.startOfDay(for: Date()) else { return "" }
        return start < suggested
            ? "The first session is a hard one, and this is less than a full rest day after your test. "
            : "The first session is a hard one, so leave at least a rest day after your test. "
    }

    private func pace(_ name: String, _ v: Double, _ zone: Int) -> some View {
        VStack(alignment: .leading) {
            Text(name).font(.caption.bold())
            Text(String(format: "%.1f km/h", v)).font(.title3.monospacedDigit())
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Zones.colour(zone).opacity(0.35)))
    }
}

/// Moves the next session to another day, and the rest of the plan with it.
struct PlanReschedule: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var date: Date

    init(model: AppModel, isPresented: Binding<Bool>) {
        self.model = model
        _isPresented = isPresented
        // Where it is now, or the first sensible day if that has passed or is too soon after a test.
        let suggested = TrainingPlan.suggestedStart(afterTest: model.latestTest?.date ?? .distantPast)
        let now = model.plan.flatMap { p in p.next.map { p.date(of: $0) } } ?? suggested
        _date = State(initialValue: max(now, suggested))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Reschedule plan").font(.title.bold())
            if let plan = model.plan, let s = plan.next {
                let moved: TrainingPlan = { var p = plan; p.reschedule(nextTo: date); return p }()
                Text("Next is \(s.kind.title), planned for \(dayText(plan.date(of: s))).")
                    .fixedSize(horizontal: false, vertical: true)
                DatePicker("Move it to", selection: $date, in: plannable, displayedComponents: .date)
                Text("Every session after it moves by the same number of days. The plan would end on \(dayText(moved.end())). What you've done stays as it is.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Cancel") { isPresented = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Reschedule") { model.reschedulePlan(nextTo: date); isPresented = false }
                        .buttonStyle(.borderedProminent).tint(.green).keyboardShortcut(.defaultAction)
                        .disabled(moved == plan)
                }
                .controlSize(.large)
            } else {
                Text("There's nothing left to move.")
                Button("Close") { isPresented = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 460)
        #else
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.medium, .large])
        #endif
    }
}

/// Every week's heading and sessions, for the plan and its preview.
struct PlanWeeks<Row: View>: View {
    let plan: TrainingPlan
    @ViewBuilder let row: (TrainingPlan.Session) -> Row

    var body: some View {
        ForEach(1...plan.weeks, id: \.self) { w in
            Text("Week \(w)" + (w == plan.weeks ? " · taper and retest" : (w == 4 && plan.weeks >= 6 ? " · easier week" : ""))).font(.headline).padding(.top, 6)
            ForEach(plan.sessions.filter { $0.week == w }) { row($0) }
        }
    }
}

/// One session of the plan. The preview shows its shape, and nothing about progress.
struct PlanSessionRow<Trailing: View>: View {
    let plan: TrainingPlan
    let session: TrainingPlan.Session
    var preview = false
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        let s = session
        let c = plan.completion(s.id)
        let isNext = !preview && plan.next?.id == s.id
        return HStack(alignment: .top, spacing: 12) {
            if !preview {
                Image(systemName: c?.outcome.symbol ?? (isNext ? "arrow.right.circle.fill" : "circle"))
                    .foregroundStyle(c?.outcome.colour ?? (isNext ? .green : .secondary))
                    .font(.title3)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Label(s.kind.title, systemImage: s.kind.symbol).font(.headline).foregroundStyle(s.kind.colour)
                    Text(plan.date(of: s).formatted(.dateTime.weekday(.abbreviated).day().month())).foregroundStyle(.secondary)
                    Text(formatDuration(Double(s.workout.duration))).foregroundStyle(.secondary)
                }
                Text(s.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if preview, s.kind != .retest {
                    ProfileChart(workout: s.workout).frame(height: 36).clipShape(RoundedRectangle(cornerRadius: 4)).padding(.top, 4)
                }
                if let c, c.outcome != .skipped {
                    Text("\(c.outcome.title) \(c.date.formatted(date: .abbreviated, time: .omitted)) · \(formatDuration(c.activeSeconds))"
                         + (c.distanceM > 0 ? String(format: " · %.2f km", c.distanceM / 1000) : "")
                         + (c.averageHR.map { " · avg HR \($0)" } ?? ""))
                        .font(.caption).foregroundStyle(c.outcome.colour)
                }
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(isNext ? 0.10 : 0.04)))
    }
}

/// The whole plan: progress so far, then every week's sessions.
struct PlanView: View {
    @ObservedObject var model: AppModel
    var onClose: () -> Void
    var onNewPlan: () -> Void
    var onMove: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        if let plan = model.plan {
            ScrollView { content(plan).padding(24) }
                #if os(macOS)
                .frame(width: 680, height: 720)
                #endif
        }
    }

    @ViewBuilder private func content(_ plan: TrainingPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Training plan").font(.title.bold())
                Spacer()
                Button("Close") { onClose() }.keyboardShortcut(.cancelAction)
            }
            Text("\(plan.weeks) weeks from \(plan.start.formatted(date: .abbreviated, time: .omitted)), \(plan.sessionsPerWeek) sessions a week, from your test on \(plan.baselineTestDate.formatted(date: .abbreviated, time: .omitted)).")
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if !plan.isComplete { Button { onMove() } label: { Label("Reschedule", systemImage: "calendar") } }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Plan", systemImage: "trash") }
            }
            .buttonStyle(.bordered)
            ProgressView(value: plan.progress).tint(.green)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compactLayout ? 140 : 150), spacing: 12)], spacing: 12) {
                Tile(title: "Sessions done", value: "\(plan.doneCount)/\(plan.sessions.count)")
                Tile(title: "Time", value: formatDuration(plan.activeMinutes * 60))
                Tile(title: "Distance", value: String(format: "%.1f km", plan.distanceKm))
                Tile(title: "VO2max", value: vo2Text(plan))
                Tile(title: "Threshold km/h", value: thresholdText(plan))
            }
            PlanWeeks(plan: plan) { row(plan, $0) }
            Button("New Plan from Latest Test") { onNewPlan() }.padding(.top, 8)
        }
        .confirmationDialog("Delete the training plan and its progress?", isPresented: $confirmDelete) {
            Button("Delete Plan", role: .destructive) { model.deletePlan(); onClose() }
        }
    }

    /// The latest test after the plan started, against the plan's starting test.
    private func retest(_ plan: TrainingPlan) -> FitnessTest.Result? {
        model.latestTest.flatMap { $0.date > plan.created ? $0 : nil }
    }

    private func vo2Text(_ plan: TrainingPlan) -> String {
        let a = plan.baselineVO2max.map { String(format: "%.0f", $0) } ?? "–"
        guard let r = retest(plan) else { return a }
        return a + " → " + (r.vo2max.map { String(format: "%.0f", $0) } ?? "–")
    }

    private func thresholdText(_ plan: TrainingPlan) -> String {
        let a = String(format: "%.1f", plan.baselineThresholdKmh)
        guard let r = retest(plan) else { return a }
        return a + " → " + (r.thresholdKmh.map { String(format: "%.1f", $0) } ?? "–")
    }

    private func row(_ plan: TrainingPlan, _ s: TrainingPlan.Session) -> some View {
        let c = plan.completion(s.id)
        return PlanSessionRow(plan: plan, session: s) {
            Menu {
                if model.runner == nil {
                    Button(s.kind == .retest ? "Start Retest" : "Start") { onClose(); model.startPlanSession(s) }
                }
                if c?.outcome != .done { Button("Mark as Done") { model.markPlan(s.id, .done) } }
                if c == nil { Button("Skip") { model.markPlan(s.id, .skipped) } }
                if c != nil { Button("Clear") { model.markPlan(s.id, nil) } }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}
