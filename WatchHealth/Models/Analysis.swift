import Foundation

struct AnalysisSelection: Equatable, Sendable {
    static let gridTitle = "全部 \(AnalysisMetric.allCases.count) 项 · 本期中位数"
    var period = TrendPeriod.week {
        didSet { if oldValue != period { dismissedNoticeDay = nil } }
    }
    var metric = AnalysisMetric.stress {
        didSet {
            guard oldValue != metric else { return }
            dismissedNoticeDay = nil
            if comparisonMetric == metric { comparisonMetric = oldValue }
        }
    }
    var comparisonMetric: AnalysisMetric? {
        didSet { if comparisonMetric == metric { comparisonMetric = nil } }
    }
    var dismissedNoticeDay: Date?
    var gridExpanded = false

    mutating func selectFromGrid(_ option: AnalysisMetric) {
        metric = option
        gridExpanded = false
    }

    func series(in history: AnalysisHistory) -> AnalysisSeries {
        history.series(metric, in: period)
    }
}

enum AnalysisMetric: String, CaseIterable, Sendable {
    case stress = "压力"
    case variability = "心率变异性"
    case resting = "静息心率"
    case sleep = "睡眠时长"
    case exercise = "运动分钟"
    case daylight = "日光分钟"

    var unit: String {
        switch self {
        case .stress: return "分"
        case .variability: return "毫秒"
        case .resting: return "次/分"
        case .sleep: return "小时"
        case .exercise, .daylight: return "分钟"
        }
    }

    var explanation: String {
        switch self {
        case .stress:
            return "以此前 28 天心率变异性日均值的中位数为基线，至少需要 3 天记录。与基线相同为 50 分，每低 1% 加 1 分，每高 1% 减 1 分，限于 0 至 100 分。仅供个人趋势参考。"
        case .variability: return "取每天心率变异性的平均值，单位为毫秒。"
        case .resting: return "取每天的静息心率平均值。"
        case .sleep: return "按起床日统计夜间实际睡眠，只计核心睡眠、深睡和快速眼动。"
        case .exercise: return "按本地自然日统计系统合并后的每日累计锻炼时间，不是单次训练列表。"
        case .daylight: return "按本地自然日累计日光照射时间。"
        }
    }

    static func stressScore(variability: Double?, previousDays: [Double?]) -> Int? {
        let values = previousDays.suffix(RecoveryReport.historyDays).compactMap { DashboardMath.positive($0) }
        guard values.count >= 3, let baseline = DashboardMath.median(values),
              let current = DashboardMath.positive(variability) else { return nil }
        let difference = current - baseline
        let scaled = difference * 100
        let change = scaled.isFinite ? scaled / baseline : (difference / baseline) * 100
        if change >= 50 { return 0 }
        if change <= -50 { return 100 }
        return Int(exactly: (50 - change).rounded())
    }

    func validReading(_ input: Double?) -> Double? {
        switch self {
        case .stress:
            guard let input, input.isFinite, (0...100).contains(input) else { return nil }
            return input
        case .variability, .resting, .sleep: return DashboardMath.positive(input)
        case .exercise, .daylight: return DashboardMath.nonnegative(input)
        }
    }
}

struct AnalysisCompleteness {
    enum Coverage: Equatable {
        case days(valid: Int, missing: Int)
        case failed, pending
    }

    let totalDays: Int
    let coverage: Coverage
    let failedCount: Int
    let pendingCount: Int

    init(metric: AnalysisMetric, series: AnalysisSeries, history: AnalysisHistory) {
        totalDays = series.dailyValues.count
        failedCount = history.failed.count
        pendingCount = history.pending.count
        if history.pending.contains(metric) {
            coverage = .pending
        } else if history.failed.contains(metric) {
            coverage = .failed
        } else {
            let valid = series.points.count
            coverage = .days(valid: valid, missing: totalDays - valid)
        }
    }

