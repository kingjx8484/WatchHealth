import Foundation

struct AnalysisComparison: Identifiable {
    static let minimumDays = 3
    let metric: AnalysisMetric
    let day: Date
    let recorded: Int
    let value: Double
    let median: Double
    var id: AnalysisMetric { metric }
    var difference: Double { value - median }
    var relativeMagnitude: Double { abs(difference) / median }
    var differenceLabel: String { MetricFormatter.medianDifference(difference, unit: metric.unit) }

    init?(metric: AnalysisMetric, series: AnalysisSeries) {
        guard series.points.count >= Self.minimumDays, let latest = series.points.last,
              let middle = DashboardMath.positive(series.median) else { return nil }
        self.metric = metric
        day = latest.day
        recorded = series.points.count
        value = latest.value
        median = middle
    }

    private enum Threshold {
        case relative(Int), absolute(Double, String)
    }

    private static func threshold(for metric: AnalysisMetric) -> Threshold {
        switch metric {
        case .variability: return .relative(20)
        case .resting: return .relative(10)
        case .stress: return .absolute(10, "10 分")
        case .sleep: return .absolute(1, "60 分钟")
        case .exercise, .daylight: return .absolute(30, "30 分钟")
        }
    }

    var meetsThreshold: Bool {
        guard value > 0, difference != 0 else { return false }
        let required: Double
        switch Self.threshold(for: metric) {
        case .relative(let percent):
            guard relativeMagnitude.isFinite else { return false }
            required = median * (Double(percent) / 100)
        case .absolute(let amount, _): required = amount
        }
        let tolerance = max(value.ulp, median.ulp)
        return required > 0 && required - abs(difference) <= tolerance
    }

    var thresholdLabel: String { Self.thresholdLabel(for: metric) }

    private static func thresholdLabel(for metric: AnalysisMetric) -> String {
        switch threshold(for: metric) {
        case .relative(let percent): return "\(percent)%"
        case .absolute(_, let label): return label
        }
    }

    static func todayNotice(metric: AnalysisMetric, series: AnalysisSeries, today: Date?, sleepOngoing: Bool,
                            dismissedDay: Date?) -> (notice: AnalysisComparison?, reason: String?) {
        guard let today, let latest = series.points.last else { return (nil, nil) }
        if metric == .sleep && sleepOngoing { return (nil, "睡眠仍在记录，结束后再比较。") }
        guard latest.day == today else { return (nil, "今天无有效读数，不用之前的记录代替。") }
        guard series.points.count >= minimumDays else {
            return (nil, "本期只有 \(series.points.count) 天有效记录，暂不比较。")
        }
        guard latest.value > 0 else { return (nil, "今日值为零，计入统计但不触发提示。") }
        guard let comparison = AnalysisComparison(metric: metric, series: series) else {
            return (nil, "本期中位数为零，暂不提示。")
        }
        guard comparison.meetsThreshold else {
            return (nil, "按未舍入的读数计算，今天的变化未达到 \(comparison.thresholdLabel)。")
        }
        guard dismissedDay != today else { return (nil, "已关闭本项今天的趋势提示。") }
        return (comparison, nil)
    }

    static func noticeRule(for metric: AnalysisMetric, period: TrendPeriod = .week) -> String {
        var rule = "近 \(period.rawValue) 天（含今天）至少有 \(minimumDays) 天有效记录，今日值与本期中位数均为正，且高出或低于中位数至少 \(thresholdLabel(for: metric)) 时提示。"
        if metric == .sleep { rule += "睡眠仍在记录时不提示。" }
        if metric == .exercise || metric == .daylight || metric == .stress {
            rule += "零值计入统计，但今日值或中位数为零时不提示。"
        }
        return rule + "仅供个人趋势参考。"
    }
}

struct AnalysisInsights {
    let highlights: [AnalysisComparison]
    let debt: SleepDebt?
    let failed: [AnalysisMetric]
    let pending: [AnalysisMetric]
    let emptyMessage: String?

    init(history: AnalysisHistory, period: TrendPeriod, goal: SleepGoal) {
        let metrics = AnalysisMetric.allCases
        failed = metrics.filter { history.failed.contains($0) }
        pending = metrics.filter { history.pending.contains($0) }
        debt = history.debt(goal: goal)
        var candidates: [AnalysisComparison] = []
        var hasEnoughDays = false
        var deferredSleep = false
        for metric in metrics {
            let series = history.series(metric, in: period)
            if metric == .sleep, let latest = series.points.last, history.ongoingSleepDays.contains(latest.day) {
                deferredSleep = series.points.count >= AnalysisComparison.minimumDays
                continue
            }
            if series.points.count >= AnalysisComparison.minimumDays { hasEnoughDays = true }
            guard let comparison = AnalysisComparison(metric: metric, series: series),
                  comparison.difference != 0, comparison.relativeMagnitude.isFinite else { continue }
            candidates.append(comparison)
        }
        let ranked = candidates.sorted { $0.relativeMagnitude > $1.relativeMagnitude }
        highlights = Array(ranked.prefix(2))
        if !highlights.isEmpty {
            emptyMessage = nil
        } else if failed.count + pending.count == metrics.count {
            emptyMessage = "本次没有可读取的分析指标，暂时无法比较。"
        } else if deferredSleep {
            emptyMessage = "最新一晚的睡眠仍在记录，时长暂不参与排名。其他指标暂无可列出的变化。"
        } else if hasEnoughDays {
            emptyMessage = "可比较的最新日值与中位数相同，或中位数为零，暂无相对变化可列出。"
        } else {
            emptyMessage = "暂无可比较的指标，每项至少需要 \(AnalysisComparison.minimumDays) 天有效记录。"
        }
    }
}
