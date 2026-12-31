import Foundation
import HealthKit

struct DashboardDay: Equatable, Sendable {
    let start: Date
    let timeZone: TimeZone

    init(at date: Date, calendar: Calendar = .current) {
        start = calendar.startOfDay(for: date)
        timeZone = calendar.timeZone
    }
}

struct ReportRequest: Equatable, Sendable {
    let calendar: Calendar
    let today: Date
    let revision: Int

    init?(at now: Date, calendar: Calendar, loadedDay: DashboardDay?, access: HealthAccess, active: Bool, revision: Int) {
        guard active, access == .requested, let loadedDay, loadedDay == DashboardDay(at: now, calendar: calendar) else { return nil }
        self.calendar = calendar
        today = loadedDay.start
        self.revision = revision
    }
}

struct MetricHistory: Sendable {
    let week: [Double?]
    let baseline: Double?
    var hasWeekData: Bool { week.contains { $0 != nil } }

    func weekSummary(for metric: HealthMetric) -> String? {
        let values = week.compactMap { $0 }
        guard case .quantity(_, let unit) = metric.source,
              let latest = values.last, let low = values.min(), let high = values.max() else { return nil }
        let latestText = MetricFormatter.metricNumber(latest, unit: unit)
        let range = "\(MetricFormatter.metricNumber(low, unit: unit)) 至 \(MetricFormatter.metricNumber(high, unit: unit))"
        return "近 7 天有 \(values.count) 天记录，最近日均值 \(latestText) \(unit.displayName)，范围 \(range) \(unit.displayName)"
    }

    init(points: [MetricTrend.Point], at now: Date, calendar: Calendar, positiveOnly: Bool = false) {
        let today = calendar.startOfDay(for: now)
        var daily: [Date: [Double]] = [:]
        for point in points {
            guard point.day.timeIntervalSinceReferenceDate.isFinite, point.day <= now,
                  point.value.isFinite, !positiveOnly || point.value > 0 else { continue }
            daily[calendar.startOfDay(for: point.day), default: []].append(point.value)
        }
        let history: [Double?] = (0...RecoveryReport.historyDays).map { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today),
                  let values = daily[calendar.startOfDay(for: day)] else { return nil }
            return Self.mean(values)
        }
        week = Array(history.prefix(7).reversed())
        baseline = DashboardMath.median(history.dropFirst().compactMap { $0 })
    }

    static func mean(_ values: [Double]) -> Double? {
        guard let first = values.first else { return nil }
        guard values.count > 1 else { return first }
        let sum = values.reduce(0, +)
        if sum.isFinite { return sum / Double(values.count) }
        let scale = values.reduce(0.0) { max($0, abs($1)) }
        let average = values.reduce(0.0) { $0 + $1 / scale } / Double(values.count)
        return min(1, max(-1, average)) * scale
    }
}

enum OxygenUptakeBand: Int, CaseIterable {
    case low, medium, good, excellent

    init?(value: Double?) {
        guard let value = DashboardMath.positive(value) else { return nil }
        switch value {
        case 50...: self = .excellent
        case 40...: self = .good
        case 30...: self = .medium
        default: self = .low
        }
    }

    var title: String {
        switch self {
        case .low: return "偏低"
        case .medium: return "中等"
        case .good: return "良好"
        case .excellent: return "优秀"
        }
    }
}

struct GoalProgress: Sendable {
    let value: Double?
    let goal: Double
    let isReference: Bool

    init(_ value: Double?, goal: Double, isReference: Bool = false) {
        self.value = DashboardMath.nonnegative(value)
        self.goal = goal
        self.isReference = isReference
    }

    var fraction: Double? {
        guard let value, goal.isFinite, goal > 0 else { return nil }
        return DashboardMath.fraction(value, of: goal)
    }

    var achieved: Bool {
        guard let value, goal.isFinite, goal > 0 else { return false }
        return value >= goal
    }
}

struct HabitGoals: Sendable {
    var sleepHours = 7.0
    var steps = 8000.0
    var daylightMinutes = 30.0
    var exerciseMinutes = 30.0
    var breathingMinutes = 1.0
}

struct DailyHabits: Sendable {
    let sleep: GoalProgress
    let steps: GoalProgress
    let daylight: GoalProgress
    let exercise: GoalProgress
    let breathing: GoalProgress

    init(sleepSeconds: Double?, steps: Double?, daylight: Double?, exercise: Double?,
         breaths: Int?, goals: HabitGoals = HabitGoals()) {
        sleep = GoalProgress(sleepSeconds.map { $0 / 3600 }, goal: goals.sleepHours)
        self.steps = GoalProgress(steps, goal: goals.steps)
        self.daylight = GoalProgress(daylight, goal: goals.daylightMinutes)
        self.exercise = GoalProgress(exercise, goal: goals.exerciseMinutes)
        breathing = GoalProgress(breaths.map { Double($0) }, goal: goals.breathingMinutes)
    }

