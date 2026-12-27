import Foundation
import HealthKit

extension MetricSnapshot {
    init(records: [SampleRecord], metric: HealthMetric, at now: Date, calendar: Calendar = .current) {
        let midnight = calendar.startOfDay(for: now)
        let newest = records.first { $0.endDate <= now }?.metricSample(for: metric)
        let current = records.filter { $0.endDate >= midnight && $0.endDate <= now }
        let summary: MetricValue?
        switch metric.source {
        case .quantity(let type, let unit):
            let operation: SampleProcessing.Aggregation = type.aggregationStyle == .cumulative ? .sum : .average
            let values = SampleProcessing.dailyValues(current, aggregation: operation, calendar: calendar)
            summary = values[midnight].map { .quantity($0, unit) }
        case .sleep:
            let segments = current.compactMap { record -> SleepSummary.Segment? in
                guard case .sleep(let code) = record.value,
                      let stage = HKCategoryValueSleepAnalysis(rawValue: code) else { return nil }
                return SleepSummary.Segment(stage: stage, start: record.startDate, end: record.endDate)
            }
            let interval = DateInterval(start: midnight, end: now)
            let duration = SleepSummary(segments: segments, within: interval).asleepDuration
            summary = duration > 0 ? .sleepDuration(duration) : nil
        case .electrocardiogram:
            let counts = SampleProcessing.dailyValues(current, aggregation: .count, calendar: calendar)
            summary = counts[midnight].map { .recordingCount(Int($0)) }
        }
        self.init(
            latest: newest.map(QueryResult<MetricSample>.value) ?? .empty,
            today: summary.map(QueryResult<MetricValue>.value) ?? .empty
        )
    }
}
