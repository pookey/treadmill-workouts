#if targetEnvironment(simulator)
import Foundation
import PadKit

/// Made-up check-ins for screenshots, measured from drawn bodies. Only with WALKINGPAD_BODY_DEMO set in the Simulator.
enum BodyDemo {
    static func checkIns(now: Date = Date()) -> [BodyCheckIn] {
        let days = [84.0, 70, 56, 35, 14, 0], kg = [82.0, 81.8, 81.9, 81.5, 81.6, 81.4]
        return days.indices.compactMap { i in
            let t = 1 - days[i] / 84
            let profile = BodyProfile(heightCm: 180, sex: .male, age: 40, weightKg: kg[i])
            let sizes: [BodyPart: Double] = [.upperArm: 32 + 2.6 * t, .chest: 99 + 2 * t, .waist: 88 - 0.6 * t,
                                             .hips: 100, .thigh: 55 + 3 * t, .calf: 37 + 0.4 * t]
            let frames = (0..<3).flatMap { shot in
                BodyView.allCases.map { BodySimulator.frame(view: $0, profile: profile, sizes: sizes, jitter: UInt64(i * 10 + shot + 1)) }
            }
            guard let result = BodyMeasurer.measure(frames, profile: profile) else { return nil }
            let tape: [BodyPart: Double] = i == 0 ? [.upperArm: 32.5, .thigh: 55.5] : i == 5 ? [.upperArm: 34.6, .thigh: 57.9] : [:]
            return BodyCheckIn(date: now.addingTimeInterval(-days[i] * 86400), profile: profile, result: result, tape: tape)
        }
    }
}
#endif
