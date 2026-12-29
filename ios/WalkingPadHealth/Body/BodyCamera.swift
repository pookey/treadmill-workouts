import AVFoundation
import PadKit
import SwiftUI
import UIKit

/// What one look at the picture gave.
struct BodyLook {
    var frame: BodyFrame
    var people: Int
    var problem: BodyShotProblem?
    /// Where the person is, as fractions of the picture from its top left: middle of the hips, feet and height.
    var place: BodyPlace?
    /// Only for a shot.
    var jpeg: Data?
    var at = Date()

    init(frame: BodyFrame, people: Int, jpeg: Data? = nil) {
        self.frame = frame; self.people = people; self.jpeg = jpeg
        problem = BodyShotCheck.problem(in: frame)
        place = BodyPlace(frame)
    }
}

struct BodyPlace: Equatable {
    var x: Double, feet: Double, tall: Double
    static let middle = BodyPlace(x: 0.5, feet: 0.92, tall: 0.8)

    init(x: Double, feet: Double, tall: Double) { self.x = x; self.feet = feet; self.tall = tall }

    init?(_ f: BodyFrame) {
        let w = f.mask.width, h = f.mask.height
        var top = -1, bottom = -1, sum = 0, count = 0
        f.mask.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                var n = 0
                for x in 0..<w where p[y * w + x] { n += 1; sum += x }
                // A few stray pixels aren't a head or a foot.
                if n > 3 { if top < 0 { top = y }; bottom = y }
                count += n
            }
        }
        guard top >= 0, bottom - top > h / 10, count > 0 else { return nil }
        let hips = [f.joints[.leftHip], f.joints[.rightHip]].compactMap { $0?.x }
        let mid = hips.isEmpty ? Double(sum) / Double(count) : hips.reduce(0, +) / Double(hips.count)
        self.init(x: mid / Double(w), feet: Double(bottom + 1) / Double(h), tall: Double(bottom - top + 1) / Double(h))
    }

    /// Most of the way to `other`, so the outline drawn over the person doesn't shake.
    func eased(to other: BodyPlace) -> BodyPlace {
        let k = 0.5
        return BodyPlace(x: x + (other.x - x) * k, feet: feet + (other.feet - feet) * k, tall: tall + (other.tall - tall) * k)
    }
}

#if !targetEnvironment(simulator)

/// The camera, held to portrait whichever way the app is turned. The live checks and the shots are the same video
/// frames as the preview, so outline, joints and picture always line up. Frames aren't mirrored; only the
/// front camera's preview is.
final class BodyCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    /// Both called on the main queue.
    var onLook: ((BodyLook) -> Void)?
    var onInterrupted: ((Bool) -> Void)?

    private let sessionQueue = DispatchQueue(label: "body.camera.session")
    private let frameQueue = DispatchQueue(label: "body.camera.frames", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private var observers: [NSObjectProtocol] = []
    /// Session queue.
    private var wanted = false
    /// Frame queue.
    private let vision = BodyVision()
    private var view = BodyView.front
    private var shotWanted = false
    private var last = Date.distantPast

    static var allowed: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }
    static func ask() async -> Bool { await AVCaptureDevice.requestAccess(for: .video) }

    override init() {
        super.init()
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in self?.onInterrupted?(true) },
            nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in self?.onInterrupted?(false) },
            nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in self?.restart() },
        ]
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        let s = session
        sessionQueue.async { if s.isRunning { s.stopRunning() } }
    }

    /// False when there's no such camera or it can't be used.
    func start(front: Bool) async -> Bool {
        await withCheckedContinuation { done in
            sessionQueue.async { [self] in
                wanted = true
                let ok = configure(front: front)
                if ok, !session.isRunning { session.startRunning() }
                done.resume(returning: ok)
            }
        }
    }

    func stop() {
        sessionQueue.async { [self] in
            wanted = false
            if session.isRunning { session.stopRunning() }
        }
    }

    private func restart() {
        sessionQueue.async { [self] in if wanted, !session.isRunning { session.startRunning() } }
    }

    func look(for v: BodyView) { frameQueue.async { self.view = v } }

    /// The next frame is analysed carefully, and comes with its photo.
    func takeShot() { frameQueue.async { self.shotWanted = true } }
    func cancelShot() { frameQueue.async { self.shotWanted = false } }

    private func configure(front: Bool) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.automaticallyConfiguresApplicationAudioSession = false
        for i in session.inputs { session.removeInput(i) }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return false }
        session.addInput(input)
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        if session.outputs.isEmpty {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true  // one frame at a time: those that come meanwhile are skipped
            output.setSampleBufferDelegate(self, queue: frameQueue)
            guard session.canAddOutput(output) else { return false }
            session.addOutput(output)
        }
        guard let c = output.connection(with: .video) else { return false }
        if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = false }
        return true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let shot = shotWanted
        guard shot || Date().timeIntervalSince(last) > 0.25, let photo = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        last = Date()
        shotWanted = false
        autoreleasepool {
            guard let seen = vision.look(at: photo, view: view, carefully: shot) else { return }
            let look = BodyLook(frame: seen.frame, people: seen.people, jpeg: shot ? vision.jpeg(photo) : nil)
            DispatchQueue.main.async { [weak self] in self?.onLook?(look) }
        }
    }
}

