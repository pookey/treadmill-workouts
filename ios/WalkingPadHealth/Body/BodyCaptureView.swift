import AVFoundation
import CoreMotion
import PadKit
import SwiftUI
import UIKit

/// A check-in: how to stand, five front and five side photos taken hands-free, and what they add up to.
/// Shown full screen. The photos are only handed on when they're used; nothing is saved here.
struct BodyCaptureView: View {
    private let atTapeLevel: (BodyResult) -> BodyResult
    private let onDone: (BodyResult, [BodyView: Data]) -> Void
    private let onCancel: () -> Void
    @StateObject private var model: BodyCaptureModel
    @Environment(\.scenePhase) private var phase

    init(profile: BodyProfile, previous: BodyResult?, atTapeLevel: @escaping (BodyResult) -> BodyResult, onDone: @escaping (BodyResult, [BodyView: Data]) -> Void, onCancel: @escaping () -> Void) {
        self.atTapeLevel = atTapeLevel
        self.onDone = onDone
        self.onCancel = onCancel
        _model = StateObject(wrappedValue: BodyCaptureModel(profile: profile, previous: previous))
    }

    var body: some View {
        Group {
            switch model.stage {
            case .intro: BodyIntroPage(model: model, cancel: cancel)
            case .capturing, .measuring: BodyCapturePage(model: model, cancel: cancel)
            case let .review(result): BodyReviewPage(result: atTapeLevel(result), retake: { model.begin() }, use: { model.end(); onDone(result, model.photos) }, cancel: cancel)
            case let .failed(why): BodyFailedPage(why: why, retry: { model.begin() }, cancel: cancel)
            case .denied: BodyDeniedPage(cancel: cancel)
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: phase) { _, p in if p == .background { model.left() } }
        .onDisappear { model.end() }
    }

    private func cancel() { model.end(); onCancel() }
}

// MARK: Running it

@MainActor
final class BodyCaptureModel: ObservableObject {
    enum Stage: Equatable {
        case intro, denied, capturing, measuring
        case review(BodyResult)
        case failed(String)
    }

    static let shotsPerView = 5
    private static let frontKey = "bodyFrontCamera"
    private static let muteKey = "bodyMuted"

    @Published private(set) var stage = Stage.intro
    @Published private(set) var view = BodyView.front
    /// Shots taken of the current view.
    @Published private(set) var taken = 0
    @Published private(set) var countdown: Int?
    @Published private(set) var message = ""
    /// The person stands well: the next shot can be taken.
    @Published private(set) var good = false
    @Published private(set) var place = BodyPlace.middle
    @Published private(set) var interrupted = false
    @Published private(set) var sideways = false
    @Published private(set) var flash = false
    @Published private(set) var picture = CGSize(width: 9, height: 16)
    #if targetEnvironment(simulator)
    @Published private(set) var pretend: UIImage?
    #endif
    @Published var frontCamera: Bool { didSet { UserDefaults.standard.set(frontCamera, forKey: Self.frontKey) } }
    @Published var muted: Bool { didSet { UserDefaults.standard.set(muted, forKey: Self.muteKey); voice.muted = muted } }

    let profile: BodyProfile
    let previous: BodyResult?
    let camera: BodyCamera
    private(set) var photos: [BodyView: Data] = [:]

    private let voice = BodyVoice()
    private let motion = CMMotionManager()
    private var work: Task<Void, Never>?
    private var latest: BodyLook?
    /// The person is being told what to do, and hasn't had time to do it.
    private var instructing = false
    private var shot: BodyLook?
    /// The spoken problem, since when it's been there, and when it was last said.
    private var trouble: (text: String, since: Date, said: Date?)?

    init(profile: BodyProfile, previous: BodyResult?) {
        self.profile = profile
        self.previous = previous
        let d = UserDefaults.standard
        frontCamera = d.object(forKey: Self.frontKey) as? Bool ?? true
        muted = d.bool(forKey: Self.muteKey)
        #if targetEnvironment(simulator)
        camera = BodyCamera(profile: profile)
        #else
        camera = BodyCamera()
        #endif
        voice.muted = muted
        camera.onLook = { [weak self] look in MainActor.assumeIsolated { self?.saw(look) } }
        camera.onInterrupted = { [weak self] on in MainActor.assumeIsolated { self?.interrupted = on; if on { self?.voice.stop() } } }
    }

