import Foundation

/// Starter workouts, copied into the workouts folder on first launch.
public enum BuiltinWorkouts {
    public static let files: [(name: String, text: String)] = [
        ("30-15s.txt", """
        name: 30-15s
        # 30 seconds hard, 15 seconds easy. Speeds in km/h.
        5m 3.0-5.0 Warm up
        2x
          10x
            30s 6.0 Hard
            15s 3.5 Easy
          3m 3.5 Recover
        4m 4.0-2.5 Cool down
        """),
        ("norwegian-4x4.txt", """
        name: Norwegian 4x4
        # 4 x 4 minutes hard with 3 minutes easy between. Lift the handle for speeds over 6 km/h.
        10m 3.5-6.0 Warm up
        4x
          4m 8.0 Hard
          3m 4.0 Easy
        5m 4.0-3.0 Cool down
        """),
        ("quick-test.txt", """
        name: Quick test
        # One-minute hardware test: three speed changes and a ramp.
        15s 2.0
        15s 3.0
        15s 2.0-4.0 Ramp
        15s 1.5
        """),
    ]
}
