import Foundation
import HealthKit
import UIKit

/// Reads steps, heart rate, active energy and flights climbed for a time range. Read-only.
@MainActor
final class HealthService {
    struct Metrics: Equatable {
        var steps: Int?
        var heartRateAverage: Double?
        var heartRateMax: Double?
        var activeEnergy: Double?
        var flightsClimbed: Int?
    }

    private let store = HKHealthStore()

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var readTypes: Set<HKObjectType> {
        [HKQuantityType(.stepCount), HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned),
         HKQuantityType(.flightsClimbed)]
    }

    func requestAccess() async -> Bool {
        guard Self.isAvailable else { return false }
        do {
            try await store.requestAuthorization(toShare: [], read: readTypes)
            UserDefaults.standard.set(true, forKey: AppSettings.healthRequested)
            return true
        } catch {
            return false
        }
    }

    func metrics(from start: Date, to end: Date) async throws -> Metrics? {
        var m = Metrics()
        guard Self.isAvailable, UIApplication.shared.isProtectedDataAvailable, end > start else { return nil }
        m.steps = try await sum(.stepCount, unit: .count(), start, end).map { Int($0.rounded()) }
        m.activeEnergy = try await sum(.activeEnergyBurned, unit: .kilocalorie(), start, end)
        m.flightsClimbed = try await sum(.flightsClimbed, unit: .count(), start, end).map { Int($0.rounded()) }
        let hr = try await heartRate(start, end)
        m.heartRateAverage = hr.average
        m.heartRateMax = hr.max
        return UIApplication.shared.isProtectedDataAvailable ? m : nil
    }

    private func sum(_ id: HKQuantityTypeIdentifier, unit: HKUnit, _ start: Date, _ end: Date) async throws -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let descriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(id), predicate: predicate), options: .cumulativeSum)
        guard let stats = try await descriptor.result(for: store) else { return nil }
        return stats.sumQuantity()?.doubleValue(for: unit)
    }

    private func heartRate(_ start: Date, _ end: Date) async throws -> (average: Double?, max: Double?) {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let descriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(.heartRate), predicate: predicate),
            options: [.discreteAverage, .discreteMax])
        guard let stats = try await descriptor.result(for: store) else { return (nil, nil) }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        return (stats.averageQuantity()?.doubleValue(for: bpm), stats.maximumQuantity()?.doubleValue(for: bpm))
    }
}
