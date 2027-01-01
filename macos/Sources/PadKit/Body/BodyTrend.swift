import Foundation

/// What has changed between check-ins, and whether a change is bigger than the scatter between photos.
/// The tape sets the level of the photo sizes, as on the web page (web/site/js/trend.js). Photo sizes, body fat and tape
/// measurements are still separate series, and changes are never worked out between them.
public struct BodyTrend: Sendable {
    public enum Metric: Hashable, Sendable {
        case photo(BodyPart), tape(BodyPart), bodyFat
    }

    public struct Reading: Equatable, Identifiable, Sendable {
        /// The check-in's id.
        public var id: UUID
        public var date: Date
        public var value: Double
        /// How far this one reading's average can be off, judged by its own shots (one standard error).
        var error: Double = 0
    }

    public enum Since: Sendable { case first, previous }

    public struct Change: Equatable, Sendable {
        public var from: Reading
        public var to: Reading
        /// The smallest change that stands out from the scatter.
        public var needed: Double
        public var delta: Double { to.value - from.value }
        public var isClear: Bool { abs(delta) >= needed }
        public var isUp: Bool { isClear && delta > 0 }
        public var isDown: Bool { isClear && delta < 0 }
    }

    /// Repeat check-ins are ones this close together: the body hasn't changed, so any difference is scatter.
    public static let repeatWindow: TimeInterval = 3 * 86400
    /// Repeats needed before your own scatter replaces the defaults, and how many are worth doing.
    public static let repeatsNeeded = 4
    public static let repeatsAdvised = 10

    /// Oldest first. Photo sizes and body fat are at the tape's level. Sizes from an older way of measuring are left
    /// out; tape and weight stay.
    public let checkIns: [BodyCheckIn]
    private let levels: [BodyPart: Double]
    private var series: [Metric: [Reading]] = [:]
    private var learned: [Metric: Double] = [:]

    public init(_ all: [BodyCheckIn]) {
        let usable = all.sorted { $0.date < $1.date }.map { c in
            var c = c
            if let r = c.result, !r.isComparable { c.result = nil }
            return c
        }
        let levels = Self.levels(usable)
        self.levels = levels
        checkIns = usable.map { c in
            guard var r = c.result else { return c }
            for (part, s) in r.sizes {
                let k = levels[part] ?? 1
                r.sizes[part] = BodySize(cm: s.cm * k, spread: s.spread.map { $0 * k }, shots: s.shots)
            }
            if levels[.waist] != nil, let w = r.sizes[.waist] { r.bodyFat = BodyFat.estimate(waistCm: w.cm, profile: c.profile) }
            var c = c
            c.result = r
            return c
        }
        for c in checkIns {
            for (part, s) in c.result?.sizes ?? [:] where s.cm.isFinite && s.cm > 0 {
                let e = (s.spread ?? 0) / Double(max(s.shots, 1)).squareRoot()
                series[.photo(part), default: []].append(Reading(id: c.id, date: c.date, value: s.cm, error: e))
            }
            for (part, cm) in c.tape where cm.isFinite && cm > 0 {
                series[.tape(part), default: []].append(Reading(id: c.id, date: c.date, value: cm))
            }
            if let f = Self.bodyFat(c), f.value.isFinite {
                series[.bodyFat, default: []].append(Reading(id: c.id, date: c.date, value: f.value))
            }
        }
        for (m, r) in series {
            if case .tape = m { continue }
            learned[m] = Self.scatter(r)
        }
    }

    // MARK: The tape's level