    var summary: String {
        switch coverage {
        case .days(let valid, let missing): return "有效 \(valid) 天 · 缺失 \(missing) 天"
        case .failed: return "本项读取失败，无法统计有效和缺失天数。"
        case .pending: return "本项待授权，无法统计有效和缺失天数。"
        }
    }

    var status: String? {
        guard failedCount > 0 || pendingCount > 0 else { return nil }
        if failedCount == 0 { return "有 \(pendingCount) 项分析指标待授权。" }
        if pendingCount == 0 { return "有 \(failedCount) 项分析指标读取失败，请下拉重试。" }
        return "全部 \(AnalysisMetric.allCases.count) 项分析指标：读取失败 \(failedCount) 项，待授权 \(pendingCount) 项。"
    }
}

struct AnalysisGridReading {
    let value: String
    let unit: String
    let note: String?
    var accessibilityValue: String {
        guard !unit.isEmpty else { return value }
        return "本期中位数 \(value) \(unit)" + (note.map { "，\($0)" } ?? "")
    }

    init(metric: AnalysisMetric, period: TrendPeriod, history: AnalysisHistory?, access: HealthAccess) {
        switch access {
        case .checking: value = "读取中"
        case .unavailable: value = "设备不支持"
        case .needsRequest: value = "待授权"
        case .failed: value = "权限检查失败"
        case .requested:
            if let history {
                if history.pending.contains(metric) {
                    value = "待授权"
                } else if history.failed.contains(metric) {
                    value = "读取失败"
                } else {
                    let series = history.series(metric, in: period)
                    if let median = series.median {
                        value = MetricFormatter.trendNumber(median)
                        unit = metric.unit
                        note = series.provisionalNote
                        return
                    }
                    value = metric == .stress ? "记录不足" : "无记录"
                }
            } else {
                value = "读取中"
            }
        }
        unit = ""
        note = nil
    }
}

struct AnalysisTrend {
    let metric: AnalysisMetric
    let visibleHistory: AnalysisHistory?
    let overlay: AnalysisOverlay?
    let days: [Date]
    let series: AnalysisSeries
    let completeness: AnalysisCompleteness?
    let notice: AnalysisComparison?
    let noticeRule: String
    let noticeReason: String?
    let rangeLabel: String?
    let message: String?
    let isLoading: Bool
    let showsAccessGuide: Bool
    let showsEmptyExerciseList: Bool

    var recordedLabel: String? { series.points.isEmpty ? nil : "已记录 \(series.points.count) 天" }
    var noticeSummary: String? {
        guard let notice else { return nil }
        return "今日\(notice.differenceLabel)，已达阈值（\(notice.thresholdLabel)）。"
    }

    func readings(goals: DailyGoals) -> TrendReadings {
        TrendReadings(days: days, points: series.points, unit: metric.unit,
                      exerciseGoal: metric == .exercise ? goals[.exercise] : nil,
                      provisionalDays: metric == .sleep ? (visibleHistory?.ongoingSleepDays ?? []) : [],
                      seriesMedian: series.median)
    }

