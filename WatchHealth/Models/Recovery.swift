import Foundation
import HealthKit

enum DashboardMath {
    static func median(_ values: [Double]) -> Double? {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            let lower = sorted[middle - 1]
            let upper = sorted[middle]
            let sum = lower + upper
            return sum.isFinite ? sum / 2 : lower / 2 + upper / 2
        }
        return sorted[middle]
    }

    static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    static func nonnegative(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    static func fraction(_ value: Double, of goal: Double) -> Double {
        guard value.isFinite, goal.isFinite, goal > 0 else { return 0 }
        if value >= goal { return 1 }
        return max(0, value) / goal
    }

    static func position(_ value: Double, in range: ClosedRange<Double>) -> Double {
        let low = range.lowerBound
        let high = range.upperBound
        guard value.isFinite, low.isFinite, high.isFinite, high > low else { return 0.5 }
        if value <= low { return 0 }
        if value >= high { return 1 }
        if (high - low).isFinite { return (value - low) / (high - low) }
        return (value / 2 - low / 2) / (high / 2 - low / 2)
    }
}

struct TimedReading: Sendable {
    let date: Date
    let value: Double
    var endDate: Date? = nil
}

struct NightReading: Sendable {
    let hrv: Double?
    let heartRate: Double?
    let seconds: TimeInterval?
    let restorativeShare: Double?
    let isOngoing: Bool
    let hasUnstagedSleep: Bool
    let hasAwakeStage: Bool

    init(hrv: Double? = nil, heartRate: Double? = nil, seconds: TimeInterval? = nil,
         restorativeShare: Double? = nil, isOngoing: Bool = false,
         hasUnstagedSleep: Bool = false, hasAwakeStage: Bool = false) {
        self.isOngoing = isOngoing
        self.hasUnstagedSleep = hasUnstagedSleep
        self.hasAwakeStage = hasAwakeStage
        self.hrv = DashboardMath.positive(hrv)
        self.heartRate = DashboardMath.positive(heartRate)
        self.seconds = DashboardMath.positive(seconds)
        if self.seconds != nil, let restorativeShare, (0...1).contains(restorativeShare) {
            self.restorativeShare = restorativeShare
        } else {
            self.restorativeShare = nil
        }
    }

    static func aggregate(
        nights: [SleepSummary], hrv: [TimedReading], heartRate: [TimedReading]
    ) -> [NightReading] {
        let ordered = nights.sorted { $0.endDate < $1.endDate }
        let variability = medians(hrv, during: ordered)
        let pulse = medians(heartRate, during: ordered)
        return zip(ordered, zip(variability, pulse)).reversed().map { night, medians in
            let seconds = night.recordedSleepDuration
            let restorative = night.duration(for: .asleepDeep) + night.duration(for: .asleepREM)
            return NightReading(
                hrv: medians.0, heartRate: medians.1, seconds: seconds,
                restorativeShare: seconds.map { restorative / $0 }, isOngoing: night.isOngoing,
                hasUnstagedSleep: night.hasUnstagedSleep, hasAwakeStage: night.hasAwakeStage
            )
        }
    }

    static func medians(_ samples: [TimedReading], during nights: [SleepSummary]) -> [Double?] {
        let ordered = samples.filter { $0.date.timeIntervalSinceReferenceDate.isFinite }.sorted { $0.date < $1.date }
        var index = 0
        return nights.map { night in
            var values: [Double] = []
            for segment in night.segments where segment.stage != .awake {
                while index < ordered.count, ordered[index].date < segment.end {
                    let sample = ordered[index]
                    if sample.date >= segment.start, let value = DashboardMath.positive(sample.value) {
                        values.append(value)
                    }
                    index += 1
                }
            }
            return DashboardMath.median(values)
        }
    }
}

struct RecoveryReport: Sendable {
    static let historyDays = 28
    static let targetDays = 14

    let night: NightReading
    let recentSleep: [SleepSummary]
    let nightHRVStatus: VitalComparison.Status?
    let nightRestingStatus: VitalComparison.Status?
    let baselineDays: Int
    let pulseBaselineDays: Int
    let hrvBaseline: Double?
    let pulseBaseline: Double?
    let sleepBaselineSeconds: TimeInterval?
    let sleepDifferenceMinutes: Double?
    let hrvChange: Double?
    let pulseDifference: Double?
    let score: Int?
    let isBuilding: Bool

