import Foundation

struct WeeklyReport: Equatable {
    struct Row: Identifiable, Equatable {
        let metric: AnalysisMetric
        let median: Double
        let days: Int
        var id: AnalysisMetric { metric }
        var valueLabel: String { "\(MetricFormatter.trendNumber(median)) \(metric.unit)" }
        var coverage: String { "有效 \(days) / 7 天" }
    }

    static let lifetime: TimeInterval = 300
    private let readAt: Date
    let rangeLabel: String
    let rows: [Row]
    let note: String
    var accessibilityText: String {
        let labels = rows.map { "\($0.metric.rawValue)，\($0.valueLabel)，\($0.coverage)" }
        return (["近 7 天 · 每日读数中位数", rangeLabel] + labels + [note]).joined(separator: "。")
    }

    static func row(for metric: AnalysisMetric, history: AnalysisHistory) -> Row? {
        guard !history.failed.contains(metric), !history.pending.contains(metric) else { return nil }
        let points = history.series(metric, in: .week).points
        let values = points.filter { metric != .sleep || !history.ongoingSleepDays.contains($0.day) }.map(\.value)
        guard let median = DashboardMath.median(values) else { return nil }
        return Row(metric: metric, median: median, days: values.count)
    }

    static func unavailableReason(for metric: AnalysisMetric, history: AnalysisHistory) -> String? {
        if history.pending.contains(metric) { return "待授权" }
        if history.failed.contains(metric) { return "读取失败" }
        guard row(for: metric, history: history) == nil else { return nil }
        switch metric {
        case .stress: return "心率变异性记录不足，暂时无法计算压力分"
        case .sleep: return "暂无已结束的夜间记录"
        default: return "近 7 天无记录"
        }
    }

    init?(history: AnalysisHistory, selected: Set<AnalysisMetric>, calendar: Calendar) {
        let dates = history.dates(in: .week)
        guard !selected.isEmpty, dates.count == 7, let first = dates.first, let last = dates.last,
              history.isCurrent(at: history.readAt, calendar: calendar) else { return nil }
        var included: [Row] = []
        for metric in AnalysisMetric.allCases where selected.contains(metric) {
            guard let row = Self.row(for: metric, history: history) else { return nil }
            included.append(row)
        }
        func dateLabel(_ date: Date) -> String {
            "\(calendar.component(.year, from: date))年\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日"
        }
        readAt = history.readAt
        rangeLabel = dateLabel(first) + " 至 " + dateLabel(last)
        rows = included
        note = "今天截至读取时，缺失日不补零。" + (selected.contains(.sleep) ? "睡眠按起床日统计，未结束的夜晚不计入。" : "")
    }

    func matches(_ refreshed: AnalysisHistory, opened: Date, at now: Date, calendar: Calendar) -> Bool {
        let age = now.timeIntervalSince(opened)
        guard age >= 0, age < Self.lifetime, readAt <= opened, refreshed.readAt == readAt,
              refreshed.isCurrent(at: now, calendar: calendar) else { return false }
        return self == WeeklyReport(history: refreshed, selected: Set(rows.map(\.metric)), calendar: calendar)
    }
}
