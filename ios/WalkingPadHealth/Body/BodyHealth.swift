import Foundation
import HealthKit
import PadKit

/// Body figures from and to Apple Health. Nothing is asked for until the person taps something in the Body tab.
@MainActor
final class BodyHealth {
    struct Profile {
        var heightCm: Double?
        var sex: BodySex?
        var age: Int?
        var weightKg: Double?
        var isEmpty: Bool { heightCm == nil && sex == nil && age == nil && weightKg == nil }
    }

    private let store = HKHealthStore()
    static let waist = HKQuantityType(.waistCircumference)
    static let fat = HKQuantityType(.bodyFatPercentage)
    private var readTypes: Set<HKObjectType> {
        [HKQuantityType(.bodyMass), HKQuantityType(.height), HKCharacteristicType(.biologicalSex), HKCharacteristicType(.dateOfBirth)]
    }

    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    // MARK: Reading

    /// Height, sex, age and weight. Health doesn't say when reading was refused; those are simply missing.
    func profile() async -> Profile {
        guard available else { return Profile() }
        try? await store.requestAuthorization(toShare: [], read: readTypes)
        return await read()
    }

    /// A weight from the last two weeks, without asking for anything new.
    func recentWeight() async -> Double? {
        guard available, (try? await store.statusForAuthorizationRequest(toShare: [], read: readTypes)) == .unnecessary else { return nil }
        return await latest(.bodyMass, .gramUnit(with: .kilo), within: 14)
    }

    private func read() async -> Profile {
        var p = Profile()
        p.heightCm = await latest(.height, .meterUnit(with: .centi))
        p.weightKg = await latest(.bodyMass, .gramUnit(with: .kilo), within: 14)
        switch try? store.biologicalSex().biologicalSex {
        case .some(.male): p.sex = .male
        case .some(.female): p.sex = .female
        default: break
        }
        if let born = try? store.dateOfBirthComponents(), let d = Calendar.current.date(from: born) {
            p.age = Calendar.current.dateComponents([.year], from: d, to: Date()).year
        }
        return p
    }

    private func latest(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, within days: Int? = nil) async -> Double? {
        let since = days.map { HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-Double($0) * 86400), end: nil) }
        let q = HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(id), predicate: since)],
                                        sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)], limit: 1)
        return (try? await q.result(for: store))?.first?.quantity.doubleValue(for: unit)
    }

    // MARK: Saving

    /// Asks to save waist and body fat. False when neither is allowed.
    func allowSaving() async -> Bool {
        guard available else { return false }
        try? await store.requestAuthorization(toShare: [Self.waist, Self.fat], read: [])
        return canSave(Self.waist) || canSave(Self.fat)
    }

    private func canSave(_ t: HKQuantityType) -> Bool { store.authorizationStatus(for: t) == .sharingAuthorized }

    private static func key(_ id: UUID, _ t: HKQuantityType) -> String {
        "io.github.pookey.walkingpad.body.\(id.uuidString).\(t == waist ? "waist" : "fat")"
    }

    /// Saves the check-in's waist (the tape's, if there is one) and body fat. Saved again after an edit, Health
    /// replaces its earlier copy, because the identifier is the same and the version is higher.
    /// Returns what to tell the person if it failed.
    func save(_ c: BodyCheckIn) async -> String? {
        guard available else { return nil }
        let result = c.result.flatMap { $0.isComparable ? $0 : nil }
        let waist = (c.tape[.waist] ?? result?.sizes[.waist]?.cm).map { HKQuantity(unit: .meterUnit(with: .centi), doubleValue: $0) }
        let fat = (result?.bodyFat?.value).map { HKQuantity(unit: .percent(), doubleValue: $0 / 100) }
        do {
            for (type, value) in [(Self.waist, waist), (Self.fat, fat)] where canSave(type) {
                guard let value else { try await remove([c.id], type); continue }
                let sample = HKQuantitySample(type: type, quantity: value, start: c.date, end: c.date, metadata: [
                    HKMetadataKeySyncIdentifier: Self.key(c.id, type),
                    HKMetadataKeySyncVersion: Int(Date().timeIntervalSince1970 * 1000),
                    HKMetadataKeyWasUserEntered: type == Self.waist && c.tape[.waist] != nil,
                ])
                try await store.save(sample)
            }
            return nil
        } catch {
            return "Apple Health didn't save the check-in: \(error.localizedDescription)"
        }
    }

    /// Takes these check-ins' figures out of Apple Health. Returns what to tell the person if it failed.
    func remove(_ ids: [UUID]) async -> String? {
        guard available else { return nil }
        do {
            for type in [Self.waist, Self.fat] where canSave(type) { try await remove(ids, type) }
            return nil
        } catch {
            return "Some figures may still be in Apple Health: \(error.localizedDescription)"
        }
    }

    private func remove(_ ids: [UUID], _ type: HKQuantityType) async throws {
        let mine = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: ids.map { Self.key($0, type) })
        do {
            _ = try await store.deleteObjects(of: type, predicate: mine)
        } catch let e as HKError where e.code == .errorNoData {
            // Nothing was saved for them.
        }
    }
}
