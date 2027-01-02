import Foundation

/// Body tracking: a check-in is a few front and side photos, turned into outlines and then into measurements.
/// Everything here works on outlines only, so it can be tested without a camera.

/// Where a measurement is taken, in the order of a measurement sheet. Left and right are the person's own.
public enum BodyPart: String, Codable, CodingKeyRepresentable, CaseIterable, Identifiable, Sendable {
    /// By tape only: too uncertain from an outline.
    case neck, shoulders
    case chest
    /// The average of left and right where both can be seen.
    case upperArm
    case upperArmRight, upperArmLeft, forearmRight, forearmLeft
    case waist, highHips, hips
    case thigh, thighRight, thighLeft
    case calf, calfRight, calfLeft

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .neck: "Neck"
        case .shoulders: "Shoulders"
        case .chest: "Chest"
        case .upperArm: "Upper arm"
        case .upperArmRight: "Right upper arm"
        case .upperArmLeft: "Left upper arm"
        case .forearmRight: "Right forearm"
        case .forearmLeft: "Left forearm"
        case .waist: "Waist"
        case .highHips: "Hips, top"
        case .hips: "Hips, bottom"
        case .thigh: "Thigh"
        case .thighRight: "Right thigh"
        case .thighLeft: "Left thigh"
        case .calf: "Calf"
        case .calfRight: "Right calf"
        case .calfLeft: "Left calf"
        }
    }

    /// The left and right of an average.
    public var sides: [BodyPart] {
        switch self {
        case .upperArm: [.upperArmRight, .upperArmLeft]
        case .thigh: [.thighRight, .thighLeft]
        case .calf: [.calfRight, .calfLeft]
        default: []
        }
    }
    /// What the app measured before it told left from right.
    static let original: [BodyPart] = [.upperArm, .chest, .waist, .hips, .thigh, .calf]

    /// The parts to list out of the ones there are: an average only where its two sides aren't both there.
    public static func listed(where has: (BodyPart) -> Bool) -> [BodyPart] {
        allCases.filter { p in has(p) && (p.sides.isEmpty || !p.sides.allSatisfy(has)) }
    }
}

public enum BodyView: String, Codable, CaseIterable, Sendable { case front, side }

public enum BodySex: String, Codable, CaseIterable, Sendable { case male, female }

/// What the measurements are scaled and estimated by.
public struct BodyProfile: Codable, Equatable, Sendable {
    public var heightCm: Double
    public var sex: BodySex
    public var age: Int?
    public var weightKg: Double?
    public init(heightCm: Double, sex: BodySex, age: Int? = nil, weightKg: Double? = nil) {
        self.heightCm = heightCm; self.sex = sex; self.age = age; self.weightKg = weightKg
    }
}

/// Which pixels of a photo are the person: row by row from the top left, true = person.
public struct BodyMask: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [Bool]
    /// Nil unless there are exactly width × height pixels.
    public init?(width: Int, height: Int, pixels: [Bool]) {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        self.width = width; self.height = height; self.pixels = pixels
    }
}

/// Joints seen in a photo, in mask pixels (origin top left). Left and right are the person's own.
public enum BodyJoint: String, CaseIterable, Sendable {
    case neck, leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle
    case leftEar, rightEar
}
public struct BodyPoint: Codable, Equatable, Sendable {
    public var x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// One photo, boiled down to the outline of the person and the joints that were found.
public struct BodyFrame: Equatable, Sendable {
    public var view: BodyView
    public var mask: BodyMask
    public var joints: [BodyJoint: BodyPoint]
    public init(view: BodyView, mask: BodyMask, joints: [BodyJoint: BodyPoint] = [:]) {
        self.view = view; self.mask = mask; self.joints = joints
    }
}

/// The outline kept for comparing check-ins: closed rings around the body, scaled so the person is 1 tall,
/// with the feet at y = 0, the crown at y = 1 and x = 0 at the middle of the hips. Small enough to keep for ever.
public struct BodyOutline: Codable, Equatable, Sendable {
    public var rings: [[BodyPoint]]
    public init(rings: [[BodyPoint]]) { self.rings = rings }
}

/// A figure with how far it can be off.
public struct BodyRange: Codable, Equatable, Sendable {
    public var value: Double, low: Double, high: Double
    public init(value: Double, low: Double, high: Double) { self.value = value; self.low = low; self.high = high }
}

/// One size around the body, in cm: the average of the shots that agree, and how much the shots differed.
public struct BodySize: Codable, Equatable, Sendable {
    public var cm: Double
    /// Standard deviation between the shots. Nil with a single shot.
    public var spread: Double?
    public var shots: Int
    public init(cm: Double, spread: Double? = nil, shots: Int = 1) { self.cm = cm; self.spread = spread; self.shots = shots }
}

/// What a set of photos adds up to.
public struct BodyResult: Codable, Equatable, Sendable {
    public var sizes: [BodyPart: BodySize]
    /// Percent.
    public var bodyFat: BodyRange?
    public var front: BodyOutline?
    public var side: BodyOutline?
    /// Which way of measuring it came from. Missing in check-ins from before there was a second one.
    public var method: Int?
    /// 2: outlines checked for holes and arms, levels set by the joints, shots that disagree dropped.
    public static let currentMethod = 2
    /// Sizes measured another way differ for that reason alone, so they're never compared with new ones.
    public var isComparable: Bool { method == Self.currentMethod }

    public init(sizes: [BodyPart: BodySize], bodyFat: BodyRange? = nil, front: BodyOutline? = nil, side: BodyOutline? = nil, method: Int? = currentMethod) {
        self.sizes = sizes; self.bodyFat = bodyFat; self.front = front; self.side = side; self.method = method
    }
}

/// One check-in, as it's kept. Tape measurements can be added to one, or make up one on their own.
public struct BodyCheckIn: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var profile: BodyProfile
    /// From the photos. Nil for a check-in with only tape measurements.
    public var result: BodyResult?
    /// Measured by hand, in cm.
    public var tape: [BodyPart: Double]
    public init(id: UUID = UUID(), date: Date = Date(), profile: BodyProfile, result: BodyResult? = nil, tape: [BodyPart: Double] = [:]) {
        self.id = id; self.date = date; self.profile = profile; self.result = result; self.tape = tape
    }
}
