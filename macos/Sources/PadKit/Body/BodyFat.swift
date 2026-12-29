import Foundation

/// Body fat from the waist and height: the relative fat mass formula (Woolcott & Bergman, Scientific Reports 2018),
/// 64 − 20 × height ÷ waist for men and 76 − 20 × height ÷ waist for women. It needs no weight or age.
public enum BodyFat {
    /// Percent, with a range that's right about two times in three. The formula's own typical error is about 4 points
    /// against a DXA scan; a waist from photos adds about 2 more.
    public static func estimate(waistCm: Double, profile: BodyProfile, fromTape: Bool = false) -> BodyRange? {
        guard waistCm > 0, (100...230).contains(profile.heightCm), (profile.age ?? 30) >= 18 else { return nil }  // made for adults
        let v = (profile.sex == .male ? 64.0 : 76.0) - 20 * profile.heightCm / waistCm
        guard (4...60).contains(v) else { return nil }
        let off = fromTape ? 4.0 : 4.5
        return BodyRange(value: v, low: max(v - off, 2), high: v + off)
    }
}
