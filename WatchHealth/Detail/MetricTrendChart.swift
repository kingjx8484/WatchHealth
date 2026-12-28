import Charts
import Foundation
import SwiftUI

struct MetricTrendChart: View {
    let trend: MetricTrend

    private var showsBars: Bool {
        trend.aggregation == .sum || trend.aggregation == .count
    }

    private var caption: String {
        switch trend.aggregation {
        case .sum: return "每日累计"
        case .count: return "每日记录次数"
        case .average: return "每日均值"
        case .averageAndRange: return "每日均值 · 竖线为最低至最高值"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(caption)（\(trend.unit)）")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Chart(trend.points) { point in marks(for: point) }
            .chartXScale(domain: trend.domain)
            .chartYScale(domain: .automatic(includesZero: showsBars))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: Date.FormatStyle().month(.defaultDigits).day())
                }
            }
            .frame(height: 210)
        }
        .padding(.vertical, 8)
    }

    @ChartContentBuilder
    private func marks(for point: MetricTrend.Point) -> some ChartContent {
        let day = PlottableValue<Date>.value("日期", point.day, unit: .day)
        if showsBars {
            BarMark(x: day, y: .value("累计", point.value))
                .foregroundStyle(Color.teal)
        } else {
            if let minimum = point.minimum, let maximum = point.maximum {
                RuleMark(x: day, yStart: .value("最低", minimum), yEnd: .value("最高", maximum))
                    .lineStyle(StrokeStyle(lineWidth: 4, lineCap: .round))
                    .foregroundStyle(Color.pink.opacity(0.35))
            }
            let average = PlottableValue<Double>.value("均值", point.value)
            LineMark(x: day, y: average, series: .value("连续记录", point.series))
                .foregroundStyle(Color.teal)
            PointMark(x: day, y: average)
                .foregroundStyle(Color.teal)
        }
    }
}
