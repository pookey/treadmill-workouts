@preconcurrency import AVFoundation
import PadKit

/// Films what the camera sees, next to the live checks. No sound is recorded.
final class BodyTurnRecorder: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let output = AVCaptureMovieFileOutput()
    private let queue = DispatchQueue(label: "body.turn.recorder")
    private var done: CheckedContinuation<Bool, Never>?

    /// Call once the session runs. False when this iPhone can't film and check at the same time.
    func attach(to session: AVCaptureSession) async -> Bool {
        await withCheckedContinuation { c in
            queue.async { [self] in
                session.beginConfiguration()
                let ok = session.canAddOutput(output)
                if ok {
                    session.addOutput(output)
                    output.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)  // a cut-off film still plays
                    if let link = output.connection(with: .video) {
                        if link.isVideoRotationAngleSupported(90) { link.videoRotationAngle = 90 }
                        if link.isVideoMirroringSupported { link.automaticallyAdjustsVideoMirroring = false; link.isVideoMirrored = false }
                        if output.availableVideoCodecTypes.contains(.hevc) { output.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: link) }
                    }
                }
                session.commitConfiguration()
                c.resume(returning: ok)
            }
        }
    }

    func start(to url: URL) { queue.async { self.output.startRecording(to: url, recordingDelegate: self) } }

    /// Returns when the film is on disk. True when it can be played.
    func stop() async -> Bool {
        await withCheckedContinuation { c in
            queue.async { [self] in
                guard output.isRecording else { c.resume(returning: false); return }
                done = c
                output.stopRecording()
            }
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        // Stopped early by the system, a film can still be whole.
        let ok = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        queue.async { [self] in
            done?.resume(returning: ok)
            done = nil
        }
    }
}

/// Reads a film back and measures it.
enum BodyTurnFilm {
    static let perSecond = 4.0

    static func problem(_ error: Error) -> String {
        switch error as? BodyTurn.Problem {
        case .notRound: "It didn't see you turn all the way round."
        case .tooFew: "Too little of it showed all of you, from head to feet."
        case nil: "The video couldn't be read."
        }
    }

    /// `progress` gets 0 to 1.
    static func measure(_ url: URL, arms: BodyTurn.Arms, profile: BodyProfile, progress: @escaping @Sendable (Double) -> Void) async throws -> BodyTurn.Result {
        let samples = try await samples(url, progress: progress)
        return try await Task.detached(priority: .userInitiated) { try BodyTurn.measure(samples, arms: arms, profile: profile) }.value
    }

    /// The round measured anew, or why it couldn't be. Nil when stopped.
    static func remeasured(_ r: BodyTurnRound, _ url: URL, progress: @escaping @Sendable (Double) -> Void) async -> BodyTurnRound? {
        var r = r
        do {
            r.result = try await measure(url, arms: r.arms, profile: r.profile, progress: progress)
            r.problem = nil
        } catch {
            r.result = nil
            r.problem = problem(error)
        }
        r.method = BodyTurn.method
        return Task.isCancelled ? nil : r
    }

    private static func samples(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [BodyTurn.Sample] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video), length = try await asset.load(.duration).seconds
        // Upright, as the person saw it: the film itself lies on its side.
        let upright = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        return try await Task.detached(priority: .userInitiated) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            output.videoComposition = upright
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw CocoaError(.fileReadUnknown) }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
            let vision = BodyVision()
            var out: [BodyTurn.Sample] = [], next = 0.0, more = true
            while more {
                try Task.checkCancellation()
                autoreleasepool {
                    guard let sample = output.copyNextSampleBuffer() else { more = false; return }
                    let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    guard t >= next, let photo = CMSampleBufferGetImageBuffer(sample) else { return }
                    next = t + 1 / perSecond - 0.01
                    if let seen = vision.look(at: photo, view: .front), seen.people == 1 { out.append(.init(time: t, frame: seen.frame)) }
                    progress(length > 0 ? min(t / length, 1) : 0)
                }
            }
            if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
            return out
        }.value
    }
}
