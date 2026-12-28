import Foundation
import HealthKit

enum DailyBuckets {
    static func recordingPoints(startDates: [Date], days: [Date], calendar: Calendar) -> [MetricTrend.Point] {
        let grouped = Dictionary(grouping: startDates) { calendar.startOfDay(for: $0) }
        return days.compactMap { day in
            guard let count = grouped[day]?.count else { return nil }
            return MetricTrend.Point(day: day, value: Double(count), minimum: nil, maximum: nil, series: 0)
        }
    }

    static func anchor(in days: [Date], calendar: Calendar) -> Date? {
        days.first { day in
            let parts = calendar.dateComponents([.hour, .minute, .second], from: day)
            return parts.hour == 0 && parts.minute == 0 && parts.second == 0
        }
    }

    static func fallback(day: Date, now: Date, calendar: Calendar, bucket: DateInterval?) -> DateInterval? {
        guard day < now, let local = calendar.dateInterval(of: .day, for: day),
              let bucket, bucket != local else { return nil }
        return DateInterval(start: local.start, end: min(local.end, now))
    }
}

extension HealthKitManager {
    func trend(for metric: HealthMetric, period: TrendPeriod, at now: Date, precedingDays: Int = 0,
               calendar: Calendar = .current) async -> QueryResult<MetricTrend> {
        await result {
            try Task.checkCancellation()
            guard canQuery(metric.sampleType) else { return nil }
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
                let anchor = DailyBuckets.anchor(in: days, calendar: calendar) ?? first
                let collection = try await dailyStatistics(for: type, in: interval, configuration: configuration, anchor: anchor)
                points = try await quantityPoints(from: collection, days: days, unit: unit, configuration: configuration,
                                                  type: type, at: now, calendar: calendar)
            case .electrocardiogram:
                aggregation = .count
                label = "次"
                let predicate = HKQuery.predicateForSamples(withStart: first, end: now, options: .strictStartDate)
                let recordings = try await samples(of: metric.sampleType, matching: predicate)
                points = DailyBuckets.recordingPoints(startDates: recordings.map(\.startDate), days: days, calendar: calendar)
            case .sleep:
                return nil
            }

            guard !points.isEmpty else { return nil }
            return MetricTrend(aggregation: aggregation, unit: label, domain: first...tomorrow, days: days, points: points)
        }
    }

    private func quantityPoints(
        from collection: HKStatisticsCollection, days: [Date], unit: MetricUnit,
        configuration: QuantityStatistics, type: HKQuantityType, at now: Date, calendar: Calendar
    ) async throws -> [MetricTrend.Point] {
        let aggregation = configuration.aggregation
        func converted(_ quantity: HKQuantity) throws -> Double? {
            let value = unit.displayValue(try numericValue(quantity, in: unit))
            return value.isFinite ? value : nil
        }

        var series = 0
        var points: [MetricTrend.Point] = []
        for day in days {
            try Task.checkCancellation()
            var stats = collection.statistics(for: day)
            let bucket = stats.map { DateInterval(start: $0.startDate, end: $0.endDate) }
            if let interval = DailyBuckets.fallback(day: day, now: now, calendar: calendar, bucket: bucket) {
                let query = HKStatisticsQueryDescriptor(predicate: configuration.predicate(for: type, in: interval),
                                                        options: configuration.options)
                do {
                    stats = try await run(query)
                } catch let error as HKError where error.code == .errorNoData {
                    stats = nil
                }
            }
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
