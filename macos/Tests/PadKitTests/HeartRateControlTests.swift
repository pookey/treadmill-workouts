import XCTest
@testable import PadKit

final class HeartRateControlTests: XCTestCase {
    /// A simple heart: steady-state HR rises with speed, and HR moves towards it with a 40 s lag.
    private func simulate(_ c: inout HeartRateControl, from t0: Int = 0, seconds: Int, hrAt: (Double) -> Double,
                          startHR: Double = 80,
                          check: (HeartRateControl.Status, Double, Double) -> Void = { _, _, _ in }) -> Double {
        var hr = startHR
        var last = c.speed
        for s in t0..<(t0 + seconds) {
            hr += (hrAt(c.speed) - hr) / 40
            let v = c.update(t: Double(s), hr: Int(hr.rounded()))
            check(c.status, v, v - last)
            last = v
        }
        return hr
    }

    func testReachesAndHoldsZone() {
        let cfg = HeartRateControl.Config(low: 120, high: 133, minKmh: 2, maxKmh: 8, maxHR: 185)
        var c = HeartRateControl(config: cfg, startKmh: 4.0)
        var inZoneLate = 0, lateSamples = 0
        let hr = simulate(&c, seconds: 1800, hrAt: { 60 + 11 * $0 }) { _, v, d in
            XCTAssertLessThanOrEqual(v, 8.0)
            XCTAssertGreaterThanOrEqual(v, 2.0)
            XCTAssertLessThanOrEqual(d, 0.3 + 1e-9, "speeds up gently")
            XCTAssertGreaterThanOrEqual(d, -1.0 - 1e-9)
        }
        // Steady state for this heart: 60 + 11 v in 120–133 → v ≈ 5.5–6.6.
        XCTAssertGreaterThanOrEqual(hr, 120)
        XCTAssertLessThanOrEqual(hr, 133)
        XCTAssert((5.4...6.7).contains(c.speed), "\(c.speed)")
        // And it stays there.
        _ = simulate(&c, from: 1800, seconds: 600, hrAt: { 60 + 11 * $0 }, startHR: hr) { status, _, _ in
            lateSamples += 1
            if status == .inZone { inZoneLate += 1 }
        }
        XCTAssertGreaterThan(Double(inZoneLate) / Double(lateSamples), 0.8)
    }

    func testRespectsTopSpeed() {
        let cfg = HeartRateControl.Config(low: 150, high: 165, minKmh: 2, maxKmh: 6, maxHR: 185)
        var c = HeartRateControl(config: cfg, startKmh: 5)
        _ = simulate(&c, seconds: 1200, hrAt: { 60 + 11 * $0 })
        XCTAssertEqual(c.speed, 6.0)
        XCTAssertEqual(c.status, .atTopSpeed)
        XCTAssertEqual(HeartRateControl(config: cfg, startKmh: 15).speed, 6.0, "start speed is capped too")
    }

    func testSlowsDownFastOverSafetyLimit() {
        let cfg = HeartRateControl.Config(low: 120, high: 133, minKmh: 2, maxKmh: 12, maxHR: 180)
        var c = HeartRateControl(config: cfg, startKmh: 9)
        for s in 0..<20 { c.update(t: Double(s), hr: 150) }
        XCTAssertEqual(c.status, .tooHigh)
        XCTAssertLessThanOrEqual(c.speed, 7.0, "dropped 1 km/h at least twice in 20 s")
    }

    func testHoldsThenWalksWithoutHeartRate() {
        let cfg = HeartRateControl.Config(low: 120, high: 133, minKmh: 2, maxKmh: 12)
        var c = HeartRateControl(config: cfg, startKmh: 7)
        for s in 0..<20 { c.update(t: Double(s), hr: 126) }
        let v = c.speed
        for s in 20..<78 { c.update(t: Double(s), hr: nil) }
        XCTAssertEqual(c.speed, v, "holds the speed for a minute")
        XCTAssertEqual(c.status, .noHeartRate)
        for s in 78..<200 { c.update(t: Double(s), hr: nil) }
        XCTAssertEqual(c.speed, 4, "then eases down to a walk")
        var fresh = HeartRateControl(config: cfg, startKmh: 7)
        for s in 0..<50 { fresh.update(t: Double(s), hr: nil) }
        XCTAssertEqual(fresh.speed, 7)
        XCTAssertEqual(fresh.status, .waiting)
        for s in 50..<200 { fresh.update(t: Double(s), hr: nil) }
        XCTAssertEqual(fresh.speed, 4)
        var slow = HeartRateControl(config: cfg, startKmh: 3)
        for s in 0..<300 { slow.update(t: Double(s), hr: nil) }
        XCTAssertEqual(slow.speed, 3, "never speeds up")
    }

