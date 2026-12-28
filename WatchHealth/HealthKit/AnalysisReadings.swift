import Foundation
import HealthKit

extension HealthKitManager {
    func analysisHistory(at now: Date, calendar: Calendar) async -> AnalysisHistory {
        let metrics: [(AnalysisMetric, HKQuantityTypeIdentifier)] = [
            (.variability, .heartRateVariabilitySDNN), (.resting, .restingHeartRate),
            (.exercise, .appleExerciseTime), (.daylight, .timeInDaylight)
        ]
        async let sleep = sleepNights(at: now, count: TrendPeriod.month.rawValue, calendar: calendar)
        var daily: [AnalysisMetric: [MetricTrend.Point]] = [:]
        var failed: Set<AnalysisMetric> = []
        var pending: Set<AnalysisMetric> = []
        if !canQuery(HealthMetric.sleep.sampleType) { pending.insert(.sleep) }
        for (metric, identifier) in metrics {
            guard !Task.isCancelled else { break }
            guard let source = HealthMetric.all.first(where: { $0.id == identifier.rawValue }) else { continue }
            guard canQuery(source.sampleType) else {
                pending.insert(metric)
                continue
            }
            let extra = metric == .variability ? RecoveryReport.historyDays : 0
            switch await trend(for: source, period: .month, at: now, precedingDays: extra, calendar: calendar) {
            case .value(let trend): daily[metric] = trend.points
            case .failed: failed.insert(metric)
            case .empty: break
            }
        }
        var nights: [SleepSummary] = []
        switch await sleep {
        case .value(let summaries): nights = summaries
        case .failed: failed.insert(.sleep)
        case .empty: break
        }
        return AnalysisHistory(at: now, calendar: calendar, daily: daily, nights: nights, failed: failed, pending: pending)
    }
}
