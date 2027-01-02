import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The running workout on the Lock Screen (and StandBy, and the Watch's Smart Stack) and in the Dynamic Island:
/// step, target and actual speed, time left, heart rate, in the target's zone colour.
struct WorkoutLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            BannerView(attrs: context.attributes, s: context.state, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            let colour = ActivityZone.colour(s.zone)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label { Text(aim(s)) } icon: { Image(systemName: figure(s)) }
                            .font(.headline).foregroundStyle(colour)
                        Text(now(s)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        HeartRate(bpm: s.heartRate).font(.headline)
                        StepClock(s: s).font(.caption.monospacedDigit()).foregroundStyle(timeColour(s))
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(title(s)).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        HStack {
                            Text(statusLine(s, stale: context.isStale, device: context.attributes.device))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            WorkoutClock(s: s).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            PauseButton(s: s)
                        }
                        ProgressView(value: s.progress).tint(colour)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    Image(systemName: s.running ? figure(s) : "pause.fill")
                    Text(shortSpeed(s)).monospacedDigit()
                }
                .foregroundStyle(colour)
            } compactTrailing: {
                StepClock(s: s).monospacedDigit().frame(maxWidth: 44).foregroundStyle(colour)
            } minimal: {
                Image(systemName: s.running ? figure(s) : "pause.fill").foregroundStyle(colour)
            }
            .keylineTint(colour)
        }
        .ownWatchLayout()
    }
}

private extension WidgetConfiguration {
    /// Our own layout in the Watch's Smart Stack, instead of the Dynamic Island's two compact pieces.
    func ownWatchLayout() -> some WidgetConfiguration {
        if #available(iOS 18.0, *) { return supplementalActivityFamilies([.small]) } else { return self }
    }
}

/// The Lock Screen's layout, or the small one for the Watch's Smart Stack.
private struct BannerView: View {
    let attrs: WorkoutActivityAttributes
    let s: WorkoutActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        if #available(iOS 18.0, *) {
            BySize(attrs: attrs, s: s, stale: stale)
        } else {
            LockScreenView(attrs: attrs, s: s, stale: stale)
        }
    }

    @available(iOS 18.0, *)
    private struct BySize: View {
        let attrs: WorkoutActivityAttributes
        let s: WorkoutActivityAttributes.ContentState
        let stale: Bool
        @Environment(\.activityFamily) private var family

        var body: some View {
            if family == .small { SmartStackView(s: s, stale: stale, device: attrs.device) } else { LockScreenView(attrs: attrs, s: s, stale: stale) }
        }
    }
}

private struct SmartStackView: View {
    let s: WorkoutActivityAttributes.ContentState
    let stale: Bool
    let device: String

    var body: some View {
        let colour = ActivityZone.colour(s.zone)
        VStack(alignment: .leading, spacing: 2) {
            Text(title(s)).font(.caption.weight(.semibold)).foregroundStyle(colour).lineLimit(1)
            HStack(alignment: .firstTextBaseline) {
                if s.finished {
                    Text(String(format: "%.2f km", Double(s.distanceM) / 1000)).font(.title3.weight(.semibold))
                } else {
                    StepClock(s: s).font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit()).foregroundStyle(timeColour(s))
                    Spacer()
                    Text(aim(s)).font(.caption)
                }
            }
            HStack {
                Text(statusLine(s, stale: stale, device: device)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                HeartRate(bpm: s.heartRate)
            }
            .font(.caption2)
        }
        .padding(8)
        .foregroundStyle(.white)
    }
}

