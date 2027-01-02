import ActivityKit
import Foundation
import PadKit

/// Shows the workout that's running, on this iPhone or on the Mac, as a Live Activity on the Lock Screen
/// and in the Dynamic Island. Fed by AppModel.onLiveStatus about once a second.
///
/// A workout run on this iPhone keeps it up to date in the background (the app stays awake for the pad's
/// Bluetooth, or for its location updates outside). One run on the Mac only updates while this app is awake, because the network link sleeps
/// with it; after 30 s without news while running, the activity shows itself as out of date.
@MainActor
final class LiveActivityController {
    static let shared = LiveActivityController()

    private var activity: Activity<WorkoutActivityAttributes>?
    private var last: WorkoutActivityAttributes.ContentState?
    private var lastPush = Date.distantPast

    private init() {
        // Left over from a run that ended while the app was killed.
        for a in Activity<WorkoutActivityAttributes>.activities {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func update(_ status: LiveStatus?) {
        guard let s = status else { return end() }
        guard s.state != "ready" else { return }
        let content = Self.content(s)
        if activity?.attributes.sessionID != s.sessionID { end() }  // a different workout
        if activity == nil {
            // Activities can only be started while the app is in front, which it is when a workout starts.
            guard !content.finished, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let attrs = WorkoutActivityAttributes(sessionID: s.sessionID, workoutName: s.workout.name,
                                                  device: s.device, isTest: s.isTest)
            activity = try? Activity.request(attributes: attrs, content: Self.wrap(content), pushType: nil)
            last = content
            lastPush = Date()
            return
        }
        guard let a = activity else { return }
        if content.finished {
            activity = nil
            last = nil
            Task { await a.end(Self.wrap(content), dismissalPolicy: .after(Date().addingTimeInterval(10 * 60))) }
            return
        }
        guard shouldPush(content) else { return }
        last = content
        lastPush = Date()
        Task { await a.update(Self.wrap(content)) }
    }

    /// No workout any more: take it off the Lock Screen (a finished one stays a while; see update).
    private func end() {
        guard let a = activity else { return }
        activity = nil
        last = nil
        Task { await a.end(nil, dismissalPolicy: .immediate) }
    }

    /// The views count the clocks down by themselves, so only push real changes, and at most every
    /// 3 s for the speed and heart rate.
    private func shouldPush(_ c: WorkoutActivityAttributes.ContentState) -> Bool {
        guard let l = last else { return true }
        if c.state != l.state || c.stepNumber != l.stepNumber || c.targetKmh != l.targetKmh || c.zone != l.zone || c.hint != l.hint || c.held != l.held { return true }
        // The clock drifted from what the views are counting to (a skip, a stall, a slow belt start).
        if c.running, c.held != true, abs((c.since ?? c.stepEnds).timeIntervalSince(l.since ?? l.stepEnds)) > 2 { return true }
        // Keep it fresh before it would show as out of date.
        if Date().timeIntervalSince(lastPush) > 20 { return true }
        guard Date().timeIntervalSince(lastPush) >= 3 else { return false }
        return c.heartRate != l.heartRate || abs(c.speedKmh - l.speedKmh) >= 0.1 || c.distanceM / 10 != l.distanceM / 10
    }

    /// While running, updates come every second or so: none for 30 s means the link to the running device
    /// is asleep (a Mac workout with this app in the background), and the views say so. Paused, nothing changes.
    private static func wrap(_ c: WorkoutActivityAttributes.ContentState) -> ActivityContent<WorkoutActivityAttributes.ContentState> {
        ActivityContent(state: c, staleDate: c.running ? Date().addingTimeInterval(30) : nil)
    }

    static func content(_ s: LiveStatus) -> WorkoutActivityAttributes.ContentState {
        let w = s.workout
        let i = w.locate(s.clock).0
        let step = i < w.steps.count ? w.steps[i] : nil
        // A free walk without a time goal has no end to count down to: show the time so far.
        var openEnded = false
        if let free = w.free, case .seconds = free {} else if w.free != nil { openEnded = true }
        let stepLeft = openEnded ? s.clock : s.stepLeft
        let total = Double(w.duration)
        let left = max(0, total - s.clock)
        let target = s.target
        var progress = total > 0 ? min(1, s.clock / total) : 0
        if case let .metres(m)? = w.free { progress = min(1, Double(s.distanceM) / Double(max(m, 1))) }
        let now = Date()
        return .init(
            state: s.state, message: s.warning ?? s.message,
            stepNumber: i + 1, stepCount: w.steps.count,
            stepLabel: step.map { $0.label.isEmpty ? "Step \(i + 1)" : $0.label } ?? "Finished",
            targetKmh: target, speedKmh: s.speedKmh,
            stepRemaining: stepLeft, workoutRemaining: left,
            stepEnds: now.addingTimeInterval(stepLeft), workoutEnds: now.addingTimeInterval(left),
            progress: progress,
            heartRate: s.heartRate,
            zone: target.map { w.zone(at: s.clock, kmh: $0) } ?? 1,
            next: i + 1 < w.steps.count ? (s.outdoor == true ? w.steps[i + 1].paceSummary(s.speedScale ?? 1) : w.steps[i + 1].summary) : nil,
            distanceM: s.distanceM,
            since: openEnded && s.state == "running" ? now.addingTimeInterval(-s.clock) : nil,
            outdoor: s.outdoor, hint: s.paceHint.flatMap { $0 == .onPace ? nil : $0.words },
            held: s.waitingForZone ? true : nil)
    }
}
