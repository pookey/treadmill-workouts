import Foundation

/// What's wrong with a photo, said so it can be put right.
public enum BodyShotProblem: Equatable, Sendable {
    case nobody, tooClose, tooFar, cutOff, armsIn, notFacing, notSideways, tilted, broken
    public var spoken: String {
        switch self {
        case .nobody: "I can't see you. Step in front of the camera."
        case .tooClose: "Step back a little."
        case .tooFar: "Come a little closer."
        case .cutOff: "Move so your head, hands and feet are all in the picture."
        case .armsIn: "Hold your arms further out, so there's a gap all the way down to your hands."
        case .notFacing: "Turn to face the camera."
        case .notSideways: "Turn sideways to the camera."
        case .tilted: "Stand up straight, and check the phone isn't leaning."
        case .broken: "I can't make out all of you. Try more even light, or a plainer background."
        }
    }
}

public enum BodyShotCheck {
    /// The first thing to put right, or nil when the photo can be measured.
    public static func problem(in frame: BodyFrame) -> BodyShotProblem? {
        guard let s = BodyShape(frame.mask), s.pixels * 100 > frame.mask.width * frame.mask.height else { return .nobody }
        let atTop = s.top == 0, atBottom = s.top + s.height >= s.maskHeight
        let share = Double(s.height) / Double(s.maskHeight)
        if atTop && atBottom || share > 0.97 { return .tooClose }
        if atTop || atBottom || s.left == 0 || s.right >= s.maskWidth { return .cutOff }
        if share < 0.5 || s.height < 150 { return .tooFar }

        let h = Double(s.height), j = frame.joints
        if !matches(s, j) { return .broken }
        let arms = s.arms(centre: s.centre)
        let shoulders = j[.leftShoulder].flatMap { l in j[.rightShoulder].map { (l, $0) } }
        let across = shoulders.map { abs($0.0.x - $0.1.x) / h }
        switch frame.view {
        case .front:
            // Facing the camera, the shoulder joints are about a fifth of your height apart.
            if let across, across < 0.13 { return .notFacing }
            if let (l, r) = shoulders, abs(l.y - r.y) > 0.12 * abs(l.x - r.x) { return .tilted }
            if arms.count < 2 { return Double(s.right - s.left) < 0.2 * h ? .notFacing : .armsIn }
            if touching(s, arms, j) { return .armsIn }
        case .side:
            if let across, across > 0.12 { return .notSideways }
            if across == nil, arms.count == 2 { return .notSideways }
        }
        // Leaning: the neck well to one side of the hips.
        if frame.view == .front, let neck = j[.neck], let l = j[.leftHip], let r = j[.rightHip] {
            let up = (l.y + r.y) / 2 - neck.y
            if up > 0, abs(neck.x - (l.x + r.x) / 2) > 0.12 * up { return .tilted }
        }
        return s.holes > 0.012 ? .broken : nil
    }

    /// Whether the outline holds the joints that were found. When it has lost the head or a shoulder, what's left
    /// can still look like a whole, shorter person.
    private static func matches(_ s: BodyShape, _ joints: [BodyJoint: BodyPoint]) -> Bool {
        let h = Double(s.height)
        if let neck = joints[.neck], !(0.08...0.27).contains((neck.y - Double(s.top)) / h) { return false }
        let ankles = [joints[.leftAnkle], joints[.rightAnkle]].compactMap { $0?.y }
        if let low = ankles.max(), !(0.8...1).contains((low - Double(s.top)) / h) { return false }
        let near = 0.03 * h
        return [.leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee].allSatisfy { (name: BodyJoint) in
            guard let p = joints[name] else { return true }
            let y = Int(p.y) - s.top
            return (max(y - Int(near), 0)...max(y + Int(near), 0)).contains { row in
                row < s.height && s.rows[row].contains { Double($0.from) - near < p.x && p.x < Double($0.to) + near }
            }
        }
    }

    /// An arm, a hand or its shadow joined to the body in the front view: it would count as waist, hips or thigh.
    private static func touching(_ s: BodyShape, _ arms: [BodyShape.Arm], _ joints: [BodyJoint: BodyPoint]) -> Bool {
        let h = Double(s.height), c = s.centre
        for arm in arms {
            let onRight = (arm.runs.first?.run.middle ?? c) > c
            let wrist = [joints[.leftWrist], joints[.rightWrist]].compactMap { $0 }.first { ($0.x > c) == onRight }
            let end = min(wrist.map { Int($0.y) - s.top } ?? Int(0.45 * h), Int(0.54 * h))
            if Double(arm.from) > 0.38 * h { return true }
            if end > arm.from, Double(arm.runs.filter { $0.row < end }.count) < 0.9 * Double(end - arm.from) { return true }
        }
        // Hands against the thighs: suddenly wider than just above. Real hips widen gradually.
        guard let above = s.waistWidth(centre: c) else { return false }
        func across(_ a: Double, _ b: Double) -> Double {
            let w = s.band(a, b).compactMap { s.acrossHips($0, centre: c, usual: above) }.sorted()
            return w.isEmpty ? 0 : w[w.count / 2]
        }
        return stride(from: 44.0, to: 56, by: 1).contains { across($0 + 3, $0 + 4) > 1.15 * across($0, $0 + 1) }
    }
}
