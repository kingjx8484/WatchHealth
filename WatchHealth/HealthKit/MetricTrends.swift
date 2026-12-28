import Foundation
import HealthKit

extension HealthKitManager {
    func trend(for metric: HealthMetric, period: TrendPeriod, at now: Date, precedingDays: Int = 0,
               calendar: Calendar = .current) async -> QueryResult<MetricTrend> {
        await result {
            try Task.checkCancellation()
            let days = period.dates(endingAt: now, calendar: calendar, precedingDays: precedingDays)
            guard let first = days.first, first <= now,
                  let tomorrow = calendar.dateInterval(of: .day, for: now)?.end, first < tomorrow else { return nil }
            let interval = DateInterval(start: first, end: now)
            let aggregation: MetricTrend.Aggregation
            let label: String
            let points: [MetricTrend.Point]

            switch metric.source {
            case .quantity(let type, let unit):
                let configuration = QuantityStatistics(type: type, trend: true)
                aggregation = configuration.aggregation
                label = unit.displayName
                let collection = try await dailyStatistics(for: type, in: interval, configuration: configuration)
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

    private func quantityPoints(
        from collection: HKStatisticsCollection, days: [Date], unit: MetricUnit,
        aggregation: MetricTrend.Aggregation
    ) throws -> [MetricTrend.Point] {
        func converted(_ quantity: HKQuantity) throws -> Double? {
            let value = unit.displayValue(try numericValue(quantity, in: unit))
            return value.isFinite ? value : nil
        }

        var series = 0
        var points: [MetricTrend.Point] = []
        for day in days {
            let stats = collection.statistics(for: day)
            let quantity = aggregation == .sum ? stats?.sumQuantity() : stats?.averageQuantity()
            guard let quantity, let value = try converted(quantity) else {
                series += 1
                continue
            }
            let includeRange = aggregation == .averageAndRange
            let minimum = includeRange ? stats?.minimumQuantity() : nil
            let maximum = includeRange ? stats?.maximumQuantity() : nil
            points.append(MetricTrend.Point(
                day: day, value: value,
                minimum: try minimum.flatMap(converted), maximum: try maximum.flatMap(converted), series: series
            ))
        }
        return points
    }
}
