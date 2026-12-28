import Foundation

struct AnalysisComparison: Identifiable {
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
        guard series.points.count >= 3, let latest = series.points.last,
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

    private var threshold: Threshold {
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
        switch threshold {
        case .relative(let percent):
            guard relativeMagnitude.isFinite else { return false }
            required = median * (Double(percent) / 100)
        case .absolute(let amount, _): required = amount
        }
        let tolerance = max(value.ulp, median.ulp)
        return required > 0 && required - abs(difference) <= tolerance
    }

    var thresholdLabel: String {
        switch threshold {
        case .relative(let percent): return "\(percent)%"
        case .absolute(_, let label): return label
        }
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
        for metric in metrics {
            if metric == .sleep && history.sleepOngoing { continue }
            let series = history.series(metric, in: period)
            if series.points.count >= 3 { hasEnoughDays = true }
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
        } else if hasEnoughDays {
            emptyMessage = "可比较的最新日值与中位数相同，或中位数为零，暂无相对变化可列出。"
        } else {
            emptyMessage = "暂无可比较的指标，每项至少需要 3 天有效记录。"
        }
    }
}
