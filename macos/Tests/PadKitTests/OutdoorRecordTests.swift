import XCTest
@testable import PadKit

/// Recordings of runs outside: the FIT file, the crash-safe journal and the session file. The places are made up,
/// in the sea around 0, 0.
final class OutdoorRecordTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_766_000_000)

    private func activity(outdoor: Bool = true) -> Fit.Activity {
        var a = Fit.Activity(start: t0)
        a.outdoor = outdoor
        a.samples = (0...600).map { (i: Int) -> Fit.Sample in
            let t = t0.addingTimeInterval(Double(i))
            // South-west, through 0, 0, below sea level at first.
            let p = GeoPoint(t: t, lat: 0.003 - Double(i) * 0.0000123456, lon: 0.003 - Double(i) * 0.00001, alt: Double(i) / 10 - 20, hAcc: 4.567, vAcc: 6)
            return Fit.Sample(time: t, distanceM: Double(i) * 3, speedKmh: 10.8, cadenceSpm: 160, heartRate: 150, place: outdoor ? p : nil)
        }
        a.timerSeconds = 600
        return a
    }

    func testFitKeepsTheRoute() throws {
        var a = activity()
        a.samples[5].place = nil
        a.samples[6].place?.hAcc = -1
        a.samples[7].place?.vAcc = -1
        a.samples[8].place?.lat = -1 / Fit.semicircles  // all ones in the file, but not "no value"
        a.samples[9].place?.lon = 180
        let back = try XCTUnwrap(Fit.decode(Fit.encode(a)))
        XCTAssertTrue(back.outdoor)
        XCTAssertEqual(back.samples.count, 601)
        for i in [0, 100, 300, 600] {
            let p = try XCTUnwrap(back.samples[i].place), q = try XCTUnwrap(a.samples[i].place)
            XCTAssertEqual(p.lat, q.lat, accuracy: 1e-7); XCTAssertEqual(p.lon, q.lon, accuracy: 1e-7)
            XCTAssertEqual(p.alt, q.alt, accuracy: 0.11)
            XCTAssertGreaterThanOrEqual(p.vAcc, 0)
        }
        XCTAssertLessThan(try XCTUnwrap(back.samples[600].place).lat, 0)
        XCTAssertNil(back.samples[5].place)
        XCTAssertNil(back.samples[6].place)
        XCTAssertEqual(try XCTUnwrap(back.samples[7].place).vAcc, -1)
        XCTAssertEqual(try XCTUnwrap(back.samples[8].place).lat, -1 / Fit.semicircles, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(back.samples[9].place).lon, 180, accuracy: 1e-6)
        XCTAssertEqual(back.samples[300].heartRate, 150)
        XCTAssertNil(back.samples[300].inclinePct)
    }

    func testTreadmillFitHasNoPlaces() throws {
        let file = [UInt8](Fit.encode(activity(outdoor: false)))
        let back = try XCTUnwrap(Fit.decode(Data(file)))
        XCTAssertFalse(back.outdoor)
        XCTAssertNil(back.samples[0].place)
        // The definition of a record (message 20): the same six fields as ever.
        let def: [UInt8] = [0, 0, 20, 0, 6, 253, 4, 0x86, 5, 4, 0x86, 6, 2, 0x84, 4, 1, 2, 3, 1, 2, 9, 2, 0x83]
        XCTAssertTrue(file.indices.contains { file[$0...].starts(with: def) })
    }

    func testJournalKeepsTheRoute() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("outdoor-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let a = activity()
        let j = try XCTUnwrap(SessionJournal(url: url, id: UUID(), name: "Park", start: t0, outdoor: true))
        for s in a.samples.prefix(100) { j.add(s, clock: 0, kcal: 0, steps: 0) }
        let got = try XCTUnwrap(SessionJournal.recover(url)).activity
        XCTAssertTrue(got.outdoor)
        let p = try XCTUnwrap(got.samples[50].place), q = try XCTUnwrap(a.samples[50].place)
        XCTAssertEqual(p.lat, q.lat, accuracy: 1e-6); XCTAssertEqual(p.lon, q.lon, accuracy: 1e-6)
        XCTAssertEqual(p.alt, q.alt, accuracy: 0.1); XCTAssertEqual(p.hAcc, 4.6); XCTAssertEqual(p.vAcc, 6)
        XCTAssertEqual(p.t.timeIntervalSince(q.t), 0, accuracy: 0.1)
        XCTAssertEqual(HealthSession(activity: got, name: "Park").route?.count, 100)
    }

    func testOldJournalStillRecovers() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("old-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("""
            {"header":{"_0":{"id":"00000000-0000-0000-0000-000000000001","name":"Old","start":1766000000000}}}
            {"sample":{"_0":{"t":1766000005000,"d":5,"v":3.6,"c":100,"h":90,"clock":5,"kcal":1,"steps":8}}}
            """.utf8).write(to: url)
        let got = try XCTUnwrap(SessionJournal.recover(url))
        XCTAssertFalse(got.activity.outdoor)
        XCTAssertNil(got.activity.samples[0].place)
        XCTAssertEqual(got.activity.samples[0].distanceM, 5)
    }

    func testSessionKeepsTheRoute() throws {
        var a = activity()
        a.samples[1].place = a.samples[0].place  // no new reading that second
        a.samples[2].place?.hAcc = -1
        let s = HealthSession(activity: a, name: "Park")
        XCTAssertTrue(s.isRun)
        XCTAssertEqual(s.outdoor, true)
        XCTAssertEqual(s.route?.count, 599)
        XCTAssertEqual(WorkoutSummary(s).outdoor, true)
        let d = try HealthSession.encoder.encode(s)
        let back = try HealthSession.decoder.decode(HealthSession.self, from: d)
        XCTAssertEqual(back, s)
        XCTAssertEqual(try XCTUnwrap(back.route?.last).lat, try XCTUnwrap(a.samples[600].place).lat, accuracy: 1e-6)
        var bare = s
        bare.route = nil
        let bytes = try d.count - HealthSession.encoder.encode(bare).count
        XCTAssertLessThan(bytes / 599, 60, "bytes a point")
        // Slower than 7 km/h is a walk, outside too.
        a.samples = a.samples.map { var x = $0; x.distanceM /= 2; return x }
        XCTAssertFalse(HealthSession(activity: a, name: "Park").isRun)
    }

    func testRouteTimesWithFractionsSurvive() throws {
        var s = HealthSession(activity: activity(), name: "Park")
        s.route = (0..<200).map { GeoPoint(t: t0.addingTimeInterval(Double($0) * 1.0371), lat: -0.1234567, lon: 0.0000004, alt: 1.26, hAcc: 65.04, vAcc: -1) }
        let back = try HealthSession.decoder.decode(HealthSession.self, from: HealthSession.encoder.encode(s))
        XCTAssertEqual(back.route, s.route)
        XCTAssertEqual(back.route?.first?.lat, -0.123457)
    }

    func testTreadmillFilesDoNotChange() throws {
        let s = HealthSession(activity: activity(outdoor: false), name: "Belt")
        let json = String(decoding: try HealthSession.encoder.encode(s), as: UTF8.self)
        XCTAssertFalse(json.contains("route")); XCTAssertFalse(json.contains("outdoor"))
        XCTAssertNil(try HealthSession.decoder.decode(HealthSession.self, from: Data(json.utf8)).route)
        // A summary from before, or from an older app, has no `outdoor`; the other copy fills it in.
        let new = WorkoutSummary(HealthSession(activity: activity(), name: "Park"))
        var old = new
        old.outdoor = nil
        let read = try JSONDecoder().decode(WorkoutSummary.self, from: JSONEncoder().encode(old))
        XCTAssertNil(read.outdoor)
        XCTAssertEqual(History.merge([read], [new]).map(\.outdoor), [true])
    }
}