    func testWaitsWhileHeartRateClimbs() {
        let cfg = HeartRateControl.Config(low: 120, high: 133, minKmh: 2, maxKmh: 12)
        var c = HeartRateControl(config: cfg, startKmh: 5)
        // Below the zone but rising 1 bpm/s: don't speed up yet.
        for s in 0..<60 { c.update(t: Double(s), hr: 60 + s) }
        XCTAssertEqual(c.speed, 5)
    }

    func testAdoptsRemoteChange() {
        let cfg = HeartRateControl.Config(low: 120, high: 133, minKmh: 2, maxKmh: 7)
        var c = HeartRateControl(config: cfg, startKmh: 5)
        c.adopt(6.5, at: 10)
        XCTAssertEqual(c.speed, 6.5)
        c.adopt(9, at: 20)
        XCTAssertEqual(c.speed, 7, "never adopts a speed above the cap")
    }

    func testWorkoutAndStartSpeed() {
        let zone = FitnessTest.Zone(name: "Z2 Endurance", low: 120, high: 133)
        let w = HeartRateWorkout.make(zoneIndex: 1, zone: zone, minutes: 30, startKmh: 6.2, maxKmh: 8)
        XCTAssertEqual(w.steps.map(\.label), ["Warm up", HeartRateWorkout.stepLabel, "Cool down"])
        XCTAssertEqual(w.steps[1].duration, 1800)
        XCTAssertEqual(w.steps[0].speedEnd, 5.0)
        XCTAssertEqual(w.zone(6.2, step: 1), 2, "the heart-rate part shows the heart-rate zone")
        XCTAssertEqual(w.zone(at: 600, kmh: 3.0), 2, "whatever speed heart rate has set")
        XCTAssertEqual(w.zone(at: 150), 1, "warm-up shows zone 1")
        XCTAssertEqual(w.zone(w.steps[2].speedFrom, step: 2), 1)
        let plain = Workout(name: "x", steps: [Step(60, 3), Step(60, 6)])
        XCTAssertEqual(plain.zone(at: 90), plain.zone(6))
        XCTAssertEqual(w.clamped(min: 1, max: 6).heartRateZone, 2)
        XCTAssertEqual(HeartRateWorkout.startSpeed(zoneIndex: 1, zone: zone, test: nil), 4.5)
        let stages = [5.0, 6.0, 7.0, 8.0].map { FitnessTest.Stage(kmh: $0, heartRate: 60 + 10 * $0, vo2: 0) }
        let test = FitnessTest.Result(date: Date(), mode: .submaximal, age: 40, restingHR: nil, maxHR: 180,
                                      maxHRMeasured: false, vo2max: nil, fitR2: nil, thresholdKmh: nil, peakKmh: 8,
                                      stages: stages, hrZones: [], notes: [])
        // Mid-zone 126.5 bpm → 6.65 km/h, started 0.5 lower.
        XCTAssertEqual(HeartRateWorkout.startSpeed(zoneIndex: 1, zone: zone, test: test), 6.2, accuracy: 0.051)
    }

    // MARK: - Zone matcher

    /// A slower heart: it follows speed within a minute or two, then drifts up for another 20 minutes.
    /// Returns when it first reached the zone, how long it was in it, the peak, and the speeds.
    private func match(_ cfg: HeartRateControl.Config, minutes: Int, on: Bool = true, base: Double, perKmh: Double = 11, drift: Double,
                       startHR: Double) -> (reached: Int?, inZone: Int, peak: Double, speeds: [Double]) {
        var fast = startHR, slow = 0.0, reached: Int?, inZone = 0, peak = 0.0, speeds: [Double] = []
        var c = HeartRateControl(config: cfg, startKmh: HeartRateControl.matchingStart(cfg, hr: Int(startHR)))
        for s in 0..<(minutes * 60) {
            let v = on ? c.speed : cfg.plannedKmh!
            fast += (base + perKmh * v - fast) / 50
            slow += (drift - slow) / 500
            let hr = fast + slow + 1.5 * sin(Double(s) / 7)  // and it's never quite steady
            if on { c.update(t: Double(s), hr: Int(hr.rounded())) }
            if hr >= Double(cfg.low), reached == nil { reached = s }
            if hr >= Double(cfg.low), hr <= Double(cfg.high) { inZone += 1 }
            peak = max(peak, hr)
            speeds.append(v)
        }
        return (reached, inZone, peak, speeds)
    }

    private func easy(_ planned: Double = 8, top: Double = 12) -> HeartRateControl.Config {
        .matching(low: 125, high: 139, plannedKmh: planned, minKmh: 4.5, topKmh: top, maxHR: 185)
    }

