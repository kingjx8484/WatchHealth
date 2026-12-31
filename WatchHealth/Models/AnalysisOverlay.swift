import Foundation

struct AnalysisOverlay {
    struct Point: Identifiable {
        let day: Date
        let value: Double
        let position: Double
        let segment: String
        var id: Date { day }
    }

    struct Line {
        let metric: AnalysisMetric
        let points: [Point]
        let pending: Bool
        let summary: String
        private let ongoing: Set<Date>
        private let digits: Int

        init(metric: AnalysisMetric, period: TrendPeriod, history: AnalysisHistory) {
            self.metric = metric
            pending = history.pending.contains(metric)
            ongoing = metric == .sleep ? history.ongoingSleepDays.intersection(history.dates(in: period)) : []
            let source = history.series(metric, in: period, excludingOngoingSleep: true)
            guard let range = source.range else {
                points = []
                digits = 2
                if pending {
                    summary = "待授权"
                } else if history.failed.contains(metric) {
                    summary = "读取失败，请下拉重试"
                } else if !ongoing.isEmpty {
                    summary = "睡眠仍在记录，暂不比较"
                } else {
                    summary = metric == .stress ? "记录不足，无法计算压力分" : "本期无记录"
                }
                return
            }
            points = source.points.map { point in
                let position = DashboardMath.position(point.value, in: range) * 100
                return Point(day: point.day, value: point.value, position: position,
                             segment: "\(metric.rawValue)-\(point.series)")
            }
            let varies = range.upperBound > range.lowerBound
            let precision = varies ? (2...6).first { places in
                Self.label(range.lowerBound, digits: places) != Self.label(range.upperBound, digits: places)
            } ?? 6 : 2
            digits = precision
            let low = Self.label(range.lowerBound, digits: precision)
            let high = Self.label(range.upperBound, digits: precision)
            let values = varies && low != high ? "\(low) 至 \(high)" : low
            let precisionNote = varies && low == high ? "，差异小于显示精度，按原值绘图" : ""
            let note = ongoing.isEmpty ? "" : "，进行中的睡眠未计入"
            summary = "有效 \(points.count) 天 · \(values) \(metric.unit)\(precisionNote)\(note)"
        }

        private static func label(_ value: Double, digits: Int) -> String {
            guard digits > 2 else { return MetricFormatter.trendNumber(value) }
            let text = MetricFormatter.number(value, digits: digits)
            if value != 0 && (text == "0" || text == "-0") { return MetricFormatter.trendNumber(value) }
            return text
        }

        func reading(_ value: Double) -> String {
            Self.label(value, digits: digits)
        }

        func value(on day: Date) -> Double? {
            points.first { $0.day == day }?.value
        }

        func missingLabel(on day: Date) -> String {
            if ongoing.contains(day) { return "记录中，暂不比较" }
            return metric == .stress ? "当日无法计算压力分" : "当日无记录"
        }
    }

    static let scaleExplanation = "纵轴是各项在本期的相对位置：最低 0，最高 100，数值不变时居中。缺日断线。"
    let primary: Line
    let secondary: Line
    let period: TrendPeriod
    let sharedDays: Int
    let defaultDay: Date?

    init?(selection: AnalysisSelection, history: AnalysisHistory) {
        guard let other = selection.comparisonMetric, other != selection.metric else { return nil }
        period = selection.period
        primary = Line(metric: selection.metric, period: selection.period, history: history)
        secondary = Line(metric: other, period: selection.period, history: history)
        let firstDays = Set(primary.points.map(\.day))
        let secondDays = Set(secondary.points.map(\.day))
        let common = firstDays.intersection(secondDays)
        sharedDays = common.count
        defaultDay = common.max() ?? firstDays.union(secondDays).max()
    }

    var hasPoints: Bool { defaultDay != nil }

    var accessibilitySummary: String {
        let overlap = primary.points.isEmpty || secondary.points.isEmpty ? "" : "两项同日有记录 \(sharedDays) 天。"
        return "近 \(period.rawValue) 天双指标对比。实线：\(primary.metric.rawValue)，\(primary.summary)。"
            + "虚线：\(secondary.metric.rawValue)，\(secondary.summary)。" + overlap + Self.scaleExplanation
    }
}
