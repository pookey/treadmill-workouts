import AVFoundation
import Foundation
import PadKit
import SwiftUI
import WatchKit

/// Taps on the wrist for the cues, whoever runs the workout.
@MainActor
enum WristTaps {
    /// A light click at 3, 2 and 1 seconds before a step, a strong tap when it starts, and a rising or
    /// falling one to speed up or ease off.
    static func play(_ cues: [Cue]) {
        guard UserDefaults.standard.object(forKey: WorkoutManager.hapticsKey) as? Bool ?? true else { return }
        // One tap at a time: two at once would blur into one anyway. The step change matters most.
        var step = false, countdown = false
        var hint: PaceHint?
        for c in cues {
            switch c {
            case .stepStarted: step = true
            case .countdown: countdown = true
            case let .nudge(h): hint = h
            case .say: break
            }
        }
        let device = WKInterfaceDevice.current()
        if step { device.play(.notification); return }
        switch hint {
        case .faster?: device.play(.directionUp)
        case .slower?: device.play(.directionDown)
        case .onPace?: device.play(.success)
        case nil: if countdown { device.play(.click) }
        }
    }
}

/// The cues for a workout the Watch runs itself: taps, and a voice through your headphones or the speaker.
///
/// With the wrist down the app is in the background. There watchOS lets it speak only while its workout
/// session runs and with the audio background mode
/// (https://developer.apple.com/documentation/healthkit/running-workout-sessions).
@MainActor
final class WatchCues: NSObject, CueOutput {
    static let shared = WatchCues()
    nonisolated static let voiceKey = "cueVoice"

    private let synth = AVSpeechSynthesizer()
    private var release: Task<Void, Never>?
    /// Lines said or waiting to be.
    private var talking = 0

    private override init() {
        super.init()
        synth.delegate = self
    }

    private var voice: Bool { UserDefaults.standard.object(forKey: Self.voiceKey) as? Bool ?? true }

    func play(_ cues: [Cue], workout: Workout) {
        WristTaps.play(cues)
        guard voice else { return }
        for c in cues {
            switch c {
            case let .say(text): say(text)
            case let .nudge(hint): say(CuePlanner.spoken(hint))
            case let .stepStarted(i): if i >= workout.steps.count { say("Workout complete") }
            case .countdown: break
            }
        }
    }

    /// Something to know outside the workout's own cues.
    func announce(_ text: String) { if voice { say(text) } }

    /// Waits until it has said everything, but not for long. When the workout session ends, a voice in the
    /// background is cut off.
    func finishTalking() async {
        for _ in 0..<60 where talking > 0 { try? await Task.sleep(for: .milliseconds(100)) }
        talking = 0
    }

    func stop() { synth.stopSpeaking(at: .immediate) }

    /// Turns other audio down only while it's talking. Not the long-form policy, which wants headphones.
    private func say(_ text: String) {
        release?.cancel()
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
        talking += 1
        synth.speak(AVSpeechUtterance(string: text))
    }

    private func spoke() {
        talking = max(0, talking - 1)
        release?.cancel()
        release = Task {
            try? await Task.sleep(for: .seconds(0.5))
            guard !Task.isCancelled, !synth.isSpeaking else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

extension WatchCues: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.spoke() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.spoke() }
    }
}

/// The next step and your pace, said aloud on a run the Watch leads.
struct VoiceToggle: View {
    @AppStorage(WatchCues.voiceKey) private var voice = true

    var body: some View {
        Toggle("Voice outside", isOn: $voice).font(.footnote)
    }
}
