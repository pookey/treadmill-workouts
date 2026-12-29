import Foundation

/// Where you were at a moment: a GPS reading, without needing Core Location (PadKit also builds on Linux).
public struct GeoPoint: Codable, Equatable, Sendable {
    public var t: Date
    public var lat: Double
    public var lon: Double
    /// Metres above sea level.
    public var alt: Double
    /// How far off the position and the height may be, in metres. Negative: not valid.
    public var hAcc: Double
    public var vAcc: Double
    public init(t: Date, lat: Double, lon: Double, alt: Double = 0, hAcc: Double = 5, vAcc: Double = -1) {
        self.t = t; self.lat = lat; self.lon = lon; self.alt = alt; self.hAcc = hAcc; self.vAcc = vAcc
    }

    /// Metres along the ground (haversine).
    public func distance(to b: GeoPoint) -> Double {
        let r = Double.pi / 180
        let h = pow(sin((b.lat - lat) * r / 2), 2) + cos(lat * r) * cos(b.lat * r) * pow(sin((b.lon - lon) * r / 2), 2)
        return 2 * 6_371_008.8 * asin(min(1, h.squareRoot()))
    }
}

public enum PaceHint: String, Codable, Sendable { case faster, slower, onPace }

extension Workout {
    /// The workout as it's run outside. There's no belt to tilt, so a hill step gets the flat speed that's as hard.
    /// Speeds otherwise stay as they are on the treadmill.
    public var outside: Workout {
        guard hasIncline else { return self }
        var w = self
        for i in w.steps.indices {
            guard let up = w.steps[i].incline else { continue }
            func flat(_ v: Double) -> Double { (FitnessTest.flatKmh(v, inclinePct: up) * 10).rounded() / 10 }
            w.steps[i].speedFrom = flat(w.steps[i].speedFrom)
            w.steps[i].speedTo = w.steps[i].speedTo.map(flat)
            w.steps[i].incline = nil
        }
        return w
    }
}

/// Speeds as runners outside read them: minutes per kilometre.
public enum Pace {
    /// 12 km/h → "5:00". "–:––" when it's too slow to mean anything (under 1 km/h).
    public static func text(_ kmh: Double) -> String {
        guard kmh >= 0.95 else { return "–:––" }
        let s = Int((3600 / kmh).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
    /// 12 km/h → "5 minutes per kilometre", 11 → "5 minutes 27 per kilometre".
    public static func spoken(_ kmh: Double) -> String { spokenMinutes(kmh) + " per kilometre" }
    /// 11 km/h → "5 minutes 27".
    static func spokenMinutes(_ kmh: Double) -> String {
        let s = Int((3600 / max(kmh, 1)).rounded())
        return "\(s / 60) minutes" + (s % 60 == 0 ? "" : " \(s % 60)")
    }
}
