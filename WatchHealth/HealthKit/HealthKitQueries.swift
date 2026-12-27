import Foundation
import HealthKit

extension HealthKitManager {
    func samples(
        of type: HKSampleType, matching predicate: NSPredicate, limit: Int = HKObjectQueryNoLimit
    ) async throws -> [HKSample] {
        let newestFirst = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type, predicate: predicate, limit: limit, sortDescriptors: [newestFirst]
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples ?? [])
                }
            }
            store.execute(query)
        }
    }

    func statistic(for type: HKQuantityType, in interval: DateInterval) async throws -> HKQuantity? {
        let cumulative = type.aggregationStyle == .cumulative
        let predicate = HKQuery.predicateForSamples(
            withStart: interval.start, end: interval.end,
            options: cumulative ? .strictStartDate : .strictEndDate
        )
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: type, quantitySamplePredicate: predicate,
                options: cumulative ? .cumulativeSum : .discreteAverage
            ) { _, statistics, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    let quantity = cumulative ? statistics?.sumQuantity() : statistics?.averageQuantity()
                    continuation.resume(returning: quantity)
                }
            }
            store.execute(query)
        }
    }

    func dailyStatistics(
        for type: HKQuantityType, in interval: DateInterval, options: HKStatisticsOptions
    ) async throws -> HKStatisticsCollection? {
        let predicate = HKQuery.predicateForSamples(
            withStart: interval.start, end: interval.end,
            options: type.aggregationStyle == .cumulative ? .strictStartDate : .strictEndDate
        )
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type, quantitySamplePredicate: predicate, options: options,
                anchorDate: interval.start, intervalComponents: DateComponents(day: 1)
            )
            query.initialResultsHandler = { _, collection, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: collection)
                }
            }
            store.execute(query)
        }
    }
}
