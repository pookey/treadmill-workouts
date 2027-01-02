import ActivityKit
import SwiftUI

/// The Live Activity for a running workout, on the pad or outside (Lock Screen and Dynamic Island).
///
/// Compiled into both the iPhone app, which starts and updates it, and the widget extension, which draws
/// it. It holds plain values only, so the extension doesn't need PadKit.
struct WorkoutActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// WorkoutRunner.State raw value: starting, running, paused, finishing, done, error.
        var state: String
        var message: String = ""
        /// 1-based; stepCount + 1 once the workout is past its last step.
        var stepNumber: Int
        var stepCount: Int
        var stepLabel: String
        var targetKmh: Double?
        var speedKmh: Double
        /// Seconds left in this step and in the workout (moving time, so they stop while paused).
        var stepRemaining: Double
        var workoutRemaining: Double
        /// When this step and the workout end if the belt keeps going; the views count down to these
        /// between updates. Only meaningful while running.
        var stepEnds: Date
        var workoutEnds: Date
        /// 0...1 of the workout's time done.
        var progress: Double
        var heartRate: Int?
        /// Zone 1–6 of the target speed (grey, blue, green, yellow, orange, red).
        var zone: Int
        /// e.g. "1:00 @ 6.0 km/h Fast", nil on the last step.
        var next: String?
        var distanceM: Int
        /// A free walk with no time goal: count up from here instead of down to `stepEnds`.
        var since: Date?
        /// Run outside: speeds are shown as pace, and there's no belt.
        var outdoor: Bool?
        /// Outside, "Speed up" or "Ease off".
        var hint: String?

        /// A time-in-zone goal with your heart rate outside the zone: the time left waits.
        var held: Bool?

        var running: Bool { state == "running" }
        var finished: Bool { state == "done" }
    }

    var sessionID: UUID
    var workoutName: String
    /// The device running the workout and the pad: "iPhone", or the Mac's name.
    var device: String
    var isTest: Bool
}

/// The app's zone colours (Zones in the shared code), repeated here for the widget extension.
enum ActivityZone {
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