/// The live picture, all of it (never cropped, so the edges on screen are the edges of the photo).
struct BodyPreview: UIViewRepresentable {
    let camera: BodyCamera

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var video: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() { super.layoutSubviews(); level() }
        func level() {
            if let c = video.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        }
    }

    func makeUIView(context: Context) -> Preview {
        let v = Preview()
        v.video.videoGravity = .resizeAspect
        v.video.session = camera.session
        v.isAccessibilityElement = false
        return v
    }

    func updateUIView(_ v: Preview, context: Context) { v.level() }

    static func dismantleUIView(_ v: Preview, coordinator: ()) { v.video.session = nil }
}

#else

/// The Simulator has no camera: a pretend person stands in, so the whole check-in can be tried.
final class BodyCamera: @unchecked Sendable {
    var onLook: ((BodyLook) -> Void)?
    var onInterrupted: ((Bool) -> Void)?
    private let profile: BodyProfile
    private var view = BodyView.front
    private var shotWanted = false
    private var timer: Timer?
    /// Each shot comes out a little different, as in life.
    private var shots: UInt64 = 0
    private var busy = false
    private var standing: [BodyView: BodyFrame] = [:]
    private let queue = DispatchQueue(label: "body.pretend", qos: .userInitiated)

    static var allowed: Bool { true }
    static func ask() async -> Bool { true }

    init(profile: BodyProfile) { self.profile = profile }
    deinit { timer?.invalidate() }

    @MainActor func start(front: Bool) async -> Bool {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.tick() }
        return true
    }

    func stop() { timer?.invalidate(); timer = nil }
    func look(for v: BodyView) { view = v }
    func takeShot() { shotWanted = true }
    func cancelShot() { shotWanted = false }

    /// The pretend person takes a while to draw: once per view, and once per shot, away from the screen.
    private func tick() {
        guard !busy else { return }
        busy = true
        let shot = shotWanted, view = view, profile = profile
        if shot { shots += 1 }
        shotWanted = false
        let jitter = shot ? shots : 0, still = shot ? nil : standing[view]
        queue.async { [weak self] in
            let frame = still ?? BodySimulator.frame(view: view, profile: profile, jitter: jitter)
            let look = BodyLook(frame: frame, people: 1, jpeg: shot ? Self.picture(frame.mask)?.jpegData(compressionQuality: 0.8) : nil)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if !shot { self.standing[view] = frame }
                if self.timer != nil { self.onLook?(look) }
            }
        }
    }

    static func picture(_ m: BodyMask) -> UIImage? {
        var bytes = [UInt8](repeating: 0, count: m.width * m.height)
        for (i, on) in m.pixels.enumerated() { bytes[i] = on ? 120 : 30 }
        guard let data = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: m.width, height: m.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: m.width,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

#endif