    /// How the tape and the photos differ for each part, over every time both were done within three days. One figure
    /// for all check-ins, so it sets the level and never bends the trend; a tape pulled tight once is averaged out.
    private static func levels(_ all: [BodyCheckIn]) -> [BodyPart: Double] {
        let photos = all.filter { $0.result != nil }
        var own: [BodyPart: Double] = [:]
        for part in BodyPart.allCases {
            // Check-ins from before the app told left from right have only the average.
            let average = BodyPart.allCases.first { $0.sides.contains(part) }
            let ratios = all.compactMap { c -> Double? in
                guard let tape = c.tape[part], tape > 0 else { return nil }
                let near = photos.filter { abs($0.date.timeIntervalSince(c.date)) <= repeatWindow }
                    .compactMap { p in (p.result?.sizes[part] ?? average.flatMap { p.result?.sizes[$0] })?.cm }.filter { $0 > 0 }
                return near.isEmpty ? nil : tape / (near.reduce(0, +) / Double(near.count))
            }
            guard !ratios.isEmpty else { continue }
            let k = ratios.reduce(0, +) / Double(ratios.count)
            // Further apart than that is a typing mistake or the wrong place.
            if k > 0.75, k < 1.33 { own[part] = k }
        }
        // One side taped, or only the average: the rest of that limb goes along.
        var out = own
        for average in BodyPart.allCases where !average.sides.isEmpty {
            let limb = [average] + average.sides, known = limb.compactMap { own[$0] }
            guard !known.isEmpty else { continue }
            for p in limb where own[p] == nil { out[p] = own[average] ?? known.reduce(0, +) / Double(known.count) }
        }
        return out
    }

    /// Whether the tape sets the level of this part's photo sizes.
    public func isLevelled(_ p: BodyPart) -> Bool { levels[p] != nil }
    /// What photo sizes of this part are multiplied by.
    public func level(_ p: BodyPart) -> Double { levels[p] ?? 1 }

    /// A check-in as it's shown: at the tape's level.
    public func checkIn(_ id: UUID) -> BodyCheckIn? { checkIns.first { $0.id == id } }

    /// From the photos' waist, or else from the tape's.
    public static func bodyFat(_ c: BodyCheckIn) -> BodyRange? {
        if let r = c.result, r.sizes[.waist] != nil || r.bodyFat != nil { return r.bodyFat }
        return c.tape[.waist].flatMap { BodyFat.estimate(waistCm: $0, profile: c.profile, fromTape: true) }
    }

    public func readings(_ m: Metric) -> [Reading] { series[m] ?? [] }

    // MARK: How big a change has to be

    public static func defaultNeeded(_ m: Metric) -> Double {
        switch m {
        case .tape(.shoulders): 2
        case .tape: 1
        case .bodyFat: 2
        case let .photo(part):
            switch part {
            case .upperArm: 1.7
            case .thigh: 1.9
            case .calf: 1.1
            case .hips: 2.9
            case .chest: 4
            case .waist: 3.8
            case .highHips: 4.1
            // One limb has half the photos' widths to average.
            case .upperArmRight, .upperArmLeft: 2.1
            case .forearmRight, .forearmLeft: 1.6
            case .thighRight, .thighLeft: 2.3
            case .calfRight, .calfLeft: 1.4
            case .neck, .shoulders: .infinity  // never from photos
            }
        }
    }

    /// True when the smallest clear change comes from your own repeat check-ins.
    public func isLearned(_ m: Metric) -> Bool { learned[m] != nil }

    public func needed(_ m: Metric) -> Double { learned[m] ?? Self.defaultNeeded(m) }

    private func needed(_ m: Metric, _ a: Reading, _ b: Reading) -> Double {
        // Shots that disagreed a lot make both ends less certain, whatever the usual scatter.
        max(needed(m), 1.96 * (a.error * a.error + b.error * b.error).squareRoot())
    }

    /// The most repeat check-ins with photos done close together so far.
    public var repeats: Int {
        Self.clusters(checkIns.filter { !($0.result?.sizes.isEmpty ?? true) }, date: \.date).map(\.count).max() ?? 0
    }

    private static func clusters<T>(_ sorted: [T], date: (T) -> Date) -> [[T]] {
        var out: [[T]] = []
        for r in sorted {
            if let start = out.last?.first, date(r).timeIntervalSince(date(start)) <= repeatWindow { out[out.count - 1].append(r) }
            else { out.append([r]) }
        }
        return out
    }

    /// The smallest difference between two check-ins that repeats alone would produce less than 1 time in 20.
    private static func scatter(_ r: [Reading]) -> Double? {
        var squares = 0.0, freedom = 0
        for c in clusters(r, date: \.date) where c.count >= repeatsNeeded {
            let mean = c.reduce(0) { $0 + $1.value } / Double(c.count)
            squares += c.reduce(0) { $0 + ($1.value - mean) * ($1.value - mean) }
            freedom += c.count - 1
        }
        guard freedom > 0 else { return nil }
        let n = Double(freedom)
        // Student's t at 95%, near enough: a few repeats say less about the scatter than many.
        let t = 1.96 + 2.37 / n + 2.8 / (n * n)
        return max(0.3, t * (2 * squares / n).squareRoot())
    }