private struct LockScreenView: View {
    let attrs: WorkoutActivityAttributes
    let s: WorkoutActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        let colour = ActivityZone.colour(s.zone)
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3).fill(colour).frame(width: 6)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(attrs.workoutName).font(.headline).lineLimit(1)
                    Spacer()
                    HeartRate(bpm: s.heartRate).font(.headline)
                }
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title(s)).font(.subheadline.weight(.semibold)).foregroundStyle(colour).lineLimit(1)
                        Text(s.finished ? "\(String(format: "%.2f", Double(s.distanceM) / 1000)) km" : [s.outdoor == true && s.targetKmh == nil ? nil : aim(s), now(s)].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !s.finished {
                        StepClock(s: s).font(.system(size: 32, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(timeColour(s))
                            .multilineTextAlignment(.trailing)
                    }
                }
                ProgressView(value: s.progress).tint(colour)
                HStack {
                    Text(statusLine(s, stale: stale, device: attrs.device)).lineLimit(1)
                    Spacer()
                    if !s.finished { WorkoutClock(s: s).monospacedDigit() }
                    PauseButton(s: s)
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .foregroundStyle(.white)
    }
}

/// Pauses the workout, and the belt with it. Resuming is done in the app or on the Watch (see PauseBeltIntent).
private struct PauseButton: View {
    let s: WorkoutActivityAttributes.ContentState
    var body: some View {
        if s.running {
            Button(intent: PauseBeltIntent()) {
                Label("Pause", systemImage: "pause.fill").font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(.yellow)
        }
    }
}

/// Yellow like the time in the apps, orange while paused.
private func timeColour(_ s: WorkoutActivityAttributes.ContentState) -> Color { s.state == "paused" ? .orange : .yellow }

/// Time left in the step: counting down while the workout runs, held while paused.
private struct StepClock: View {
    let s: WorkoutActivityAttributes.ContentState
    var body: some View {
        if s.running, let since = s.since {
            Text(since, style: .timer)  // a free walk counts up
        } else if s.running, s.held != true, s.stepRemaining > 0 {
            Text(timerInterval: s.stepEnds.addingTimeInterval(-s.stepRemaining)...s.stepEnds, countsDown: true)
        } else {
            Text(clock(s.stepRemaining))
        }
    }
}

/// Time left in the whole workout.
private struct WorkoutClock: View {
    let s: WorkoutActivityAttributes.ContentState
    var body: some View {
        if s.since != nil {
            Text(String(format: "%.2f km", Double(s.distanceM) / 1000))
        } else if s.running, s.held != true, s.workoutRemaining > 0 {
            HStack(spacing: 2) {
                Text(timerInterval: s.workoutEnds.addingTimeInterval(-s.workoutRemaining)...s.workoutEnds, countsDown: true)
                Text("left")
            }
        } else {
            Text("\(clock(s.workoutRemaining)) left")
        }
    }
}

private struct HeartRate: View {
    let bpm: Int?
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "heart.fill").foregroundStyle(.red)
            Text(bpm.map(String.init) ?? "--").monospacedDigit()
        }
    }
}

private func title(_ s: WorkoutActivityAttributes.ContentState) -> String {
    if s.finished { return "Workout done" }
    return s.stepCount > 1 && s.stepNumber <= s.stepCount ? "\(s.stepNumber)/\(s.stepCount) · \(s.stepLabel)" : s.stepLabel
}

private func statusLine(_ s: WorkoutActivityAttributes.ContentState, stale: Bool, device: String) -> String {
    switch s.state {
    case "done": return s.message.isEmpty ? "Saved" : s.message
    case "paused": return "Paused" + (s.message.isEmpty ? "" : " · \(s.message)")
    case "starting": return s.outdoor == true ? "Starting…" : "Belt starting…"
    case "finishing": return s.outdoor == true ? "Saving…" : "Stopping the belt…"
    case "error": return s.message.isEmpty ? "Lost the pad" : s.message
    default: break
    }
    if stale { return "Open Walking Pad to update (running on \(device))" }
    if let n = s.next { return "Next \(n)" }
    return s.stepCount == 1 ? "On \(device)" : "Last step · on \(device)"
}

/// The speed to aim for, "9.0 km/h", or outside the pace, "6:40 /km".
private func aim(_ s: WorkoutActivityAttributes.ContentState) -> String { speed(s.targetKmh, s) }
private func now(_ s: WorkoutActivityAttributes.ContentState) -> String {
    "now \(speed(s.speedKmh, s))" + (s.hint.map { " · \($0)" } ?? "")
}
private func speed(_ kmh: Double?, _ s: WorkoutActivityAttributes.ContentState) -> String {
    guard let kmh else { return "--" }
    return s.outdoor == true ? "\(pace(kmh)) /km" : String(format: "%.1f km/h", kmh)
}
/// For the small Dynamic Island. A free run has no target, so it shows the pace now.
private func shortSpeed(_ s: WorkoutActivityAttributes.ContentState) -> String {
    if s.outdoor == true { return pace(s.targetKmh ?? s.speedKmh) }
    return s.targetKmh.map { String(format: "%.1f", $0) } ?? "--"
}
/// As `Pace.text` in PadKit, which the extension does without.
private func pace(_ kmh: Double) -> String { kmh >= 0.95 ? clock(3600 / kmh) : "–:––" }
private func figure(_ s: WorkoutActivityAttributes.ContentState) -> String { s.outdoor == true ? "figure.run" : "figure.walk" }

private func clock(_ seconds: Double) -> String {
    let t = max(0, Int(seconds.rounded()))
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}
