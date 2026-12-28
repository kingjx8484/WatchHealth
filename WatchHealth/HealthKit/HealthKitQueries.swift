import Foundation
import HealthKit

struct QuantityStatistics {
    let aggregation: MetricTrend.Aggregation
    let options: HKStatisticsOptions
    let dateOptions: HKQueryOptions

    init(type: HKQuantityType, trend: Bool = false) {
        let heartMetrics: [HKQuantityTypeIdentifier] = [
            .heartRate, .heartRateVariabilitySDNN, .restingHeartRate, .walkingHeartRateAverage
        ]
        if type.aggregationStyle == .cumulative {
            aggregation = .sum
            options = .cumulativeSum
            dateOptions = .strictStartDate
        } else {
            let range = trend && heartMetrics.contains { $0.rawValue == type.identifier }
            aggregation = range ? .averageAndRange : .average
            options = range ? [.discreteAverage, .discreteMin, .discreteMax] : .discreteAverage
            dateOptions = .strictEndDate
        }
    }

    func predicate(for type: HKQuantityType, in interval: DateInterval) -> HKSamplePredicate<HKQuantitySample> {
        .quantitySample(type: type, predicate: HKQuery.predicateForSamples(
            withStart: interval.start, end: interval.end, options: dateOptions
        ))
    }
}

extension HealthKitManager {
    func run<Query: HKAsyncQuery>(_ query: Query) async throws -> Query.Output {
        try Task.checkCancellation()
        do {
            let output = try await query.result(for: store)
            try Task.checkCancellation()
            return output
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    static func recordPredicate(since start: Date?, through end: Date?) -> NSPredicate {
        HKQuery.predicateForSamples(withStart: start, end: end, options: .strictEndDate)
    }

    func samples(
        of type: HKSampleType, matching predicate: NSPredicate, limit: Int? = nil,
        earliestStartFirst: Bool = false
    ) async throws -> [HKSample] {
        try Task.checkCancellation()
        guard canQuery(type) else { return [] }
        let order: SortDescriptor<HKSample> = earliestStartFirst
            ? SortDescriptor(\.startDate, order: .forward) : SortDescriptor(\.endDate, order: .reverse)
        let query = HKSampleQueryDescriptor<HKSample>(
            predicates: [.sample(type: type, predicate: predicate)], sortDescriptors: [order], limit: limit
        )
        return try await run(query)
    }

    func statistic(for type: HKQuantityType, in interval: DateInterval) async throws -> HKQuantity? {
        try Task.checkCancellation()
        guard canQuery(type) else { return nil }
        let configuration = QuantityStatistics(type: type)
        let query = HKStatisticsQueryDescriptor(
            predicate: configuration.predicate(for: type, in: interval), options: configuration.options
        )
        let result = try await run(query)
        return configuration.aggregation == .sum ? result?.sumQuantity() : result?.averageQuantity()
    }

    func dailyStatistics(
        for type: HKQuantityType, in interval: DateInterval, configuration: QuantityStatistics, anchor: Date
    ) async throws -> HKStatisticsCollection {
        try Task.checkCancellation()
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: configuration.predicate(for: type, in: interval), options: configuration.options,
            anchorDate: anchor, intervalComponents: DateComponents(day: 1)
        )
        return try await run(query)
    }
}