    var level: RecoveryLevel? { score.map { RecoveryLevel(score: $0) } }

    init(newestFirst nights: [NightReading] = [], sleepSummaries: [SleepSummary] = [],
         restingHeartRate: [TimedReading] = []) {
        let orderedSleep = sleepSummaries.sorted { $0.endDate > $1.endDate }
        recentSleep = Array(orderedSleep.prefix(SleepDebt.windowNights))
        let current = nights.first ?? NightReading()
        night = current
        if current.seconds != nil, !current.isOngoing {
            let ordered = Array(orderedSleep.prefix(Self.historyDays + 1).reversed())
            let resting = NightReading.medians(restingHeartRate, during: ordered)
            nightHRVStatus = VitalComparison(newestFirst: nights.map(\.hrv)).status
            nightRestingStatus = VitalComparison(newestFirst: Array(resting.reversed())).status
        } else {
            nightHRVStatus = nil
            nightRestingStatus = nil
        }
        let history = nights.dropFirst().prefix(Self.historyDays)
        let variability = history.compactMap(\.hrv)
        let pulses = history.compactMap(\.heartRate)
        baselineDays = variability.count
        pulseBaselineDays = pulses.count
        hrvBaseline = DashboardMath.median(variability)
        pulseBaseline = DashboardMath.median(pulses)
        sleepBaselineSeconds = DashboardMath.median(history.compactMap(\.seconds))
        if let seconds = current.seconds, let baseline = sleepBaselineSeconds, !current.isOngoing {
            sleepDifferenceMinutes = (seconds - baseline) / 60
        } else {
            sleepDifferenceMinutes = nil
        }
        if let hrv = current.hrv, let baseline = DashboardMath.positive(hrvBaseline) {
            let change = (hrv - baseline) / baseline * 100
            hrvChange = change.isFinite ? change : nil
        } else {
            hrvChange = nil
        }
        if let pulse = current.heartRate, let baseline = pulseBaseline {
            pulseDifference = pulse - baseline
        } else {
            pulseDifference = nil
        }

        var weighted = 0.0
        var weight = 0.0
        func include(_ points: Double, weight portion: Double) {
            guard points.isFinite else { return }
            weighted += min(100, max(0, points)) * portion
            weight += portion
        }
        if let change = hrvChange { include(75 + change, weight: 40) }
        if let difference = pulseDifference {
            include(75 - 3 * min(25, max(-25, difference)), weight: 25)
        }
        if let seconds = current.seconds {
            include(DashboardMath.fraction(seconds, of: 8 * 3600) * 100, weight: 20)
            if let share = current.restorativeShare {
                include(DashboardMath.fraction(share, of: 0.40) * 100, weight: 15)
            }
        }
        score = weight > 0 && !current.isOngoing ? Int(exactly: (weighted / weight).rounded()) : nil
        isBuilding = baselineDays < Self.targetDays || pulseBaselineDays < Self.targetDays || weight < 100
    }
}

extension RecoveryLevel {
    var message: String {
        switch self {
        case .golden: return "昨夜恢复充分，今天可以按自己的节奏多动一动。"
        case .good: return "昨夜休息得不错，保持熟悉的日常节奏吧。"
        case .fair: return "给今天留些空隙，在忙碌之间歇一歇。"
        case .low: return "今天不妨放慢脚步，给自己多一点休息时间。"
        }
    }
}

extension DailyState {
    init?(hrvChange: Double?, restingRate: Double?, baseline: Double?) {
        guard let hrvChange, hrvChange.isFinite,
              let rate = DashboardMath.positive(restingRate),
              let reference = DashboardMath.positive(baseline) else { return nil }
        let signal = hrvChange - 2 * (rate - reference)
        guard signal.isFinite else { return nil }
        switch signal {
        case 10...: self = .great
        case (-10)...: self = .steady
        case (-25)...: self = .elevated
        default: self = .high
        }
    }

    var bars: Int {
        switch self {
        case .great: return 5
        case .steady: return 4
        case .elevated: return 2
        case .high: return 1
        }
    }

    var message: String {
        switch self {
        case .great: return "两项心率指标的综合表现比平时更好。"
        case .steady: return "今天的信号接近平时，按原计划安排就好。"
        case .elevated: return "今天的信号略有波动，可以抽空做一分钟慢呼吸。"
        case .high: return "今天的信号与平时相差较大，请优先照顾自己的感受。"
        }
    }
}