    init(selection: AnalysisSelection, history: AnalysisHistory?, access: HealthAccess, needsAccessGuide: Bool,
         at now: Date, calendar: Calendar) {
        let visible = access == .requested && history?.isCurrent(at: now, calendar: calendar) == true ? history : nil
        visibleHistory = visible
        let comparison = visible.flatMap { AnalysisOverlay(selection: selection, history: $0) }
        overlay = comparison
        let metric = selection.metric
        self.metric = metric
        let period = selection.period
        let window = visible?.dates(in: period) ?? period.dates(endingAt: now, calendar: calendar)
        days = window
        let selected = visible.map { selection.series(in: $0) } ?? AnalysisSeries(metric: metric, days: window, values: [:])
        series = selected
        completeness = visible.map { AnalysisCompleteness(metric: metric, series: selected, history: $0) }
        let assessment = AnalysisComparison.todayNotice(metric: metric, series: selected, today: window.last,
                                                        sleepOngoing: visible?.sleepOngoing == true,
                                                        dismissedDay: selection.dismissedNoticeDay)
        notice = assessment.notice
        noticeReason = assessment.reason
        noticeRule = AnalysisComparison.noticeRule(for: metric, period: period)
        let pending = visible?.pending.contains(metric) == true
        let failed = visible?.failed.contains(metric) == true
        showsAccessGuide = needsAccessGuide || pending || comparison?.secondary.pending == true
            || (!failed && visible?.hasRecords(in: period) == false)
        showsEmptyExerciseList = metric == .exercise && !pending && visible?.failed.contains(metric) == false
            && !window.isEmpty && selected.points.isEmpty
        rangeLabel = series.range.map { range in
            "本期范围 \(MetricFormatter.trendNumber(range.lowerBound)) – \(MetricFormatter.trendNumber(range.upperBound)) \(metric.unit)"
        }
        isLoading = access == .checking || (access == .requested && visible == nil)
        if isLoading {
            message = "正在读取近期记录…"
        } else if access == .failed {
            message = "权限检查失败，请解锁设备后下拉重试。"
        } else if failed {
            message = "读取失败，请解锁设备后下拉重试。"
        } else if access == .unavailable {
            message = "此设备不支持读取健康数据，无法显示趋势。"
        } else if access == .needsRequest {
            message = "获得读取权限后可查看趋势。"
        } else if pending {
            message = metric == .stress ? "心率变异性待授权，暂时无法计算压力分。" : "这项指标待授权，选择读取项目后可查看趋势。"
        } else if !series.points.isEmpty {
            message = nil
        } else if metric == .stress {
            message = "心率变异性记录不足，暂时无法计算压力分。"
        } else {
            message = "近 \(period.rawValue) 天暂无可读记录"
        }
    }
}

struct AnalysisSeries: Sendable {
    let axisDays: [Date]
    let dailyValues: [Double?]
    let points: [MetricTrend.Point]
    let median: Double?
    let range: ClosedRange<Double>?
    let verticalDomain: ClosedRange<Double>
    let provisionalNote: String?

    init(metric: AnalysisMetric, days: [Date], values: [Date: Double], ongoingSleepDays: Set<Date> = []) {
        if days.count > 4 {
            let last = days.count - 1
            axisDays = [days[0], days[(last + 1) / 3], days[last - (last + 1) / 3], days[last]]
        } else {
            axisDays = days
        }
        var series = 0
        var records: [MetricTrend.Point] = []
        let daily = days.map { metric.validReading(values[$0]) }
        dailyValues = daily
        for (day, reading) in zip(days, daily) {
            guard let value = reading else {
                series += 1
                continue
            }
            records.append(MetricTrend.Point(day: day, value: value, minimum: nil, maximum: nil, series: series))
        }
        points = records
        let provisional = metric == .sleep && records.contains { ongoingSleepDays.contains($0.day) }
        provisionalNote = provisional ? "含仍在记录的睡眠，时长暂计" : nil
        let numbers = records.map(\.value)
        median = DashboardMath.median(numbers)
        guard let low = numbers.min(), let high = numbers.max() else {
            range = nil
            verticalDomain = 0...1
            return
        }
        range = low...high
        if metric == .stress {
            verticalDomain = 0...100
        } else {
            let padding = max((high - low) * 0.2, high * 0.05, metric == .sleep ? 0.25 : 1)
            verticalDomain = max(0, low - padding)...min(Double.greatestFiniteMagnitude, high + padding)
        }
    }
}

struct AnalysisHistory: Sendable {
    let readAt: Date
    private let days: [Date]
    private let timeZone: TimeZone
    private let values: [AnalysisMetric: [Date: Double]]
    let failed: Set<AnalysisMetric>
    let pending: Set<AnalysisMetric>
    let ongoingSleepDays: Set<Date>
    private let debtDurations: [TimeInterval?]

