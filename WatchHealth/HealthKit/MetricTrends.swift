import Foundation
import HealthKit

extension HealthKitManager {
    func trend(for metric: HealthMetric, period: TrendPeriod, at now: Date) async -> QueryResult<MetricTrend> {
        await result {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: now)
            let days = (0..<period.rawValue).reversed().compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: today)
            }
            guard let first = days.first,
                  let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
            let interval = DateInterval(start: first, end: now)
            let aggregation: MetricTrend.Aggregation
            let label: String
            let points: [MetricTrend.Point]

            switch metric.source {
            case .quantity(let type, let unit):
                let configuration = trendConfiguration(for: type)
                aggregation = configuration.aggregation
                label = unit.rawValue
                guard let collection = try await dailyStatistics(
                    for: type, in: interval, options: configuration.options
                ) else { return nil }
                points = try quantityPoints(from: collection, days: days, unit: unit, aggregation: aggregation)
            case .electrocardiogram:
                aggregation = .count
                label = "次"
                let predicate = HKQuery.predicateForSamples(withStart: first, end: now, options: .strictStartDate)
                let recordings = try await samples(of: metric.sampleType, matching: predicate)
                let grouped = Dictionary(grouping: recordings) { calendar.startOfDay(for: $0.startDate) }
                points = days.compactMap { day in
                    guard let count = grouped[day]?.count else { return nil }
                    return MetricTrend.Point(day: day, value: Double(count), minimum: nil, maximum: nil, series: 0)
                }
            case .sleep:
                return nil
            }

            guard !points.isEmpty else { return nil }
            return MetricTrend(aggregation: aggregation, unit: label, domain: first...tomorrow, points: points)
        }
    }

    private func trendConfiguration(
        for type: HKQuantityType
    ) -> (aggregation: MetricTrend.Aggregation, options: HKStatisticsOptions) {
        if type.aggregationStyle == .cumulative { return (.sum, .cumulativeSum) }
        let heartMetrics: [HKQuantityTypeIdentifier] = [
            .heartRate, .heartRateVariabilitySDNN, .restingHeartRate, .walkingHeartRateAverage
        ]
        if heartMetrics.contains(where: { $0.rawValue == type.identifier }) {
            return (.averageAndRange, [.discreteAverage, .discreteMin, .discreteMax])
        }
        return (.average, .discreteAverage)
    }

    private func quantityPoints(
        from collection: HKStatisticsCollection, days: [Date], unit: MetricUnit,
        aggregation: MetricTrend.Aggregation
    ) throws -> [MetricTrend.Point] {
        func converted(_ quantity: HKQuantity) throws -> Double {
            unit.displayValue(try numericValue(quantity, in: unit))
        }

        var series = 0
        var points: [MetricTrend.Point] = []
        for day in days {
            let stats = collection.statistics(for: day)
            let quantity = aggregation == .sum ? stats?.sumQuantity() : stats?.averageQuantity()
            guard let quantity else {
                series += 1
                continue
            }
            let includeRange = aggregation == .averageAndRange
            let minimum = includeRange ? stats?.minimumQuantity() : nil
            let maximum = includeRange ? stats?.maximumQuantity() : nil
            points.append(MetricTrend.Point(
                day: day, value: try converted(quantity),
                minimum: try minimum.map(converted), maximum: try maximum.map(converted), series: series
            ))
        }
        return points
    }
}
