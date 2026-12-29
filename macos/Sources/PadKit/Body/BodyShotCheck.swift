import Foundation

/// What's wrong with a photo, said so it can be put right.
public enum BodyShotProblem: Equatable, Sendable {
    case nobody, tooClose, tooFar, cutOff, armsIn, notFacing, notSideways, tilted
    public var spoken: String {
        switch self {
        case .nobody: "I can't see you. Step in front of the camera."
        case .tooClose: "Step back a little."
        case .tooFar: "Come a little closer."
        case .cutOff: "Move so your head, hands and feet are all in the picture."
        case .armsIn: "Hold your arms a little away from your sides."
        case .notFacing: "Turn to face the camera."
        case .notSideways: "Turn sideways to the camera."
        case .tilted: "Stand up straight, and check the phone isn't leaning."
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
        let arms = s.arms(centre: s.centre)
        let shoulders = j[.leftShoulder].flatMap { l in j[.rightShoulder].map { (l, $0) } }
        let across = shoulders.map { abs($0.0.x - $0.1.x) / h }
        switch frame.view {
        case .front:
            // Facing the camera, the shoulder joints are about a fifth of your height apart.
            if let across, across < 0.13 { return .notFacing }
            if let (l, r) = shoulders, abs(l.y - r.y) > 0.12 * abs(l.x - r.x) { return .tilted }
            if arms.count < 2 { return Double(s.right - s.left) < 0.2 * h ? .notFacing : .armsIn }
        case .side:
            if let across, across > 0.12 { return .notSideways }
            if across == nil, arms.count == 2 { return .notSideways }
        }
        // Leaning: the neck well to one side of the hips.
        if frame.view == .front, let neck = j[.neck], let l = j[.leftHip], let r = j[.rightHip] {
            let up = (l.y + r.y) / 2 - neck.y
            if up > 0, abs(neck.x - (l.x + r.x) / 2) > 0.12 * up { return .tilted }
        }
        return nil
    }
}
