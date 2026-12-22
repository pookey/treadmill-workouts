import Foundation
import PadKit

/// A hands-off check of the belt code on the real pad (or the simulated one). THE BELT MOVES: nobody may be on it.
///
///     open -n --env WALKINGPAD_BELT_CHECK=/tmp/belt.txt "/Applications/Walking Pad.app"
///
/// Runs the workout runner through starts, speed changes, pauses at awkward moments, a dropped connection and
/// step-off, at 4 km/h at most, writes what happened to the file, and quits with the belt stopped.
@MainActor
enum BeltCheck {
    private static var started = false

    static func runIfAsked(_ model: AppModel) {
        guard !started, let path = ProcessInfo.processInfo.environment["WALKINGPAD_BELT_CHECK"] else { return }
        started = true
        Task {
            let log = Log(url: URL(fileURLWithPath: path))
            await run(pad: model.pad, log: log)
            // Only the pad can say that the belt has stopped. Without a connection it may still be running.
            let pad = model.pad
            var told = false
            while true {
                if pad.connected {
                    try? await pad.stop()
                    if await wait(3, { stopped(pad) }) { break }
                }
                if !told {
                    told = true
                    log.line("FAIL  CAN'T CONFIRM THE BELT HAS STOPPED. Stop it with the remote. Still trying…")
                }
                try? await Task.sleep(for: .seconds(1))
            }
            log.line("The belt is stopped. \(log.failures) failed.")
            log.line("END")
            exit(0)
        }
    }

    @MainActor private final class Log {
        let url: URL
        let t0 = Date()
        var text = ""
        var failures = 0
        init(url: URL) { self.url = url }
        func line(_ s: String) {
            text += String(format: "%7.1f  ", Date().timeIntervalSince(t0)) + s + "\n"
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            line((ok ? "ok    " : "FAIL  ") + what)
        }
    }

    private final class NoHeartRate: HeartRateSource { var current: Int? { nil } }
    private final class NoCues: CueOutput {
        func play(_ cues: [Cue], workout: Workout) {}
        func stop() {}
    }
    private final class NoLink: SessionLink {
        let deviceName = "Belt check"
        let peerName: String? = nil
        var pairedName: String? { nil }
        func pairingChanged() {}
        func send(_ m: LiveMessage) {}
        var onMessage: ((LiveMessage) -> Void)?
        var onPeerChange: (() -> Void)?
    }

    private static func wait(_ seconds: Double, _ pred: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if pred() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return pred()
    }

    /// Connected, and the pad says so. (With no connection its data reads zero, which means nothing.)
    private static func stopped(_ pad: PadClient) -> Bool { pad.connected && !pad.data.moving && !pad.starting }

    private static func run(pad: PadClient, log: Log) async {
        guard await wait(60, { pad.connected }) else {
            log.check(false, "pad connects")
            log.line("Nothing was started. END")
            exit(1)
        }
        log.check(true, "pad connected" + (pad.simulated ? " (simulated)" : ""))
        try? await Task.sleep(for: .seconds(4))
        log.line("      limit \(pad.maxSpeedKmh) km/h now, \(pad.topSpeedKmh) at most")
        guard !pad.data.moving else { log.check(false, "belt at rest to begin with"); return }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("belt-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func runner(_ steps: [Step]) -> WorkoutRunner {
            let r = WorkoutRunner(workout: Workout(name: "Belt check", steps: steps), pad: pad, hr: NoHeartRate(), link: NoLink(),
                                  cues: NoCues(), outDir: dir)
            r.stepOff = nil
            return r
        }
        func at(_ v: Double) -> Bool { abs(pad.data.speedKmh - v) < 0.06 }

        // 1. Speeds, then a pause while a speed change is on its way.
        var r = runner([Step(20, 2), Step(300, 4)])
        await r.start()
        log.check(r.state == .running, "starts \(r.message)")
        log.check(await wait(10) { at(2) }, "reaches 2 km/h")
        log.check(await wait(25) { at(4) }, "reaches 4 km/h in the next step (clock \(Int(r.clock)) s)")
        r.adjust(up: false)
        var t = Date()
        await r.pause()
        log.check(stopped(pad) && r.state == .paused, String(format: "pause during a speed change: stopped in %.1f s", Date().timeIntervalSince(t)))
        try? await Task.sleep(for: .seconds(6))
        log.check(stopped(pad), "stays stopped")

        // 2. A pause during the 3-2-1 countdown, then resume.
        let starting = Task { await r.start() }
        try? await Task.sleep(for: .seconds(2))
        t = Date()
        await r.pause()
        await starting.value
        log.check(stopped(pad) && r.state == .paused, String(format: "pause during the countdown: stopped in %.1f s", Date().timeIntervalSince(t)))
        try? await Task.sleep(for: .seconds(8))
        log.check(stopped(pad), "doesn't start late")
        await r.start()
        log.check(r.state == .running, "resumes \(r.message)")

        // 3. Bluetooth drops with the belt running.
        log.check(await wait(10) { pad.data.speedKmh > 3 }, "back up to speed")
        pad.reconnect()
        log.check(await wait(10) { r.state == .error }, "notices the pad has gone")
        t = Date()
        let back = await wait(60) { r.state == .paused && stopped(pad) }
        log.check(back, String(format: "reconnects and stops the belt: %.1f s", Date().timeIntervalSince(t)))
        guard back else { return }  // no more starts; the caller keeps trying to stop it
        try? await Task.sleep(for: .seconds(6))
        log.check(stopped(pad) && pad.trainingState != R3.trainingRunning, "really stopped")
        await r.end()
        log.check(r.state == .done && r.savedURL != nil, "finishes and saves \(r.message)")

        // 4. Free walk with the speed buttons, and nobody on the belt.
        r = WorkoutRunner(workout: .freeWalk(startKmh: 2), pad: pad, hr: NoHeartRate(), link: NoLink(), cues: NoCues(), outDir: dir)
        r.stepOff = nil
        await r.start()
        log.check(await wait(10) { at(2) }, "free walk at 2 km/h")
        r.adjust(up: true)
        r.adjust(up: true)
        log.check(await wait(10) { at(3) }, "+ + takes it to 3")
        r.adjust(up: false)
        log.check(await wait(10) { at(2.5) }, "− back to 2.5")
        var off = WorkoutRunner.StepOff()
        off.neverOn = 25
        r.stepOff = off
        log.check(await wait(40) { r.state == .paused && stopped(pad) }, "pauses with nobody on: \(r.message)")
        await r.end()
        log.check(r.state == .done && stopped(pad), "ends stopped")
    }
}
