import Charts
import Foundation
import SwiftUI

struct MetricTrendChart: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let trend: MetricTrend
    private let readings: TrendReadings
    @State private var selectedDay: Date?

    init(trend: MetricTrend, exerciseGoal: Int? = nil) {
        self.trend = trend
        readings = TrendReadings(days: trend.days, points: trend.points, unit: trend.unit, exerciseGoal: exerciseGoal)
    }

    private var showsBars: Bool {
        trend.aggregation == .sum || trend.aggregation == .count
    }

    private var caption: String {
        switch trend.aggregation {
        case .sum: return "每日累计"
        case .count: return "按开始日统计每日记录次数"
        case .average: return "每日均值"
        case .averageAndRange: return "每日均值 · 竖线为最低至最高值"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(caption)（\(trend.unit)）")
                .font(.body)
                .foregroundStyle(.secondary)
            if trend.aggregation == .count {
                Text("今日次数与趋势按开始时间统计；原始记录和导出按结束时间筛选，跨午夜时日期可能不同。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Chart {
                ForEach(trend.points) { point in marks(for: point) }
                if let row = readings.selection(selectedDay) {
                    RuleMark(x: .value("选中日期", row.day, unit: .day))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(HealthStyle.muted)
                        .accessibilityHidden(true)
                }
            }
            .chartXScale(domain: trend.domain)
            .chartYScale(domain: .automatic(includesZero: showsBars))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: typeSize.isAccessibilitySize ? 2 : 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: Date.FormatStyle().month(.defaultDigits).day())
                }
            }
            .trendSelection($selectedDay, readings: readings, placement: .dayInterval)
            .frame(height: typeSize.isAccessibilitySize ? 280 : 210)
            .accessibilityLabel("\(caption)趋势，近 \(trend.days.count) 天，单位\(trend.unit)")
            if let median = readings.median {
                VStack(alignment: .leading, spacing: 6) {
                    Text("近 \(trend.days.count) 天有 \(readings.recorded) 天记录 · 本期中位数").font(.headline)
                    ReadingLine(value: MetricFormatter.trendNumber(median), unit: trend.unit)
                }
                .accessibilityElement(children: .combine)
            }
            TrendReadingList(readings: readings, selection: $selectedDay)
        }
        .onChange(of: trend.days) { selectedDay = nil }
        .padding(.vertical, 8)
    }

    @ChartContentBuilder
    private func marks(for point: MetricTrend.Point) -> some ChartContent {
        let day = PlottableValue<Date>.value("日期", point.day, unit: .day)
        if showsBars {
            BarMark(x: day, y: .value("累计", point.value))
                .foregroundStyle(HealthStyle.teal)
        } else {
            if let minimum = point.minimum, let maximum = point.maximum {
                RuleMark(x: day, yStart: .value("最低", minimum), yEnd: .value("最高", maximum))
                    .lineStyle(StrokeStyle(lineWidth: 4, lineCap: .round))
                    .foregroundStyle(HealthStyle.rose.opacity(0.85))
            }
            let average = PlottableValue<Double>.value("均值", point.value)
            LineMark(x: day, y: average, series: .value("连续记录", point.series))
                .foregroundStyle(HealthStyle.teal)
            PointMark(x: day, y: average)
                .foregroundStyle(HealthStyle.teal)
                .accessibilityHidden(true)
        }
    }
}