    // MARK: Changes

    /// How a check-in (the latest with this reading, unless you say which) differs from an earlier one.
    /// Nil when there is nothing earlier to compare with.
    public func change(_ m: Metric, at id: UUID? = nil, since: Since = .first) -> Change? {
        let r = readings(m)
        guard let i = id == nil ? r.indices.last : r.firstIndex(where: { $0.id == id }), i > 0 else { return nil }
        let from = since == .first ? r[0] : r[i - 1]
        return Change(from: from, to: r[i], needed: needed(m, from, r[i]))
    }

    /// Between any two check-ins, whichever comes first.
    public func change(_ m: Metric, from a: UUID, to b: UUID) -> Change? {
        let r = readings(m)
        guard let x = r.first(where: { $0.id == a }), let y = r.first(where: { $0.id == b }) else { return nil }
        return Change(from: x, to: y, needed: needed(m, x, y))
    }

    // MARK: In words

    /// "Arms and thighs up, waist steady." From the photos, or from the tape when there aren't two sets of photos.
    public var summary: String {
        let photo = changes(BodyTrend.Metric.photo), tape = changes(BodyTrend.Metric.tape)
        if photo.isEmpty, tape.isEmpty {
            return checkIns.isEmpty ? "No check-ins yet" : "First check-in done. The next one will show what changes."
        }
        return Self.sentence(photo.isEmpty ? tape : photo)
    }

    /// What the change might mean. A clue, never a measurement of muscle or fat.
    public var hint: String? {
        let photo = changes(BodyTrend.Metric.photo)
        let c = photo.isEmpty ? changes(BodyTrend.Metric.tape) : photo
        guard let waist = c[.waist] else { return nil }
        var out: [String] = []
        let grown = [BodyPart.upperArm, .thigh, .calf].filter { p in ([p] + p.sides).contains { c[$0]?.isUp ?? false } }
        if !grown.isEmpty, !waist.isUp {
            out.append("Bigger \(Self.list(grown.map(Self.plural))) without a bigger waist can be a sign of muscle.")
        }
        if waist.isDown, let w = weightChange, w <= -1 {
            out.append("A smaller waist and a lower weight can be a sign of fat loss.")
        }
        return out.isEmpty ? nil : out.joined(separator: " ") + " Shape alone can't say for sure."
    }

    /// Kilograms since the first check-in with a weight.
    public var weightChange: Double? {
        let w = checkIns.compactMap(\.profile.weightKg)
        guard w.count > 1 else { return nil }
        return w[w.count - 1] - w[0]
    }

    private func changes(_ metric: (BodyPart) -> Metric) -> [BodyPart: Change] {
        var out: [BodyPart: Change] = [:]
        for p in BodyPart.allCases { out[p] = change(metric(p)) }
        return out
    }

    private static func sentence(_ c: [BodyPart: Change]) -> String {
        // Each word once: left and right are both "arms".
        func words(_ which: (Change) -> Bool) -> [String] {
            BodyPart.allCases.filter { c[$0].map(which) ?? false }.map(plural).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
        let up = words(\.isUp), down = words(\.isDown)
        guard !up.isEmpty || !down.isEmpty else { return "No clear change yet" }
        var out: [String] = []
        if !up.isEmpty { out.append(list(up) + " up") }
        if !down.isEmpty { out.append(list(down) + " down") }
        if let w = c[.waist], !w.isClear { out.append("waist steady") }
        let s = out.joined(separator: ", ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private static func plural(_ p: BodyPart) -> String {
        switch p {
        case .neck: "neck"
        case .shoulders: "shoulders"
        case .chest: "chest"
        case .upperArm, .upperArmRight, .upperArmLeft: "arms"
        case .forearmRight, .forearmLeft: "forearms"
        case .waist: "waist"
        case .highHips: "top of the hips"
        case .hips: "hips"
        case .thigh, .thighRight, .thighLeft: "thighs"
        case .calf, .calfRight, .calfLeft: "calves"
        }
    }

    private static func list(_ w: [String]) -> String {
        w.count < 2 ? w.joined() : w.dropLast().joined(separator: ", ") + " and " + w[w.count - 1]
    }
}