    var outline: BodyOutline? { view == .front ? previous?.front : previous?.side }

    func begin() {
        guard work == nil else { return }
        work = Task { [weak self] in
            await self?.run()
            self?.work = nil
        }
    }

    /// Stops everything. Safe to call more than once.
    func end() {
        work?.cancel()
        camera.stop()
        voice.stop()
        voice.release()
        keepAwake(false)
    }

    /// The app went to the background: a half-done check-in starts again.
    func left() {
        guard stage == .capturing else { return }
        end()
        stage = .intro
    }

    private func keepAwake(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
        if on { UIDevice.current.beginGeneratingDeviceOrientationNotifications() } else if awake { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        awake = on
        if on, motion.isDeviceMotionAvailable { motion.deviceMotionUpdateInterval = 0.2; motion.startDeviceMotionUpdates() } else { motion.stopDeviceMotionUpdates() }
    }
    private var awake = false

    /// Leaning more than about 5 degrees any way: what's nearer the camera comes out bigger, so sizes shift.
    private var leaning: Bool {
        guard let g = motion.deviceMotion?.gravity else { return false }
        return abs(g.z) > 0.09 || abs(g.x) > 0.09
    }

    private func run() async {
        if !BodyCamera.allowed {
            guard await BodyCamera.ask() else { stage = .denied; return }
        }
        guard !Task.isCancelled else { return }
        photos = [:]; latest = nil; shot = nil; trouble = nil
        taken = 0; countdown = nil; good = false; interrupted = false; place = .middle
        view = .front
        camera.look(for: .front)
        guard await camera.start(front: frontCamera), !Task.isCancelled else {
            camera.stop()
            if !Task.isCancelled { stage = .failed("The camera couldn't be started. Close other apps that use it and try again.") }
            return
        }
        keepAwake(true)
        defer { camera.stop(); keepAwake(false) }
        stage = .capturing
        do {
            var frames: [BodyFrame] = []
            for v in BodyView.allCases {
                view = v
                taken = 0
                good = false
                latest = nil
                trouble = nil
                camera.look(for: v)
                instructing = true
                message = v == .front ? "Face the phone and step back until all of you is in view" : "Turn left, so your right shoulder points at the phone. Look straight ahead, and let your arms hang straight down, with your hands on the sides of your thighs"
                await voice.say(message + (v == .front ? "." : ". Then stand still."))
                if v == .side { try await Task.sleep(for: .seconds(2.5)) }
                instructing = false
                trouble = nil
                frames += try await shots(of: v)
            }
            message = "All done"
            stage = .measuring
            camera.stop()
            let all = frames, who = self.profile
            let result = await Task.detached(priority: .userInitiated) { BodyMeasurer.measure(all, profile: who) }.value
            try Task.checkCancellation()
            await voice.say("All done.")
            try Task.checkCancellation()
            voice.release()
            if let result { stage = .review(result) }
            else { stage = .failed("The photos didn't agree with each other, so nothing was measured. Keep still between beeps. A plain background and even light help most.") }
        } catch is TooLong {
            voice.stop()
            voice.release()
            stage = .failed("There was no clear view of you for a while. Check that the phone stands upright, about waist high, with all of you in the picture.")
        } catch {
            // Cancelled: whoever did it has already tidied up.
        }
    }

    private struct TooLong: Error {}

    private func shots(of v: BodyView) async throws -> [BodyFrame] {
        var out: [BodyFrame] = []
        var since = Date()
        while out.count < Self.shotsPerView {
            try await Task.sleep(for: .milliseconds(100))
            if interrupted || sideways { since = Date() }  // waiting for the phone, not the person
            guard Date().timeIntervalSince(since) < 180 else { throw TooLong() }
            guard steady else { continue }
            if out.isEmpty {
                guard try await count() else { continue }
            }
            guard let look = try await take(), look.people == 1, look.problem == nil, let jpeg = look.jpeg else { continue }
            out.append(look.frame)
            photos[v] = jpeg
            taken = out.count
            since = Date()
            voice.shutter()
            flash = true
            try await Task.sleep(for: .milliseconds(150))
            flash = false
            if out.count < Self.shotsPerView { try await Task.sleep(for: .milliseconds(850)) }
        }
        return out
    }

    /// 3, 2, 1. False if the person moved out of place meanwhile.
    private func count() async throws -> Bool {
        defer { countdown = nil }
        await voice.finish()
        for n in [3, 2, 1] {
            countdown = n
            voice.tick()
            for _ in 0..<9 {
                try await Task.sleep(for: .milliseconds(100))
                if !good || !fresh { return false }
            }
        }
        return true
    }

    private func take() async throws -> BodyLook? {
        shot = nil
        camera.takeShot()
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(50))
            if let shot { return shot }
        }
        camera.cancelShot()
        return nil
    }

