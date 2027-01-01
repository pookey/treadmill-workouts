import AVFoundation
import PadKit
import SwiftUI
import UIKit

/// Films slow turns on the spot, hands-free, one for each way to hold the arms, and measures them. Shown full screen.
struct BodyTurnCaptureView: View {
    private let done: () -> Void
    @StateObject private var model: BodyTurnModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL

    init(arms: [BodyTurn.Arms], profile: BodyProfile, checkIn: UUID?, store: BodyTurnStore, done: @escaping () -> Void) {
        self.done = done
        _model = StateObject(wrappedValue: BodyTurnModel(rounds: arms.map { BodyTurnRound(arms: $0, profile: profile, checkIn: checkIn) }, store: store))
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button(model.isOver ? "Done" : "Cancel") { model.end(); done() }.buttonStyle(.bordered).tint(.white)
                Spacer()
                if model.stage == .filming { Label("Filming", systemImage: "record.circle").font(.headline).foregroundStyle(.red) }
            }
            .padding(.horizontal, 16)
            switch model.stage {
            case .placing, .filming, .measuring: picture; note
            case .saved: outcome("Video Saved", "checkmark.circle", model.filmed > 1 ? "Both turns are measured and kept on this iPhone." : "It's measured and kept on this iPhone.")
            case let .kept(why): outcome("Video Saved, Not Measured", "questionmark.video", "\(why) The video is kept, so it can be looked into. You can film another.")
            case let .failed(why): outcome("That Didn't Work", "video.slash", why)
            case .denied:
                outcome("No Camera Access", "camera.fill", "Turn the camera on in Settings, under Walking Pad.")
                Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }
                    .buttonStyle(PillButtonStyle(colour: PillButtonStyle.green)).padding(16)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { model.begin() }
        .onDisappear { model.end() }
        .onChange(of: phase) { _, p in if p == .background { model.left() } }
    }

    private func outcome(_ title: String, _ symbol: String, _ text: String) -> some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(text))
    }

    private var picture: some View {
        GeometryReader { g in
            let rect = AVMakeRect(aspectRatio: model.picture, insideRect: CGRect(origin: .zero, size: g.size))
            ZStack {
                preview.frame(width: rect.width, height: rect.height)
                RoundedRectangle(cornerRadius: 4).strokeBorder(model.stage == .filming ? Color.red : model.good ? .green : .white.opacity(0.3), lineWidth: 4)
                if case let .measuring(share) = model.stage {
                    ProgressView(value: share) { Text("Measuring") }.padding(24).frame(width: 220)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .position(x: rect.midX, y: rect.midY)
        }
        .accessibilityHidden(true)
    }

    private var note: some View {
        VStack(spacing: 8) {
            Text(model.message).font(.title2.bold()).multilineTextAlignment(.center).minimumScaleFactor(0.6)
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { i in
                    Image(systemName: i < model.quarters ? "checkmark.circle.fill" : "circle").foregroundStyle(i < model.quarters ? Color.green : .secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(model.quarters) of 4 quarters turned")
        }
        .frame(maxWidth: .infinity, minHeight: 96)
        .padding(.horizontal, 16)
    }

    #if targetEnvironment(simulator)
    @ViewBuilder private var preview: some View {
        if let i = model.pretend { Image(uiImage: i).resizable().scaledToFit() } else { Color.black }
    }
    #else
    private var preview: some View { BodyPreview(camera: model.camera) }
    #endif
}

@MainActor
final class BodyTurnModel: ObservableObject {
    enum Stage: Equatable {
        case placing, filming, measuring(Double), saved, denied
        /// Filmed and kept, but it couldn't be measured.
        case kept(String)
        case failed(String)
    }

    @Published private(set) var stage = Stage.placing
    @Published private(set) var message = ""
    @Published private(set) var good = false
    @Published private(set) var quarters = 0
    @Published private(set) var picture = CGSize(width: 9, height: 16)
    #if targetEnvironment(simulator)
    @Published private(set) var pretend: UIImage?
    #endif

    let camera: BodyCamera
    private let rounds: [BodyTurnRound]
    /// The turn being filmed.
    private var round: BodyTurnRound
    private(set) var filmed = 0
    private let store: BodyTurnStore
    private let voice = BodyVoice()
    #if !targetEnvironment(simulator)
    private let recorder = BodyTurnRecorder()
    #endif
    private var work: Task<Void, Never>?
    private var goodSince: Date?
    private var seen: [BodyTurn.Sample] = []
    private var began = Date()
    private var interrupted = false

    var isOver: Bool {
        switch stage {
        case .saved, .kept, .failed, .denied: true
        default: false
        }
    }

    init(rounds: [BodyTurnRound], store: BodyTurnStore) {
        self.rounds = rounds
        let round = rounds[0]
        self.round = round
        self.store = store
        #if targetEnvironment(simulator)
        camera = BodyCamera(profile: round.profile)
        #else
        camera = BodyCamera()
        #endif
        voice.muted = UserDefaults.standard.bool(forKey: "bodyMuted")
        camera.onLook = { [weak self] look in MainActor.assumeIsolated { self?.saw(look) } }
        camera.onInterrupted = { [weak self] on in MainActor.assumeIsolated { if on { self?.interrupted = true } } }
    }

    func begin() {
        guard work == nil else { return }
        work = Task { [weak self] in await self?.run() }
    }

    func end() {
        work?.cancel()
        camera.stop()
        voice.stop()
        voice.release()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func left() {
        guard stage == .placing || stage == .filming else { return }
        end()
        stage = .failed("The app was closed halfway, so this turn wasn't kept.")
    }

    private func run() async {
        if !BodyCamera.allowed { guard await BodyCamera.ask() else { stage = .denied; return } }
        camera.look(for: .front)
        // The camera chosen for the photos.
        guard await camera.start(front: UserDefaults.standard.object(forKey: "bodyFrontCamera") as? Bool ?? true), !Task.isCancelled else {
            camera.stop()
            if !Task.isCancelled { stage = .failed("The camera couldn't be started. Close other apps that use it and try again.") }
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { end() }
        do {
            #if !targetEnvironment(simulator)
            guard await recorder.attach(to: camera.session) else { throw Trouble(text: "This iPhone can't film and check the picture at the same time.") }
            #endif
            var films: [(BodyTurnRound, URL)] = []
            for (i, r) in rounds.enumerated() {
                round = r
                do {
                    let url = try await film(r, again: i > 0)
                    films.append((r, url))
                } catch {
                    // What's already filmed is kept and measured.
                    if films.isEmpty || Task.isCancelled { throw error }
                    break
                }
            }
            camera.stop()
            filmed = films.count
            await voice.say("All done. You can move.")
            stage = .measuring(0)
            var trouble = films.count < rounds.count ? "The second turn wasn't filmed." : nil
            for (i, f) in films.enumerated() {
                if let why = await measure(f.0, f.1, from: Double(i) / Double(films.count), share: 1 / Double(films.count)) { trouble = why }
            }
            stage = trouble.map { .kept($0) } ?? .saved
        } catch let t as Trouble {
            stage = .failed(t.text)
        } catch is CancellationError {
            // Whoever did it has already tidied up.
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }

    private struct Trouble: Error { var text: String }

    /// One turn, from standing ready to the film on disk.
    private func film(_ r: BodyTurnRound, again: Bool) async throws -> URL {
        stage = .placing
        good = false
        goodSince = nil
        quarters = 0
        let what = r.arms == .out ? "arms away from your sides" : "hands behind your head and elbows out"
        message = "Face the phone, \(what)"
        await voice.say((again ? "Good. Once more. " : "") + message + (again ? "." : ", with all of you in the picture."))
        // Time to change the arms before anything counts as standing ready.
        if again { try await Task.sleep(for: .seconds(2)) }
        try await stand()
        let url = try store.newVideo(r.id)
        do { try await turn(to: url) } catch {
            #if !targetEnvironment(simulator)
            _ = await recorder.stop()
            #endif
            store.discard(r.id)
            throw error
        }
        store.save(r)  // the film is safe, whatever happens next
        return url
    }

    /// Until the person has stood well for a moment.
    private func stand() async throws {
        let since = Date()
        var said = Date()
        while !(goodSince.map { Date().timeIntervalSince($0) > 1.5 } ?? false) {
            try await Task.sleep(for: .milliseconds(100))
            guard Date().timeIntervalSince(since) < 120, !interrupted else { throw Trouble(text: "There was no clear view of you. Check that the phone stands upright, about waist high, with all of you in the picture.") }
            if !good, Date().timeIntervalSince(said) > 8 { said = Date(); await voice.say(message) }
        }
    }

    private func turn(to film: URL) async throws {
        seen = []
        quarters = 0
        began = Date()
        stage = .filming
        #if !targetEnvironment(simulator)
        recorder.start(to: film)
        #endif
        message = "Turn slowly on the spot, all the way round"
        await voice.say("Now turn slowly on the spot, all the way round, in about twenty seconds. Stay on the same spot, and keep your arms where they are.")
        var told = 0, finished: Date?
        while true {
            try await Task.sleep(for: .milliseconds(100))
            if interrupted { throw Trouble(text: "Something else took the camera halfway, so this turn wasn't kept.") }
            if quarters >= 2, told < 2 { told = 2; message = "Halfway, keep turning"; await voice.say("Halfway. Keep turning.") }
            if quarters == 4, finished == nil { finished = Date(); message = "Stop when you face the phone again" ; await voice.say("Stop when you face me again, and stand still.") }
            // A little longer than it takes to face the phone. Whatever it missed, the film can show later.
            if finished.map({ Date().timeIntervalSince($0) > 3.5 }) ?? (Date().timeIntervalSince(began) > 60) { break }
        }
        #if !targetEnvironment(simulator)
        guard await recorder.stop() else { throw Trouble(text: "The video couldn't be saved. Check that the iPhone has space left.") }
        #endif
    }

    /// What went wrong, if anything did.
    private func measure(_ r: BodyTurnRound, _ film: URL, from: Double, share: Double) async -> String? {
        var r = r
        #if targetEnvironment(simulator)
        r.problem = "The Simulator has no camera."
        #else
        do {
            r.result = try await BodyTurnFilm.measure(film, arms: r.arms, profile: r.profile) { [weak self] done in
                Task { @MainActor in if case .measuring = self?.stage { self?.stage = .measuring(from + share * done) } }
            }
        } catch is CancellationError {
            r.problem = "It was stopped before it was measured."
        } catch {
            r.problem = BodyTurnFilm.problem(error)
        }
        #endif
        store.save(r)
        return r.problem
    }

    private func saw(_ look: BodyLook) {
        let size = CGSize(width: look.frame.mask.width, height: look.frame.mask.height)
        if picture != size { picture = size }
        #if targetEnvironment(simulator)
        pretend = BodyCamera.picture(look.frame.mask)
        #endif
        switch stage {
        case .placing:
            var problem = look.people > 1 ? "Only you should be in the picture" : look.problem?.spoken
            // The photos' check wants a gap beside the body, which hands behind the head don't leave.
            if round.arms == .behindHead, look.people == 1 {
                let j = look.frame.joints
                if let w = (j[.leftWrist] ?? j[.rightWrist])?.y, let n = j[.neck]?.y, w > n + 0.08 * Double(look.frame.mask.height) { problem = "Put your hands behind your head, elbows out." }
                else if look.problem == .armsIn || look.problem == .broken { problem = nil }
            }
            #if !targetEnvironment(simulator)
            // Turning takes people nearer to the phone, until their head leaves the picture.
            if problem == nil, let tall = look.place?.tall, tall > 0.8 { problem = "Step back a little more, so there's room to turn." }
            #endif
            let fine = problem == nil
            if fine != good { good = fine; goodSince = fine ? Date() : nil }
            if let problem { message = problem } else { message = "Hold still" }
        case .filming:
            #if targetEnvironment(simulator)
            quarters = min(Int(Date().timeIntervalSince(began) / 3), 4)
            #else
            guard look.people == 1 else { return }
            seen.append(.init(time: look.at.timeIntervalSince(began), frame: BodyFrame(view: .front, mask: BodyMask(width: 1, height: 1, pixels: [false])!, joints: look.frame.joints)))
            // Never back: a shaky joint mustn't undo what's been done.
            quarters = max(quarters, BodyTurn.quarters(seen))
            #endif
        default: break
        }
    }
}
