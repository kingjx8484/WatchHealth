import Foundation
import HealthKit

enum SleepVital: String, CaseIterable, Sendable {
    case variability = "心率变异性"
    case pulse = "心率"
    case breathing = "呼吸"
    case oxygen = "血氧"
    case wrist = "腕温"

    var unit: MetricUnit {
        switch self {
        case .variability: return .milliseconds
        case .pulse, .breathing: return .perMinute
        case .oxygen: return .percent
        case .wrist: return .celsius
        }
    }

    func nightlyMedians(_ samples: [TimedReading], oldestFirst nights: [SleepSummary]) -> [Double?] {
        if self == .wrist {
            return nights.map { night in
                let values = samples.compactMap { sample -> Double? in
                    guard sample.date.timeIntervalSinceReferenceDate.isFinite,
                          let value = DashboardMath.positive(sample.value) else { return nil }
                    if let end = sample.endDate, !end.timeIntervalSinceReferenceDate.isFinite || end < sample.date { return nil }
                    let overlaps = night.segments.contains { segment in
                        guard segment.stage != .awake, sample.date < segment.end else { return false }
                        return sample.date >= segment.start || (sample.endDate ?? sample.date) > segment.start
                    }
                    return overlaps ? value : nil
                }
                return DashboardMath.median(values)
            }
        }
        let valid = self == .oxygen ? samples.filter { $0.value <= 1 } : samples
        return NightReading.medians(valid, during: nights).map { $0.map(unit.displayValue) }
    }
}

struct VitalComparison: Sendable {
    enum Status: Equatable, Sendable { case below, within, above }
    let value: Double?
    let range: ClosedRange<Double>?
    let status: Status?
    let position: Double?

    init(newestFirst readings: [Double?]) {
        let current = DashboardMath.positive(readings.first ?? nil)
        value = current
        let history = readings.dropFirst().prefix(RecoveryReport.historyDays).compactMap { DashboardMath.positive($0) }
        if history.count >= 3, let low = history.min(), let high = history.max() {
            range = low...high
        } else {
            range = nil
        }
        guard let current, let range else {
            status = nil
            position = nil
            return
        }
        if current < range.lowerBound {
            status = .below
            position = 0
        } else if current > range.upperBound {
            status = .above
            position = 1
        } else {
            status = .within
            position = 0.2 + 0.6 * DashboardMath.position(current, in: range)
        }
    }
}

struct SleepVitals: Sendable {
    enum Conclusion: Equatable, Sendable { case stable, deviation, insufficient }
    let comparisons: [SleepVital: VitalComparison]
    private(set) var failed: Set<SleepVital> = []

    var conclusion: Conclusion {
        let statuses = comparisons.values.compactMap(\.status)
        if statuses.contains(where: { $0 != .within }) { return .deviation }
        return statuses.count == SleepVital.allCases.count ? .stable : .insufficient
    }

    init(newestFirst nights: [SleepSummary] = [], samples: [SleepVital: [TimedReading]] = [:]) {
        let ordered = Array(nights.prefix(RecoveryReport.historyDays + 1).reversed())
        var results: [SleepVital: VitalComparison] = [:]
        for vital in SleepVital.allCases {
            let values = vital.nightlyMedians(samples[vital] ?? [], oldestFirst: ordered)
            results[vital] = VitalComparison(newestFirst: Array(values.reversed()))
        }
        comparisons = results
    }

    init(newestFirst nights: [SleepSummary], results: [SleepVital: QueryResult<[TimedReading]>]) {
        self.init(newestFirst: nights, samples: results.compactMapValues(\.payload))
        failed = Set(results.filter { $0.value.didFail }.keys)
    }
}

struct SleepData: Sendable {
    let mode: SleepMode
    let stages: SleepStages?
    let hasUnstagedSleep: Bool
    let debtDurations: [TimeInterval?]
    let vitalNights: [SleepSummary]

    init(summaries: [SleepSummary], mode: SleepMode = .night) {
        let stages = SleepStages(newestFirst: summaries)
        self.mode = mode
        self.stages = stages
        hasUnstagedSleep = summaries.first?.hasUnstagedSleep == true
        debtDurations = mode == .night ? summaries.prefix(SleepDebt.windowNights).map { $0.isOngoing ? nil : $0.recordedSleepDuration } : []
        vitalNights = mode == .night && stages != nil ? summaries : []
    }

    func score(goal: SleepGoal, calendar: Calendar) -> SleepScore? {
        guard mode == .night, let stages, !stages.summary.isOngoing else { return nil }
        return SleepScore(stages: stages, goal: goal, calendar: calendar)
    }

    func debt(goal: SleepGoal) -> SleepDebt? {
        guard stages?.summary.isOngoing != true else { return nil }
        return SleepDebt(newestFirst: debtDurations, goal: goal)
    }
}