    // MARK: What the camera sees

    private var fresh: Bool { latest.map { Date().timeIntervalSince($0.at) < 1.5 } ?? false }
    private var goodSince: Date?
    private var steady: Bool { good && fresh && goodSince.map { Date().timeIntervalSince($0) > 0.7 } ?? false }

    private func saw(_ look: BodyLook) {
        guard stage == .capturing, look.frame.view == view else { return }
        latest = look
        if look.jpeg != nil { shot = look }
        let w = look.frame.mask.width, h = look.frame.mask.height
        let size = CGSize(width: w, height: h)
        if picture != size { picture = size }
        sideways = w > h || UIDevice.current.orientation.isLandscape
        if let p = look.place { place = place.eased(to: p) }
        #if targetEnvironment(simulator)
        pretend = BodyCamera.picture(look.frame.mask)
        #endif

        let text: String?
        if sideways { text = "Stand the phone upright." }
        else if leaning { text = "The phone is leaning. Stand it up straight." }
        else if look.people > 1 { text = "Only you should be in the picture." }
        else { text = look.problem?.spoken }

        let fine = text == nil
        if fine != good { good = fine; goodSince = fine ? Date() : nil }
        guard !instructing else { return }
        guard let text else {
            trouble = nil
            message = taken == 0 ? "Hold still" : "Hold still, \(Self.shotsPerView - taken) more"
            return
        }
        let now = Date()
        if trouble?.text != text { trouble = (text, now, nil) }
        message = text
        // Said once it's been there for a moment, and again only now and then.
        guard let t = trouble, now.timeIntervalSince(t.since) > 1.2, now.timeIntervalSince(t.said ?? .distantPast) > 9, !voice.busy else { return }
        trouble?.said = now
        Task { await voice.say(text) }
    }
}

/// Spoken instructions and beeps for a check-in, over whatever is playing. Separate from the workout cues,
/// which can be switched off: here there's nobody at the screen to read them.
@MainActor
final class BodyVoice {
    var muted = false { didSet { if muted { stop() } } }
    private let synth = AVSpeechSynthesizer()
    private let low = try? AVAudioPlayer(data: CuePlayer.tone(hz: 880, seconds: 0.12))
    private let high = try? AVAudioPlayer(data: CuePlayer.tone(hz: 1320, seconds: 0.2))
    private var holding = false

    var busy: Bool { synth.isSpeaking }

    /// Returns when it's been said.
    func say(_ text: String) async {
        guard !muted else { return }
        synth.stopSpeaking(at: .immediate)
        hold()
        synth.speak(AVSpeechUtterance(string: text))
        await finish()
    }

    func finish() async {
        for _ in 0..<100 where !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            if !synth.isSpeaking { return }
        }
    }

    func tick() { beep(low) }
    func shutter() { beep(high) }

    func stop() { synth.stopSpeaking(at: .immediate) }

    /// Gives the sound back to whatever was playing.
    func release() {
        guard holding else { return }
        holding = false
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !self.holding else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func beep(_ p: AVAudioPlayer?) {
        guard !muted, let p else { return }
        hold()
        p.currentTime = 0
        p.play()
    }

    private func hold() {
        holding = true
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
    }
}

// MARK: Pages

/// A page with Cancel at the top left and its buttons at the bottom.
private struct BodyPage<Content: View, Buttons: View>: View {
    let title: String
    let cancel: () -> Void
    @ViewBuilder var content: () -> Content
    @ViewBuilder var buttons: () -> Buttons

