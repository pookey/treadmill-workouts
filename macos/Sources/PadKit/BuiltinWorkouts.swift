import Foundation

/// Starter workouts, copied into the workouts folder on first launch.
public enum BuiltinWorkouts {
    public static let files: [(name: String, text: String)] = [
        ("30-15s.txt", """
        name: 30-15s
        # 30 seconds hard, 15 seconds easy. Speeds are % of your threshold speed (from the fitness test or Settings).
        5m 45-70% Warm up
        2x
          10x
            30s 118% Hard
            15s 60% Easy
          3m 55% Recover
        4m 60-40% Cool down
        """),
        ("norwegian-4x4.txt", """
        name: Norwegian 4x4
        # 4 x 4 minutes hard with 3 minutes easy between. Speeds are % of your threshold speed.
        10m 45-75% Warm up
        4x
          4m 106% Hard
          3m 55% Easy
        5m 60-40% Cool down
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

    /// The starter files as first shipped, with fixed speeds. A copy nobody has edited is replaced by the
    /// version above, which goes by your threshold.
    public static let outdated: [(name: String, text: String)] = [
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
    ]
}
