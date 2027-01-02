import Foundation

/// One go of the video test: a filmed turn, and the photo check-in taken just before it, if there was one.
public struct BodyTurnRound: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var arms: BodyTurn.Arms
    public var profile: BodyProfile
    /// The photos are an ordinary check-in, kept with the others.
    public var checkIn: UUID?
    /// Nil until it has been measured, or when it couldn't be: `problem` says why.
    public var result: BodyTurn.Result?
    public var problem: String?
    /// The `BodyTurn.method` it was measured by. The first had no number.
    public var method: Int?
    /// Measured an older way, or never finished: the app was closed halfway.
    public var isOutdated: Bool { method != BodyTurn.method || (result == nil && problem == nil) }

    public init(id: UUID = UUID(), date: Date = Date(), arms: BodyTurn.Arms, profile: BodyProfile, checkIn: UUID? = nil,
                result: BodyTurn.Result? = nil, problem: String? = nil, method: Int? = BodyTurn.method) {
        self.id = id; self.date = date; self.arms = arms; self.profile = profile; self.checkIn = checkIn
        self.result = result; self.problem = problem; self.method = method
    }
}

/// Which varies less from one go to the next, photos or video. The body doesn't change within a day, so whatever
/// differs between goes on the same day is scatter.
public struct BodyTurnTest {
    public struct Figure: Equatable, Sendable {
        public var mean: Double
        /// Standard deviation between goes on the same day. Nil until there are three to spare.
        public var scatter: Double?
        public var count: Int
    }
    public struct Row: Identifiable, Sendable {
        public var part: BodyPart
        public var photos: Figure?
        /// From turns with the arms out, and with the hands behind the head: those only for the body itself.
        public var video: Figure?, handsUp: Figure?
        public var tape: Double?
        public var id: BodyPart { part }
    }

    public static let roundsAdvised = 5
    public let rows: [Row]
    /// Averaged over the same parts for all: the chest, waist and hips. Nil until every one of those has a scatter.
    public let photoScatter: Double?, videoScatter: Double?, handsUpScatter: Double?
    private static let body: [BodyPart] = [.chest, .waist, .highHips, .hips]

    public init(rounds: [BodyTurnRound], checkIns: [BodyCheckIn], calendar: Calendar = .current) {
        func figure(_ v: [(date: Date, cm: Double)]) -> Figure? {
            guard !v.isEmpty else { return nil }
            var squares = 0.0, spare = 0
            for day in Dictionary(grouping: v, by: { calendar.startOfDay(for: $0.date) }).values {
                let m = day.map(\.cm).reduce(0, +) / Double(day.count)
                for x in day { squares += (x.cm - m) * (x.cm - m) }
                spare += day.count - 1
            }
            return Figure(mean: v.map(\.cm).reduce(0, +) / Double(v.count), scatter: spare >= 2 ? (squares / Double(spare)).squareRoot() : nil, count: v.count)
        }
        func video(_ p: BodyPart, _ arms: BodyTurn.Arms) -> Figure? {
            figure(rounds.filter { $0.arms == arms }.compactMap { r in r.result?.sizes[p].map { (r.date, $0) } })
        }
        let used = Set(rounds.compactMap(\.checkIn))
        let photos = checkIns.filter { used.contains($0.id) }, taped = checkIns.sorted { $0.date > $1.date }
        // The average of left and right says nothing that the two don't.
        let listed = BodyPart.allCases.filter { ![.upperArm, .thigh, .calf].contains($0) }
        rows = listed.compactMap { p in
            let row = Row(part: p, photos: figure(photos.compactMap { c in c.result?.sizes[p].map { (c.date, $0.cm) } }),
                          video: video(p, .out), handsUp: Self.body.contains(p) ? video(p, .behindHead) : nil, tape: taped.lazy.compactMap { $0.tape[p] }.first)
            return row.photos == nil && row.video == nil && row.handsUp == nil ? nil : row
        }
        let body = rows.filter { Self.body.contains($0.part) }
        func scatter(_ of: (Row) -> Figure?) -> Double? {
            let v = body.compactMap { of($0)?.scatter }
            return v.isEmpty || v.count < body.count ? nil : v.reduce(0, +) / Double(v.count)
        }
        photoScatter = scatter(\.photos); videoScatter = scatter(\.video); handsUpScatter = scatter(\.handsUp)
    }
}
