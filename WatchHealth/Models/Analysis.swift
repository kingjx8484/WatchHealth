import Foundation

struct AnalysisSelection: Equatable, Sendable {
    static let gridTitle = "全部 \(AnalysisMetric.allCases.count) 项 · 本期中位数"
    var period = TrendPeriod.week
    var metric = AnalysisMetric.stress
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

    func number(_ value: Double?) -> String {
        self == .sleep ? MetricFormatter.sleepHours(value, digits: 2) : MetricFormatter.number(value, digits: 1)
    }

    var explanation: String {
        switch self {
        case .stress:
            return "以此前 28 天心率变异性日均值的中位数为基线，至少需要 3 天记录。与基线相同为 50 分，每低 1% 加 1 分，每高 1% 减 1 分，限于 0 至 100 分。仅供个人趋势参考。"
        case .variability: return "取每天心率变异性的平均值，单位为毫秒。"
        case .resting: return "取每天的静息心率平均值。"
        case .sleep: return "按起床日统计夜间实际睡眠，只计核心睡眠、深睡和快速眼动。"
        case .exercise: return "按本地自然日累计锻炼时间。"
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

struct AnalysisTrend {
    let days: [Date]
    let series: AnalysisSeries
    let rangeLabel: String?
    let message: String?
    let showsAccessGuide: Bool

    var recordedLabel: String? { series.points.isEmpty ? nil : "已记录 \(series.points.count) 天" }

    init(selection: AnalysisSelection, history: AnalysisHistory?, access: HealthAccess, needsAccessGuide: Bool,
         at now: Date, calendar: Calendar) {
        let visible = access == .requested ? history : nil
        let metric = selection.metric
        let period = selection.period
        let window = visible?.dates(in: period) ?? period.dates(endingAt: now, calendar: calendar)
        days = window
        series = visible.map { selection.series(in: $0) } ?? AnalysisSeries(metric: metric, days: window, values: [:])
        showsAccessGuide = needsAccessGuide || visible?.hasRecords(in: period) == false
        rangeLabel = series.range.map { range in
            "本期范围 \(metric.number(range.lowerBound)) – \(metric.number(range.upperBound)) \(metric.unit)"
        }
        if access == .checking || (access == .requested && visible == nil) {
            message = "正在读取近期记录…"
        } else if access == .failed || visible?.failed.contains(metric) == true {
            message = "读取失败，请解锁设备后下拉重试。"
        } else if access != .requested {
            message = "获得读取权限后可查看趋势。"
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

    init(metric: AnalysisMetric, days: [Date], values: [Date: Double]) {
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
    private let days: [Date]
    private let values: [AnalysisMetric: [Date: Double]]
    let failed: Set<AnalysisMetric>

    func hasRecords(in period: TrendPeriod) -> Bool {
        let window = days.suffix(period.rawValue)
        return values.values.contains { readings in window.contains { readings[$0] != nil } }
    }

    init(at now: Date, calendar: Calendar, daily: [AnalysisMetric: [MetricTrend.Point]] = [:],
         nights: [SleepSummary] = [], failed: Set<AnalysisMetric> = []) {
        let dates = TrendPeriod.month.dates(endingAt: now, calendar: calendar, precedingDays: RecoveryReport.historyDays)
        days = Array(dates.suffix(TrendPeriod.month.rawValue))
        self.failed = failed.contains(.variability) ? failed.union([.stress]) : failed
        guard !dates.isEmpty else {
            values = [:]
            return
        }
        var readings: [AnalysisMetric: [Date: Double]] = [:]
        for metric in [AnalysisMetric.variability, .resting, .exercise, .daylight] {
            for point in daily[metric] ?? [] {
                guard point.day.timeIntervalSinceReferenceDate.isFinite, point.day <= now else { continue }
                guard let value = metric.validReading(point.value) else { continue }
                readings[metric, default: [:]][calendar.startOfDay(for: point.day)] = value
            }
        }
        for night in nights where night.endDate.timeIntervalSinceReferenceDate.isFinite && night.endDate <= now {
            guard let seconds = night.recordedSleepDuration else { continue }
            readings[.sleep, default: [:]][calendar.startOfDay(for: night.endDate)] = seconds / 3600
        }
        var history: [Double?] = []
        for date in dates {
            let variability = readings[.variability]?[date]
            if let score = AnalysisMetric.stressScore(variability: variability, previousDays: history) {
                readings[.stress, default: [:]][date] = Double(score)
            }
            history.append(variability)
        }
        for metric in self.failed { readings[metric] = nil }
        values = readings
    }

    func dates(in period: TrendPeriod) -> [Date] {
        Array(days.suffix(period.rawValue))
    }

    func series(_ metric: AnalysisMetric, in period: TrendPeriod) -> AnalysisSeries {
        AnalysisSeries(metric: metric, days: dates(in: period), values: values[metric] ?? [:])
    }
}
