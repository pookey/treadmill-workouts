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

    /// Five rounds of the video test on one day, and the photo check-ins that go with them.
    static func rounds(_ checkIns: [BodyCheckIn], profile: BodyProfile) -> [BodyTurnRound] {
        checkIns.enumerated().flatMap { i, c -> [BodyTurnRound] in
            guard let r = c.result else { return [] }
            let sizes = r.sizes.mapValues { $0.cm + [0.4, -0.3, 0.1, -0.5, 0.3, 0][i % 6] }
            return BodyTurn.Arms.allCases.map { arms in BodyTurnRound(date: Date().addingTimeInterval(-Double(i) * 300 + (arms == .out ? 0 : 60)), arms: arms, profile: profile, checkIn: c.id,
                                 result: i == 3 ? nil : .init(sizes: sizes, asPhotos: sizes, frames: 88),
                                 problem: i == 3 ? "It didn't see you turn all the way round." : nil) }
        }
    }
}
#endif