    var sleepOngoing: Bool {
        guard let today = days.last else { return false }
        return ongoingSleepDays.contains(today)
    }

    func isCurrent(at now: Date, calendar: Calendar) -> Bool {
        now.timeIntervalSinceReferenceDate.isFinite && timeZone == calendar.timeZone
            && days.last == calendar.startOfDay(for: now)
    }

    func debt(goal: SleepGoal) -> SleepDebt? {
        guard !sleepOngoing, !failed.contains(.sleep), !pending.contains(.sleep) else { return nil }
        return SleepDebt(newestFirst: debtDurations, goal: goal)
    }

    func hasRecords(in period: TrendPeriod) -> Bool {
        let window = days.suffix(period.rawValue)
        return values.values.contains { readings in window.contains { readings[$0] != nil } }
    }

    init(at now: Date, calendar: Calendar, daily: [AnalysisMetric: [MetricTrend.Point]] = [:],
         nights: [SleepSummary] = [], failed: Set<AnalysisMetric> = [], pending: Set<AnalysisMetric> = []) {
        readAt = now
        let dates = TrendPeriod.month.dates(endingAt: now, calendar: calendar, precedingDays: RecoveryReport.historyDays)
        timeZone = calendar.timeZone
        days = Array(dates.suffix(TrendPeriod.month.rawValue))
        let waiting = pending.contains(.variability) ? pending.union([.stress]) : pending
        self.pending = waiting
        self.failed = (failed.contains(.variability) ? failed.union([.stress]) : failed).subtracting(waiting)
        guard !dates.isEmpty else {
            values = [:]
            ongoingSleepDays = []
            debtDurations = []
            return
        }
        let excluded = self.failed.union(waiting)
        var readings: [AnalysisMetric: [Date: Double]] = [:]
        for metric in [AnalysisMetric.variability, .resting, .exercise, .daylight] where !excluded.contains(metric) {
            for point in daily[metric] ?? [] {
                guard point.day.timeIntervalSinceReferenceDate.isFinite, point.day <= now else { continue }
                guard let value = metric.validReading(point.value) else { continue }
                readings[metric, default: [:]][calendar.startOfDay(for: point.day)] = value
            }
        }
        var durations: [Date: TimeInterval] = [:]
        var ongoing: Set<Date> = []
        for night in nights where !excluded.contains(.sleep) {
            guard night.endDate.timeIntervalSinceReferenceDate.isFinite, night.endDate <= now else { continue }
            guard let seconds = night.recordedSleepDuration else { continue }
            let wakeDay = calendar.startOfDay(for: night.endDate)
            readings[.sleep, default: [:]][wakeDay] = seconds / 3600
            if night.isOngoing {
                ongoing.insert(wakeDay)
            } else {
                durations[wakeDay] = seconds
            }
        }
        ongoingSleepDays = ongoing
        debtDurations = dates.suffix(SleepDebt.windowNights).reversed().map { durations[$0] }
        var history: [Double?] = []
        for date in dates where !excluded.contains(.stress) {
            let variability = readings[.variability]?[date]
            if let score = AnalysisMetric.stressScore(variability: variability, previousDays: history) {
                readings[.stress, default: [:]][date] = Double(score)
            }
            history.append(variability)
        }
        values = readings
    }

    func dates(in period: TrendPeriod) -> [Date] {
        Array(days.suffix(period.rawValue))
    }

    func series(_ metric: AnalysisMetric, in period: TrendPeriod, excludingOngoingSleep: Bool = false) -> AnalysisSeries {
        var readings = values[metric] ?? [:]
        if excludingOngoingSleep && metric == .sleep {
            for day in ongoingSleepDays { readings.removeValue(forKey: day) }
        }
        return AnalysisSeries(metric: metric, days: dates(in: period), values: readings, ongoingSleepDays: ongoingSleepDays)
    }
}
