import AVFoundation
import Foundation
import PadKit
import SwiftUI

/// Plays workout cues on the device that runs the workout: a short beep at 3, 2 and 1 seconds before each
/// step, a higher one as the step starts, and a spoken "Next: …" line. Each can be switched off.
/// (The Apple Watch taps on its own, from the status it gets; see WorkoutManager.)
@MainActor
final class CuePlayer: NSObject {
    static let shared = CuePlayer()

    nonisolated static let beepsKey = "cueBeeps"
    nonisolated static let speechKey = "cueSpeech"

    private let synth = AVSpeechSynthesizer()
    private var tick: AVAudioPlayer?
    private var go: AVAudioPlayer?
    #if os(iOS)
    private var releaseAudio: Task<Void, Never>?
    #endif

    private override init() {
        UserDefaults.standard.register(defaults: [CuePlayer.beepsKey: true, CuePlayer.speechKey: true])
        super.init()
        synth.delegate = self
        tick = try? AVAudioPlayer(data: Self.tone(hz: 880, seconds: 0.12))
        go = try? AVAudioPlayer(data: Self.tone(hz: 1320, seconds: 0.35))
        tick?.prepareToPlay()
        go?.prepareToPlay()
    }

    var beeps: Bool { UserDefaults.standard.bool(forKey: Self.beepsKey) }
    var speech: Bool { UserDefaults.standard.bool(forKey: Self.speechKey) }

    func play(_ cues: [Cue], workout: Workout) {
        for c in cues {
            switch c {
            case .countdown:
                if beeps { beep(tick) }
            case let .stepStarted(i):
                if beeps { beep(go) }
                if i >= workout.steps.count, speech { say("Workout complete") }
            case let .say(text):
                if speech { say(text) }
            }
        }
    }

    /// Stops anything still being said (the workout ended or was closed).
    func stop() {
        synth.stopSpeaking(at: .immediate)
    }

    private func beep(_ p: AVAudioPlayer?) {
        guard let p else { return }
        holdAudio(for: p.duration + 0.3)
        p.currentTime = 0
        p.play()
    }

    private func say(_ text: String) {
        holdAudio(for: nil)
        let u = AVSpeechUtterance(string: text)
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        synth.speak(u)
    }

    // MARK: Audio session (iPhone): duck music only while a cue plays.

    private func holdAudio(for seconds: Double?) {
        #if os(iOS)
        releaseAudio?.cancel()
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
        if let seconds { scheduleRelease(after: seconds) }
        #endif
    }

    fileprivate func spoke() {
        #if os(iOS)
        if !synth.isSpeaking { scheduleRelease(after: 0.5) }
        #endif
    }

    #if os(iOS)
    private func scheduleRelease(after seconds: Double) {
        releaseAudio?.cancel()
        releaseAudio = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, !self.synth.isSpeaking,
                  self.tick?.isPlaying != true, self.go?.isPlaying != true else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
    #endif

    /// A mono 16-bit WAV of a sine tone with short fades, so it doesn't click.
    static func tone(hz: Double, seconds: Double, rate: Int = 44100) -> Data {
        let n = Int(Double(rate) * seconds)
        let fade = Double(rate) * 0.01
        var pcm = Data(capacity: n * 2)
        for i in 0..<n {
            let env = min(1, Double(i) / fade, Double(n - i) / fade)
            let v = Int16(sin(2 * .pi * hz * Double(i) / Double(rate)) * env * 0.6 * Double(Int16.max))
            withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) }
        }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count))
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count))
        d.append(pcm)
        return d
    }
}

extension CuePlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.spoke() }
    }
}

/// The cue switches, for the workout list's settings row (Mac and iPhone).
struct CueSettings: View {
    @AppStorage(CuePlayer.beepsKey) private var beeps = true
    @AppStorage(CuePlayer.speechKey) private var speech = true

    var body: some View {
        Menu {
            Toggle("3-2-1 beeps before each step", isOn: $beeps)
            Toggle("Spoken \"Next: …\" cues", isOn: $speech)
        } label: {
            Label("Cues", systemImage: beeps || speech ? "speaker.wave.2" : "speaker.slash")
        }
        .fixedSize()
        .help("Beeps and spoken cues before each step. The Watch's taps are switched on the Watch.")
    }
}
