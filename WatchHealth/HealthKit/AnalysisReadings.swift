import Foundation
import HealthKit

extension HealthKitManager {
    func analysisHistory(at now: Date, calendar: Calendar,
                         including selected: Set<AnalysisMetric> = Set(AnalysisMetric.allCases)) async -> AnalysisHistory {
        let metrics: [(AnalysisMetric, HKQuantityTypeIdentifier)] = [
            (.variability, .heartRateVariabilitySDNN), (.resting, .restingHeartRate),
            (.exercise, .appleExerciseTime), (.daylight, .timeInDaylight)
        ]
        let needsSleep = selected.contains(.sleep) && canQuery(HealthMetric.sleep.sampleType)
        async let sleep = analysisNights(enabled: needsSleep, at: now, calendar: calendar)
        var daily: [AnalysisMetric: [MetricTrend.Point]] = [:]
        var failed: Set<AnalysisMetric> = []
        var pending: Set<AnalysisMetric> = []
        if selected.contains(.sleep) && !needsSleep { pending.insert(.sleep) }
        for (metric, identifier) in metrics {
            guard !Task.isCancelled else { break }
            guard selected.contains(metric) || (metric == .variability && selected.contains(.stress)) else { continue }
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

    private func analysisNights(enabled: Bool, at now: Date, calendar: Calendar) async -> QueryResult<[SleepSummary]> {
        guard enabled else { return .empty }
        return await sleepNights(at: now, count: TrendPeriod.month.rawValue, calendar: calendar)
    }
}
