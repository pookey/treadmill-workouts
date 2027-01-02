import Accelerate
import CoreImage
import Foundation
import PadKit
import Vision

/// Turns a photo into what the measuring works from: the person's outline and joints. All on the iPhone.
/// Make one per camera and use it from one queue at a time.
final class BodyVision {
    /// Rows in the outlines handed on.
    static let maskHeight = 640
    static let photoHeight = 1200.0

    struct Seen {
        var frame: BodyFrame
        /// People found. The outline covers all of them, so it's only good with one.
        var people: Int
    }

    /// Lifts whatever stands out from the background. It keeps bare arms and chests whole, and arms apart from the
    /// body, where the outline made for people (`person`) tears holes or fills the gap with shadow.
    private let lift = VNGenerateForegroundInstanceMaskRequest()
    /// For when nothing could be lifted.
    private let person = VNGeneratePersonSegmentationRequest()
    private let pose = VNDetectHumanBodyPoseRequest()
    private lazy var context = CIContext()

    init() {
        person.qualityLevel = .accurate
        person.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }

    /// Nil when the photo couldn't be analysed. With nobody in it, the outline is empty.
    /// The photo must be upright and not mirrored.
    func look(at photo: CVPixelBuffer, view: BodyView) -> Seen? {
        let handler = VNImageRequestHandler(cvPixelBuffer: photo, orientation: .up, options: [:])
        do { try handler.perform([pose]) } catch { return nil }
        let h = Self.maskHeight
        let w = max(1, Int((Double(h) * Double(CVPixelBufferGetWidth(photo)) / Double(CVPixelBufferGetHeight(photo))).rounded()))
        let people = (pose.results ?? []).map { Self.joints(in: $0, width: w, height: h) }.filter { $0.keys.filter { $0 != .leftEar && $0 != .rightEar }.count >= 5 }
        // The biggest person is the one being measured.
        let main = people.max { Self.span($0) < Self.span($1) } ?? [:]
        let big = people.filter { Self.span($0) > Self.span(main) * 0.4 }.count
        guard let mask = lifted(handler, joints: main, width: w, height: h) ?? segmented(handler, width: w, height: h) else { return nil }
        return Seen(frame: BodyFrame(view: view, mask: mask, joints: main), people: big)
    }

    /// The outline of the lifted things that the joints are on: not the plant or the chair next to you.
    private func lifted(_ handler: VNImageRequestHandler, joints: [BodyJoint: BodyPoint], width: Int, height: Int) -> BodyMask? {
        guard !joints.isEmpty, (try? handler.perform([lift])) != nil, let found = lift.results?.first else { return nil }
        var on: [Int: Int] = [:]
        let labels = found.instanceMask
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(labels) {
            let w = CVPixelBufferGetWidth(labels), h = CVPixelBufferGetHeight(labels), row = CVPixelBufferGetBytesPerRow(labels)
            for p in joints.values {
                let x = min(max(Int(p.x / Double(width) * Double(w)), 0), w - 1), y = min(max(Int(p.y / Double(height) * Double(h)), 0), h - 1)
                on[Int(base.load(fromByteOffset: y * row + x, as: UInt8.self)), default: 0] += 1
            }
        }
        CVPixelBufferUnlockBaseAddress(labels, .readOnly)
        let mine = found.allInstances.filter { (on[$0] ?? 0) >= 2 }
        guard !mine.isEmpty, let matte = try? found.generateScaledMaskForImage(forInstances: IndexSet(mine), from: handler) else { return nil }
        return Self.mask(from: matte, width: width, height: height)
    }

    private func segmented(_ handler: VNImageRequestHandler, width: Int, height: Int) -> BodyMask? {
        guard (try? handler.perform([person])) != nil, let matte = person.results?.first?.pixelBuffer else { return nil }
        return Self.mask(from: matte, width: width, height: height)
    }

    /// The photo to keep, without any metadata.
    func jpeg(_ photo: CVPixelBuffer) -> Data? {
        let image = CIImage(cvPixelBuffer: photo)
        let s = min(1, Self.photoHeight / image.extent.height)
        let small = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return context.jpegRepresentation(of: small, colorSpace: space, options: [:])
    }

    /// A matte has its own size, stretched over the photo; this brings it back to the photo's shape.
    private static func mask(from matte: CVPixelBuffer, width: Int, height: Int) -> BodyMask? {
        CVPixelBufferLockBaseAddress(matte, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(matte, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(matte) else { return nil }
        var from = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(matte)),
                                 width: vImagePixelCount(CVPixelBufferGetWidth(matte)), rowBytes: CVPixelBufferGetBytesPerRow(matte))
        if CVPixelBufferGetPixelFormatType(matte) == kCVPixelFormatType_OneComponent32Float {
            var values = [Float](repeating: 0, count: width * height)
            let error = values.withUnsafeMutableBytes { raw -> vImage_Error in
                var to = vImage_Buffer(data: raw.baseAddress!, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
                return vImageScale_PlanarF(&from, &to, nil, vImage_Flags(kvImageHighQualityResampling))
            }
            guard error == kvImageNoError else { return nil }
            return BodyMask(width: width, height: height, pixels: values.map { $0 > 0.5 })
        }
        guard CVPixelBufferGetPixelFormatType(matte) == kCVPixelFormatType_OneComponent8 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let error = bytes.withUnsafeMutableBytes { raw -> vImage_Error in
            var to = vImage_Buffer(data: raw.baseAddress!, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
            return vImageScale_Planar8(&from, &to, nil, vImage_Flags(kvImageHighQualityResampling))
        }
        guard error == kvImageNoError else { return nil }
        return BodyMask(width: width, height: height, pixels: bytes.map { $0 > 127 })
    }

    private static let names: [BodyJoint: VNHumanBodyPoseObservation.JointName] = [
        .neck: .neck, .leftShoulder: .leftShoulder, .rightShoulder: .rightShoulder, .leftElbow: .leftElbow, .rightElbow: .rightElbow,
        .leftWrist: .leftWrist, .rightWrist: .rightWrist, .leftHip: .leftHip, .rightHip: .rightHip, .leftKnee: .leftKnee,
        .rightKnee: .rightKnee, .leftAnkle: .leftAnkle, .rightAnkle: .rightAnkle,
        .leftEar: .leftEar, .rightEar: .rightEar,
    ]

    /// Vision counts from the bottom left, 0 to 1; outlines count pixels from the top left.
    private static func joints(in o: VNHumanBodyPoseObservation, width: Int, height: Int) -> [BodyJoint: BodyPoint] {
        guard let points = try? o.recognizedPoints(.all) else { return [:] }
        var out: [BodyJoint: BodyPoint] = [:]
        for (joint, name) in names {
            guard let p = points[name], p.confidence > 0.3 else { continue }
            out[joint] = BodyPoint(x: Double(p.location.x) * Double(width), y: (1 - Double(p.location.y)) * Double(height))
        }
        return out
    }

    private static func span(_ joints: [BodyJoint: BodyPoint]) -> Double {
        let ys = joints.values.map(\.y)
        return (ys.max() ?? 0) - (ys.min() ?? 0)
    }
}
