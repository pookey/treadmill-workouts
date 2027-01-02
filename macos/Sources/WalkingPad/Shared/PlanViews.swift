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
                        HStack(spacing: 10) {
                            Button { model.startPlanSession(s) } label: {
                                Label(s.kind == .retest ? "Start Retest" : "Start", systemImage: "play.fill").frame(maxWidth: compactLayout ? .infinity : nil)
                            }
                            .buttonStyle(.borderedProminent).tint(.green)
                            if model.canRunOutside, s.kind != .retest {
                                Button { model.startOutside(s.workout) } label: {
                                    Label("Run Outside", systemImage: "figure.run").frame(maxWidth: compactLayout ? .infinity : nil)
                                }
                                .buttonStyle(.bordered).tint(.green)
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.8)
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

private extension View {
    /// A small title in the bar, between the sheet's Cancel and its main button.
    func inlineTitle(_ title: String) -> some View {
        #if os(iOS)
        navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        #else
        navigationTitle(title)
        #endif
    }

    /// The Mac right-aligns a form section's footer unless told otherwise.
    func footerAligned() -> some View {
        multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Choose the plan's length and days, from the latest fitness test, and look through it before creating it.
/// Laid out as Apple's guidelines ask of a sheet: Cancel leads, the one prominent button trails, and the preview is a second page.
struct PlanSetup: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var weeks = 6
    @State private var perWeek = 3
    @State private var start: Date
    @State private var confirmReplace = false
    @State private var error: String?

    init(model: AppModel, isPresented: Binding<Bool>) {
        self.model = model
        _isPresented = isPresented
        _start = State(initialValue: TrainingPlan.suggestedStart(afterTest: model.latestTest?.date ?? .distantPast))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let t = model.latestTest, let th = t.thresholdKmh {
                    form(t, th)
                } else {
                    ContentUnavailableView("Fitness Test Needed", systemImage: "heart.text.square",
                                           description: Text("Do a fitness test with your heart-rate strap first. The plan's speeds come from its threshold speed."))
                }
            }
            .inlineTitle("New Plan")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { isPresented = false } }
                if model.latestTest?.thresholdKmh != nil { createItem }
            }
        }
        #if os(macOS)
        .frame(width: 560, height: 680)
        #endif
    }

    private var draft: TrainingPlan? { try? model.draftPlan(weeks: weeks, sessionsPerWeek: perWeek, start: start) }

    private var createItem: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Create") {
                // One tap in the corner shouldn't throw away weeks of progress.
                if model.plan?.completions.isEmpty == false { confirmReplace = true } else { create() }
            }
            .buttonStyle(.borderedProminent).tint(.green)
            .confirmationDialog("Replace your current plan and its progress?", isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("Replace Plan", role: .destructive, action: create)
            }
        }
    }

    private func create() {
        do { try model.createPlan(weeks: weeks, sessionsPerWeek: perWeek, start: start); isPresented = false }
        catch { self.error = error.localizedDescription }
    }

    private func form(_ t: FitnessTest.Result, _ th: Double) -> some View {
        let p = TrainingPlan.paces(thresholdKmh: th, vo2max: t.vo2max, maxKmh: model.pad.topSpeedKmh)
        return Form {
            if let error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
            if model.plan != nil {
                Section { Label("This replaces your current plan and its progress.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            Section {
                DatePicker("Start Date", selection: $start, in: plannable, displayedComponents: .date)
                if let draft { LabeledContent("Last Session", value: dayText(draft.end())) }
            } footer: {
                if let note = startNote(t.date) { Text(note).footerAligned() }
            }
            Section {
                Stepper(value: $weeks, in: TrainingPlan.weekRange) { LabeledContent("Length", value: "\(weeks) weeks") }
                Picker("Sessions a Week", selection: $perWeek) {
                    ForEach(Array(TrainingPlan.sessionsPerWeekRange), id: \.self) { Text("\($0)").tag($0) }
                }
            } footer: {
                Text("Each week has a Norwegian 4×4, an easy session, and 30/15s or threshold intervals. A fourth session is a long easy one. The last week ends with a retest.").footerAligned()
            }
            if let draft {
                Section { NavigationLink { preview(draft) } label: { Label("Preview Plan", systemImage: "calendar") } }
            }
            Section {
                pace("Recovery", p.recoveryKmh, 2)
                pace("Easy", p.easyKmh, 3)
                pace("Threshold", p.thresholdKmh, 4)
                pace("Norwegian 4×4", p.fourByFourKmh, 5)
                pace("30/15s", p.thirtyKmh, 6)
            } header: {
                Text("Speeds")
            } footer: {
                Text("From your fitness test on \(t.date.formatted(date: .abbreviated, time: .omitted))."
                     + (p.capped ? " Your hardest speeds are held at your top speed of \(String(format: "%.1f", model.pad.topSpeedKmh)) km/h." : "")
                     + (model.pad.hasHandle && max(p.fourByFourKmh, p.thirtyKmh) > 6 ? " Lift the handle for speeds over 6 km/h." : ""))
                .footerAligned()
            }
        }
        .formStyle(.grouped)
    }

    /// Every week and session as they'd be with these choices. Nothing is saved until Create.
    private func preview(_ plan: TrainingPlan) -> some View {
        Form {
            Section {
                DatePicker("Start Date", selection: $start, in: plannable, displayedComponents: .date)
                LabeledContent("Last Session", value: dayText(plan.end()))
                LabeledContent("Sessions", value: "\(plan.sessions.count) over \(plan.weeks) weeks")
            }
            ForEach(1...plan.weeks, id: \.self) { w in
                Section(plan.weekTitle(w)) {
                    ForEach(plan.sessions.filter { $0.week == w }) { PlanSessionRow(plan: plan, session: $0, preview: true) { EmptyView() } }
                }
            }
        }
        .formStyle(.grouped)
        .inlineTitle("Preview")
        .toolbar { createItem }
    }

    /// Why the date starts where it does, or a caution when it's sooner than that. Nil when the test was days ago.
    private func startNote(_ test: Date) -> String? {
        let suggested = TrainingPlan.suggestedStart(afterTest: test)
        guard suggested > Calendar.current.startOfDay(for: Date()) else { return nil }
        return start < suggested
            ? "The first session is a hard one, and this is less than a full rest day after your test."
            : "The first session is a hard one, so leave at least a rest day after your test."
    }

    private func pace(_ name: String, _ v: Double, _ zone: Int) -> some View {
        LabeledContent {
            Text(String(format: "%.1f km/h", v)).monospacedDigit()
        } label: {
            Label { Text(name) } icon: { Image(systemName: "circle.fill").imageScale(.small).foregroundStyle(Zones.colour(zone)) }
        }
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

    private var moved: TrainingPlan? {
        var p = model.plan
        p?.reschedule(nextTo: date)
        return p
    }

    var body: some View {
        NavigationStack {
            Form {
                if let plan = model.plan, let s = plan.next, let moved {
                    Section {
                        LabeledContent("Next Session", value: s.kind.title)
                        LabeledContent("Planned For", value: dayText(plan.date(of: s)))
                        DatePicker("Move To", selection: $date, in: plannable, displayedComponents: .date)
                        LabeledContent("Last Session", value: dayText(moved.end()))
                    } footer: {
                        Text("Every session after it moves by the same number of days. What you've done stays as it is.").footerAligned()
                    }
                } else {
                    Text("There's nothing left to move.")
                }
            }
            .formStyle(.grouped)
            .inlineTitle("Reschedule")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { isPresented = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.reschedulePlan(nextTo: date); isPresented = false }
                        .buttonStyle(.borderedProminent).tint(.green)
                        .disabled(moved == model.plan)
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 320)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

private extension TrainingPlan {
    func weekTitle(_ w: Int) -> String {
        "Week \(w)" + (w == weeks ? " · taper and retest" : (w == 4 && weeks >= 6 ? " · easier week" : ""))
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
                Label(s.kind.title, systemImage: s.kind.symbol).font(.headline).foregroundStyle(s.kind.colour)
                Text("\(plan.date(of: s).formatted(.dateTime.weekday(.abbreviated).day().month())) · \(formatDuration(Double(s.workout.duration)))")
                    .font(.subheadline)
                Text(s.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if c == nil, plan.usesZoneMatcher(s.kind) {
                    Label("Zone matcher on", systemImage: "heart.fill").font(.caption).foregroundStyle(.secondary)
                }
                if c == nil, plan.usesZoneGoal(s.kind) {
                    Label("Ends by time in zone 2", systemImage: "timer").font(.caption).foregroundStyle(.secondary)
                }
                if preview, s.kind != .retest {
                    ProfileChart(workout: s.workout).frame(height: 36).clipShape(RoundedRectangle(cornerRadius: 4)).padding(.top, 4)
                }
                if let c, c.outcome != .skipped {
                    Text(doneText(c))
                        .font(.caption).foregroundStyle(c.outcome.colour)
                }
            }
            Spacer(minLength: 0)
            trailing()
        }
        // The preview's rows sit in a form, which draws its own.
        .padding(preview ? 0 : 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(preview ? 0 : isNext ? 0.10 : 0.04)))
    }

    private func doneText(_ c: TrainingPlan.Completion) -> String {
        var parts = ["\(c.outcome.title) \(c.date.formatted(date: .abbreviated, time: .omitted))", formatDuration(c.activeSeconds)]
        if c.distanceM > 0 { parts.append(String(format: "%.2f km", c.distanceM / 1000)) }
        if let hr = c.averageHR { parts.append("avg HR \(hr)") }
        if let z = c.zoneSeconds { parts.append("\(formatDuration(z)) in zone \(c.zone ?? 2)") }
        return parts.joined(separator: " · ")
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
            matcher(plan)
            zoneGoals(plan)
            ForEach(1...plan.weeks, id: \.self) { w in
                Text(plan.weekTitle(w)).font(.headline).padding(.top, 6)
                ForEach(plan.sessions.filter { $0.week == w }) { row(plan, $0) }
            }
            Button("New Plan from Latest Test") { onNewPlan() }.padding(.top, 8)
        }
        .confirmationDialog("Delete the training plan and its progress?", isPresented: $confirmDelete) {
            Button("Delete Plan", role: .destructive) { model.deletePlan(); onClose() }
        }
    }

    /// Which types of session start with the zone matcher on.
    private func matcher(_ plan: TrainingPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Zone Matcher", systemImage: "heart.fill").font(.headline)
            Text("Adjusts the belt to keep your heart rate in the right zone. You can also turn it on or off for a single workout before you start.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(TrainingPlan.Kind.matchable.filter { k in plan.sessions.contains { $0.kind == k } }, id: \.self) { k in
                Toggle(isOn: Binding(get: { plan.usesZoneMatcher(k) }, set: { model.setPlanMatcher(k, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(k.title)
                        Text(k == .threshold ? "Only slows down, if you go over zone 4" : "Keeps you in zone 2")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).tint(.green)
            }
            Text("4×4s and 30/15s always keep to their set speeds. Heart rate lags too far behind to steer reps that short.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
    }

    /// Which types of session start as time in zone.
    private func zoneGoals(_ plan: TrainingPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Session Length", systemImage: "timer").font(.headline)
            Text("Time in Zone ends the main part once you've had enough time in zone 2, so getting there doesn't use it up. You can also choose for a single workout before you start.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(TrainingPlan.Kind.allCases.filter { k in k.suitsZoneGoal && plan.sessions.contains { $0.kind == k } }, id: \.self) { k in
                HStack {
                    Text(k.title)
                    Spacer(minLength: 8)
                    Picker(k.title, selection: Binding(get: { plan.usesZoneGoal(k) }, set: { model.setPlanZoneGoal(k, $0) })) {
                        Text("Fixed Time").tag(false)
                        Text("Time in Zone").tag(true)
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
            }
            if model.canRunOutside {
                Text("Outside, sessions always go by fixed time.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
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
                    if model.canRunOutside, s.kind != .retest {
                        Button { onClose(); model.startOutside(s.workout) } label: { Label("Run Outside", systemImage: "figure.run") }
                    }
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
