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
}