    var body: some View {
        NavigationStack {
            ScrollView { VStack(alignment: .leading, spacing: 16) { content() }.padding(16) }
                .safeAreaInset(edge: .bottom) {
                    HStack(spacing: 12) { buttons() }.padding(16).background(.bar)
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
    }
}

private struct BodyIntroPage: View {
    @ObservedObject var model: BodyCaptureModel
    let cancel: () -> Void

    var body: some View {
        BodyPage(title: "Body Check-In", cancel: cancel) {
            Text("Five photos from the front and five from the side. Turn the sound up: once you've started, just follow the voice.")
                .foregroundStyle(.secondary)
            Card {
                tip("iphone", "Stand the phone upright", "Straight up, not leaning back, about waist high and 2 to 3 metres from where you'll stand. Leave it there for both views.")
                Divider()
                tip("tshirt", "Wear fitted clothes", "Loose ones are measured as if they were you. Wear the same each time.")
                Divider()
                tip("sun.max", "Same place, light and time of day", "A plain wall behind you works best, clear of door handles and furniture, with nobody else in view.")
                Divider()
                tip("figure.arms.open", "Arms well away from your sides", "Leave a gap all the way down to your hands, with your feet slightly apart. For the side photos, let your arms hang straight down, with your hands on the sides of your thighs.")
            }
            Card {
                Text("Camera").font(.headline)
                Picker("Camera", selection: $model.frontCamera) {
                    Text("Front").tag(true)
                    Text("Back").tag(false)
                }
                .pickerStyle(.segmented)
                Text(model.frontCamera ? "The screen faces you, so you can see yourself." : "Sharper, but the screen faces away. Go by the voice.")
                    .font(.footnote).foregroundStyle(.secondary)
                if model.muted { Toggle("Spoken instructions", isOn: Binding(get: { !model.muted }, set: { model.muted = !$0 })) }
            }
            Label("Photos are measured on this iPhone and stay on it.", systemImage: "lock.fill")
                .font(.footnote).foregroundStyle(.secondary)
        } buttons: {
            Button("Start") { model.begin() }.buttonStyle(PillButtonStyle(colour: PillButtonStyle.green))
        }
    }

    private func tip(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.green).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BodyCapturePage: View {
    @ObservedObject var model: BodyCaptureModel
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("Cancel", action: cancel).buttonStyle(.bordered).tint(.white)
                Spacer()
                Button { model.muted.toggle() } label: { Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") }
                    .buttonStyle(.bordered).tint(.white)
                    .accessibilityLabel(model.muted ? "Turn voice on" : "Mute voice")
            }
            .padding(.horizontal, 16)
            picture
            VStack(spacing: 8) {
                // Read from across the room.
                Text(note).font(.title2.bold()).multilineTextAlignment(.center).minimumScaleFactor(0.6)
                HStack(spacing: 8) {
                    Text(viewName).font(.headline).foregroundStyle(.secondary)
                    ForEach(0..<BodyCaptureModel.shotsPerView, id: \.self) { i in
                        Image(systemName: i < model.taken ? "checkmark.circle.fill" : "circle").foregroundStyle(i < model.taken ? Color.green : Color.secondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(viewName) photos: \(model.taken) of \(BodyCaptureModel.shotsPerView)")
            }
            // The same height for every message, so the picture keeps its size.
            .frame(maxWidth: .infinity, minHeight: 96)
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
        .background(Color.black.ignoresSafeArea())
        .overlay { if model.flash { Color.white.opacity(0.7).ignoresSafeArea() } }
    }

    private var viewName: String { model.view == .front ? "Front" : "Side" }

    /// The whole picture, with the last check-in's outline over the person.
    private var picture: some View {
        GeometryReader { g in
            let rect = AVMakeRect(aspectRatio: model.picture, insideRect: CGRect(origin: .zero, size: g.size))
            ZStack {
                preview.frame(width: rect.width, height: rect.height)
                if model.stage == .capturing, let outline = model.outline {
                    BodyGuide(outline: outline, place: model.place, mirrored: mirrored)
                        .stroke(.white.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        .animation(.linear(duration: 0.25), value: model.place)
                }
                RoundedRectangle(cornerRadius: 4).strokeBorder(model.good ? Color.green : Color.white.opacity(0.3), lineWidth: 4)
                if let n = model.countdown {
                    Text("\(n)").font(.system(size: 180, weight: .bold, design: .rounded)).foregroundStyle(.white).shadow(radius: 12)
                }
                if model.stage == .measuring {
                    ProgressView("Measuring").controlSize(.large).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
        }
        .accessibilityHidden(true)
    }

    private var note: String {
        model.interrupted ? "The camera is paused. It carries on by itself." : model.message
    }

    #if targetEnvironment(simulator)
    private var mirrored: Bool { false }
    @ViewBuilder private var preview: some View {
        if let i = model.pretend { Image(uiImage: i).resizable().scaledToFit() } else { Color.black }
    }
    #else
    /// The front camera's preview works like a mirror.
    private var mirrored: Bool { model.frontCamera }
    private var preview: some View { BodyPreview(camera: model.camera) }
    #endif
}

private struct BodyReviewPage: View {
    let result: BodyResult
    let retake: () -> Void
    let use: () -> Void
    let cancel: () -> Void

    var body: some View {
        BodyPage(title: "Your Check-In", cancel: cancel) {
            if result.front != nil || result.side != nil {
                Card {
                    HStack(spacing: 24) {
                        if let o = result.front { figure(o, "Front") }
                        if let o = result.side { figure(o, "Side") }
                    }
                    .frame(maxWidth: .infinity)
                    Text("If a hand, a foot or anything around you spoils the shape, take the photos again.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Card {
                ForEach(BodyPart.listed { result.sizes[$0] != nil }) { part in
                    if let s = result.sizes[part] {
                        LabeledContent(part.name) { Text(String(format: "%.1f cm", s.cm)).monospacedDigit().foregroundStyle(.primary) }
                    }
                }
                if let f = result.bodyFat {
                    Divider()
                    LabeledContent("Body fat, roughly") { Text(String(format: "%.0f–%.0f%%", f.low, f.high)).monospacedDigit().foregroundStyle(.primary) }
                }
            }
            Text("Estimates from photos, at the level of your tape where you have measured within three days. How they change between check-ins says more than the figures themselves.")
                .font(.footnote).foregroundStyle(.secondary)
        } buttons: {
            Button("Retake", action: retake).buttonStyle(PillButtonStyle(colour: PillButtonStyle.red))
            Button("Use", action: use).buttonStyle(PillButtonStyle(colour: PillButtonStyle.green))
        }
    }

    private func figure(_ o: BodyOutline, _ name: String) -> some View {
        VStack(spacing: 6) {
            BodyGuide(outline: o, place: BodyPlace(x: 0.5, feet: 0.98, tall: 0.95), mirrored: false)
                .fill(Color.green.opacity(0.25), style: FillStyle(eoFill: true))
                .overlay(BodyGuide(outline: o, place: BodyPlace(x: 0.5, feet: 0.98, tall: 0.95), mirrored: false).stroke(.green, lineWidth: 1.5))
                .frame(width: 130, height: 230)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) outline")
    }
}

private struct BodyFailedPage: View {
    let why: String
    let retry: () -> Void
    let cancel: () -> Void

    var body: some View {
        BodyPage(title: "Body Check-In", cancel: cancel) {
            ContentUnavailableView("That Didn't Work", systemImage: "camera.metering.unknown", description: Text(why))
        } buttons: {
            Button("Try Again", action: retry).buttonStyle(PillButtonStyle(colour: PillButtonStyle.green))
        }
    }
}

private struct BodyDeniedPage: View {
    let cancel: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        BodyPage(title: "Body Check-In", cancel: cancel) {
            ContentUnavailableView("No Camera Access", systemImage: "camera.fill",
                                   description: Text("A check-in needs the camera. Turn it on in Settings, under Walking Pad. The photos stay on this iPhone."))
        } buttons: {
            Button("Open Settings") {
                if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) }
            }
            .buttonStyle(PillButtonStyle(colour: PillButtonStyle.green))
        }
    }
}

/// An outline, put where the person is in the picture.
private struct BodyGuide: Shape {
    let outline: BodyOutline
    var place: BodyPlace
    let mirrored: Bool

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(place.x, AnimatablePair(place.feet, place.tall)) }
        set { place = BodyPlace(x: newValue.first, feet: newValue.second.first, tall: newValue.second.second) }
    }

    func path(in r: CGRect) -> Path {
        let tall = place.tall * r.height
        let middle = (mirrored ? 1 - place.x : place.x) * r.width
        var p = Path()
        for ring in outline.rings where ring.count > 2 {
            p.addLines(ring.map { CGPoint(x: r.minX + middle + (mirrored ? -$0.x : $0.x) * tall, y: r.minY + place.feet * r.height - $0.y * tall) })
            p.closeSubpath()
        }
        return p
    }
}