    func testMatcherReachesTheZoneSoonerWithoutOvershooting() {
        // At a steady 8.0 this heart ends mid-zone, after a long climb.
        let steady = match(easy(), minutes: 40, on: false, base: 28, drift: 17, startHR: 90)
        let matched = match(easy(), minutes: 40, base: 28, drift: 17, startHR: 90)
        XCTAssertLessThan(try XCTUnwrap(matched.reached), try XCTUnwrap(steady.reached) * 2 / 3)
        XCTAssertGreaterThan(matched.inZone, steady.inZone + 180)
        XCTAssertLessThanOrEqual(matched.peak, 141)
        XCTAssertLessThanOrEqual(matched.speeds.max()!, 8.8, "never far from the plan")
        XCTAssertEqual(matched.speeds.last!, 8.0, accuracy: 0.31, "and back near it at the end")
    }

    func testMatcherSlowsWhenThePlanIsTooFast() {
        let steady = match(easy(), minutes: 40, on: false, base: 45, drift: 17, startHR: 95)
        let matched = match(easy(), minutes: 40, base: 45, drift: 17, startHR: 95)
        XCTAssertGreaterThan(steady.peak, 145)
        XCTAssertLessThan(matched.peak, 143)
        XCTAssertGreaterThan(matched.inZone, 30 * 60)
        XCTAssertLessThan(matched.speeds.last!, 8)
    }

    func testMatcherChangesSpeedGently() {
        let v = match(easy(), minutes: 40, base: 28, drift: 17, startHR: 90).speeds
        let changes = zip(v, v.dropFirst()).filter { $0 != $1 }
        XCTAssertLessThan(changes.count, 25)
        XCTAssert(changes.allSatisfy { abs($1 - $0) <= 0.31 })
    }

    func testMatcherLimits() {
        XCTAssertEqual(easy(8).maxKmh, 9.6, accuracy: 0.001)
        XCTAssertEqual(easy(8, top: 8.2).maxKmh, 8.2)
        XCTAssertEqual(easy(6).maxKmh, 6.2, "a walk stays a walk")
        XCTAssertEqual(HeartRateControl.matchingStart(easy(8), hr: 130), 8, "already in the zone")
        XCTAssertEqual(HeartRateControl.matchingStart(easy(8), hr: nil), 8, "no heart rate: as planned")
        // Threshold: heart rate well below the zone never makes it faster than planned.
        let t = HeartRateControl.Config.matching(low: 155, high: 170, plannedKmh: 10, minKmh: 4.5, topKmh: 12, maxHR: 185, easeOffOnly: true)
        XCTAssertEqual(match(t, minutes: 20, base: 20, drift: 5, startHR: 120).speeds.max(), 10)
        XCTAssertLessThan(match(t, minutes: 20, base: 60, drift: 15, startHR: 150).speeds.last!, 10)
    }

    func testMatcherKeepsToThePlanWithoutHeartRate() {
        var c = HeartRateControl(config: easy(), startKmh: 8.8)
        for s in 0..<20 { c.update(t: Double(s), hr: 110) }
        for s in 20..<200 { c.update(t: Double(s), hr: nil) }
        XCTAssertEqual(c.speed, 8, "back to the planned speed, not a walk")
    }

    func testMatcherRespectsYourOwnChanges() {
        var c = HeartRateControl(config: easy(), startKmh: 8.8)
        for s in 0..<30 { c.update(t: Double(s), hr: 110) }
        c.adopt(7.5, at: 30)
        for s in 30..<600 { c.update(t: Double(s), hr: 112) }
        XCTAssertEqual(c.speed, 7.5, "you slowed down, so it doesn't speed back up")
        c.adopt(9, at: 600)
        for s in 600..<1200 { c.update(t: Double(s), hr: min(134, 112 + (s - 600) / 20)) }
        XCTAssertEqual(c.speed, 9, "you sped up and are in the zone, so it stays")
    }

    /// With the matcher, a slow heart gets its 25 minutes in zone 2 well before the limit ends the step.
    func testMatcherReachesATimeInZoneGoal() {
        var goal = ZoneGoal(zone: 2, low: 125, high: 139, step: 0, plannedSeconds: 1500)
        XCTAssertEqual(goal.maxSeconds, 2400)
        let cfg = easy()
        var c = HeartRateControl(config: cfg, startKmh: HeartRateControl.matchingStart(cfg, hr: 90))
        var fast = 90.0, slow = 0.0, s = 0
        while goal.left > 0, s < 3000 {
            s += 1
            fast += (28 + 11 * c.speed - fast) / 50
            slow += (17 - slow) / 500
            let hr = Int((fast + slow + 1.5 * sin(Double(s) / 7)).rounded())
            c.update(t: Double(s), hr: hr)
            goal.advance(1, into: Double(s), hr: hr)
        }
        XCTAssertEqual(goal.inZone, 1500, accuracy: 1)
        XCTAssertGreaterThan(s, 1500 + 60)
        XCTAssertLessThan(s, 2100)
    }
}