    private var progress: [GoalProgress] { [sleep, steps, daylight, exercise, breathing] }
    var completed: Int { progress.filter(\.achieved).count }

    var completionLabel: String {
        let items = progress
        let available = items.filter { $0.fraction != nil }.count
        guard available > 0 else { return "暂无可评估项" }
        if available < items.count { return "可评估 \(available) 项，达成 \(completed) 项" }
        return "\(completed)/\(items.count) 达成"
    }
}

struct ActivityReadings: Sendable {
    var calories: Double?
    var minutes: Double?
    var hours: Double?
    var calorieGoal: Double?
    var minuteGoal: Double?
    var hourGoal: Double?
    var usesMoveTime = false
    var moveMinutes: Double?
    var moveMinuteGoal: Double?
    var standFromSamples = false
    var summaryFailed = false
    var standFailed = false
    var failed: Bool { summaryFailed || standFailed }

    var hasSummary: Bool { calories != nil || minutes != nil || moveMinutes != nil || (hours != nil && !standFromSamples) }
    var hasStandSamples: Bool { standFromSamples && hours != nil }
    var readableTypeCount: Int { (hasSummary ? 1 : 0) + (hasStandSamples ? 1 : 0) }

    static func stoodHours(_ samples: [(date: Date, stood: Bool)], calendar: Calendar) -> Double? {
        guard !samples.isEmpty else { return nil }
        let hours = samples.filter { $0.stood }.compactMap { calendar.dateInterval(of: .hour, for: $0.date)?.start }
        return Double(Set(hours).count)
    }

    func rings(energy: Double?, exercise: Double?) -> ActivityRings {
        func progress(_ value: Double?, goal: Double?, fallback: Double) -> GoalProgress {
            if let goal = DashboardMath.positive(goal) { return GoalProgress(value, goal: goal) }
            return GoalProgress(value, goal: fallback, isReference: true)
        }
        let move = usesMoveTime
            ? GoalProgress(moveMinutes, goal: DashboardMath.positive(moveMinuteGoal) ?? 0)
            : progress(DashboardMath.nonnegative(calories) ?? energy, goal: calorieGoal, fallback: 500)
        return ActivityRings(
            move: move, usesMoveTime: usesMoveTime,
            usesEnergyFallback: !usesMoveTime && DashboardMath.nonnegative(calories) == nil && move.value != nil,
            exercise: progress(DashboardMath.nonnegative(minutes) ?? exercise, goal: minuteGoal, fallback: 30),
            stand: progress(hours, goal: hourGoal, fallback: 12)
        )
    }
}

struct ActivityRings: Sendable {
    let move: GoalProgress
    let usesMoveTime: Bool
    let usesEnergyFallback: Bool
    let exercise: GoalProgress
    let stand: GoalProgress

    var moveTitle: String {
        if usesMoveTime { return "活动时间" }
        return usesEnergyFallback ? "活动能量（替代值）" : "活动能量"
    }
    var moveUnit: String { usesMoveTime ? "分钟" : "千卡" }
}

struct DailyStress: Sendable {
    let variability: Double?
    let score: Int?

    init(points: [MetricTrend.Point], at now: Date, calendar: Calendar) {
        var daily: [Date: Double] = [:]
        for point in points where point.day.timeIntervalSinceReferenceDate.isFinite && point.day <= now {
            guard let value = AnalysisMetric.variability.validReading(point.value) else { continue }
            daily[calendar.startOfDay(for: point.day)] = value
        }
        let dates = TrendPeriod.month.dates(endingAt: now, calendar: calendar)
        variability = dates.last.flatMap { daily[$0] }
        score = AnalysisMetric.stressScore(variability: variability, previousDays: dates.dropLast().map { daily[$0] })
    }
}

struct Dashboard: Sendable {
    var recovery = RecoveryReport()
    var history: [String: MetricHistory] = [:]
    var activity = ActivityReadings()
    var failedHistory: Set<String> = []
    var failedRecovery: Set<String> = []
    var readAt: Date?
    var stress: DailyStress?
    var tonightOngoing: QueryResult<Bool> = .empty

    func state(restingRate: Double?) -> DailyState? {
        guard !recovery.night.isOngoing else { return nil }
        return DailyState(hrvChange: recovery.hrvChange, restingRate: restingRate,
                   baseline: history[HKQuantityTypeIdentifier.restingHeartRate.rawValue]?.baseline)
    }
}
