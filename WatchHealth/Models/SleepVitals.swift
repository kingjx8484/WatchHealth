import Foundation
import HealthKit

enum SleepVital: String, CaseIterable, Sendable {
    case variability = "心率变异性"
    case pulse = "心率"
    case breathing = "呼吸"
    case oxygen = "血氧"
    case wrist = "腕温"

    var identifier: HKQuantityTypeIdentifier {
        switch self {
        case .variability: return .heartRateVariabilitySDNN
        case .pulse: return .heartRate
        case .breathing: return .respiratoryRate
        case .oxygen: return .oxygenSaturation
        case .wrist: return .appleSleepingWristTemperature
        }
    }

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
    static let minimumNights = 3
    enum Status: Equatable, Sendable { case below, within, above }
    let value: Double?
    let range: ClosedRange<Double>?
    let status: Status?
    let position: Double?

    init(newestFirst readings: [Double?]) {
        let current = DashboardMath.positive(readings.first ?? nil)
        value = current
        let history = readings.dropFirst().prefix(RecoveryReport.historyDays).compactMap { DashboardMath.positive($0) }
        if history.count >= Self.minimumNights, let low = history.min(), let high = history.max() {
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
    enum Conclusion: String, Sendable {
        case stable = "平稳"
        case deviation = "有偏离项"
        case insufficient = "记录不足"
        case failed = "读取失败"
        case pending = "待授权"
    }
    let comparisons: [SleepVital: VitalComparison]
    private let mediansByNight: [Date: [SleepVital: Double]]
    private(set) var failed: Set<SleepVital> = []
    private(set) var pending: Set<SleepVital> = []

    var conclusion: Conclusion {
        let statuses = comparisons.values.compactMap(\.status)
        if statuses.contains(where: { $0 != .within }) { return .deviation }
        if !failed.isEmpty { return .failed }
        if !pending.isEmpty { return .pending }
        return statuses.count == SleepVital.allCases.count ? .stable : .insufficient
    }

    func status(for vital: SleepVital) -> String {
        if pending.contains(vital) { return "待授权" }
        if failed.contains(vital) { return "读取失败" }
        switch comparisons[vital]?.status {
        case .within: return "范围内"
        case .above: return "偏高"
        case .below: return "偏低"
        case .none: return comparisons[vital]?.value == nil ? "暂无" : "积累中"
        }
    }

    func medians(for night: SleepSummary) -> [SleepVital: Double]? {
        mediansByNight[night.id]
    }

    init(newestFirst nights: [SleepSummary] = [], samples: [SleepVital: [TimedReading]] = [:]) {
        let ordered = Array(nights.prefix(RecoveryReport.historyDays + 1).reversed())
        var results: [SleepVital: VitalComparison] = [:]
        var medians: [Date: [SleepVital: Double]] = [:]
        for night in ordered { medians[night.id] = [:] }
        for vital in SleepVital.allCases {
            let values = vital.nightlyMedians(samples[vital] ?? [], oldestFirst: ordered)
            results[vital] = VitalComparison(newestFirst: Array(values.reversed()))
            for (night, value) in zip(ordered, values) {
                if let value { medians[night.id]?[vital] = value }
            }
        }
        comparisons = results
        mediansByNight = medians
    }

    init(newestFirst nights: [SleepSummary], results: [SleepVital: QueryResult<[TimedReading]>],
         pendingReadIDs: Set<String> = []) {
        let waiting = Set(SleepVital.allCases.filter { pendingReadIDs.contains($0.identifier.rawValue) })
        let visible = results.filter { !waiting.contains($0.key) }
        self.init(newestFirst: nights, samples: visible.compactMapValues(\.payload))
        pending = waiting
        failed = Set(visible.filter { $0.value.didFail }.keys)
    }
}

struct SleepData: Sendable {
    let mode: SleepMode
    let stages: SleepStages?
    let hasUnstagedSleep: Bool
    let awakeOnly: Bool
    let debtDurations: [TimeInterval?]
    let nightSummaries: [SleepSummary]
    var tonightOngoing: QueryResult<Bool> = .empty
    var vitalNights: [SleepSummary] { stages == nil ? [] : nightSummaries }

    init(summaries: [SleepSummary], mode: SleepMode = .night) {
        let stages = SleepStages(newestFirst: summaries)
        self.mode = mode
        self.stages = stages
        let first = summaries.first
        hasUnstagedSleep = first?.hasUnstagedSleep == true
        awakeOnly = stages == nil && first?.hasUnstagedSleep == false && first?.hasAwakeStage == true
        debtDurations = mode == .night ? summaries.prefix(SleepDebt.windowNights).map { $0.isOngoing ? nil : $0.recordedSleepDuration } : []
        nightSummaries = mode == .night ? summaries : []
    }

    func score(goal: SleepGoal, calendar: Calendar) -> SleepScore? {
        guard mode == .night, let stages, !stages.summary.isOngoing else { return nil }
        return SleepScore(stages: stages, goal: goal, calendar: calendar)
    }

    func debt(goal: SleepGoal) -> SleepDebt? {
        guard stages?.summary.isOngoing != true else { return nil }
        return SleepDebt(newestFirst: debtDurations, goal: goal)
    }

    func tonightWindow(through day: Date, at now: Date, calendar: Calendar,
                       minimumNights: Int = BedtimeSuggestion.minimumNights) -> DateInterval? {
        guard mode == .night, stages?.summary.isOngoing != true,
              debtDurations.compactMap({ $0 }).count >= minimumNights,
              day.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite,
              calendar.isDate(day, inSameDayAs: now),
              let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day),
              evening < now else { return nil }
        return DateInterval(start: evening, end: now)
    }
}
