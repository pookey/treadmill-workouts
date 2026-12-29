import Foundation

/// A workout's recording, written to disk line by line as it happens, so a crash, a flat battery or iOS
/// closing the app loses at most a second or two. Deleted once the finished workout is saved.
public final class SessionJournal {
    struct Header: Codable { var id: UUID; var name: String; var start: Date; var outdoor: Bool? }
    struct Sample: Codable {
        var t: Date; var d: Double; var v: Double; var c: Int; var h: Int?
        var clock: Double; var kcal: Int; var steps: Int; var i: Double?
        /// Outside: latitude, longitude, height, their accuracies, and seconds from `t` to the reading.
        var p: [Double]?
    }
    struct Lap: Codable { var start: Date; var end: Date; var from: Double; var to: Double; var kcal: Int; var top: Double }
    enum Line: Codable { case header(Header), sample(Sample), lap(Lap) }

    public let url: URL
    private var file: FileHandle?

    public init?(url: URL, id: UUID, name: String, start: Date, outdoor: Bool = false) {
        self.url = url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let f = try? FileHandle(forWritingTo: url) else { return nil }
        file = f
        write(.header(.init(id: id, name: name, start: start, outdoor: outdoor ? true : nil)))
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .millisecondsSince1970; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970; return d }()

    private func write(_ l: Line) {
        guard let file, var d = try? Self.encoder.encode(l) else { return }
        d.append(0x0A)
        try? file.write(contentsOf: d)
    }

    func add(_ s: Fit.Sample, clock: Double, kcal: Int, steps: Int) {
        write(.sample(.init(t: s.time, d: s.distanceM, v: s.speedKmh, c: s.cadenceSpm, h: s.heartRate,
                            clock: clock, kcal: kcal, steps: steps, i: s.inclinePct,
                            p: s.place.map(\.rounded).map { [$0.lat, $0.lon, $0.alt, $0.hAcc, $0.vAcc, $0.t.timeIntervalSince(s.time)] })))
    }

    func add(_ l: Fit.Lap) {
        write(.lap(.init(start: l.start, end: l.end, from: l.startDistanceM, to: l.endDistanceM, kcal: l.kcal, top: l.maxSpeedKmh)))
    }

    /// The workout is safely saved elsewhere.
    func remove() {
        try? file?.close()
        file = nil
        try? FileManager.default.removeItem(at: url)
    }

    public struct Recovered { public var id: UUID; public var name: String; public var activity: Fit.Activity }

    /// Reads back a recording that was cut short. Nil if there's none, or nothing in it. A half-written last
    /// line is skipped.
    public static func recover(_ url: URL) -> Recovered? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        var header: Header?
        var a = Fit.Activity(start: .distantPast)
        for raw in d.split(separator: 0x0A) {
            guard let l = try? decoder.decode(Line.self, from: Data(raw)) else { continue }
            switch l {
            case let .header(h): header = h; a.start = h.start; a.outdoor = h.outdoor ?? false
            case let .sample(s):
                let place = s.p.flatMap { p in
                    p.count == 6 ? GeoPoint(t: s.t.addingTimeInterval(p[5]), lat: p[0], lon: p[1], alt: p[2], hAcc: p[3], vAcc: p[4]) : nil
                }
                a.samples.append(.init(time: s.t, distanceM: s.d, speedKmh: s.v, cadenceSpm: s.c, heartRate: s.h, inclinePct: s.i, place: place))
                a.timerSeconds = s.clock; a.kcal = s.kcal; a.steps = s.steps
            case let .lap(l):
                a.laps.append(.init(start: l.start, end: l.end, startDistanceM: l.from, endDistanceM: l.to, kcal: l.kcal, maxSpeedKmh: l.top))
            }
        }
        guard let h = header, let last = a.samples.last else { return nil }
        // The lap that was open when it stopped.
        let from = a.laps.last?.end ?? a.start
        if last.time.timeIntervalSince(from) >= 1 {
            a.laps.append(.init(start: from, end: last.time, startDistanceM: a.laps.last?.endDistanceM ?? 0, endDistanceM: last.distanceM,
                                maxSpeedKmh: a.samples.filter { $0.time >= from }.map(\.speedKmh).max() ?? 0))
        }
        return Recovered(id: h.id, name: h.name, activity: a)
    }
}
