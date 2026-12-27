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
            Chart(trend.points) { point in
                if showsBars {
                    BarMark(
                        x: .value("日期", point.day, unit: .day),
                        y: .value("累计", point.value)
                    )
                    .foregroundStyle(.teal)
                } else {
                    if let minimum = point.minimum, let maximum = point.maximum {
                        RuleMark(
                            x: .value("日期", point.day, unit: .day),
                            yStart: .value("最低", minimum), yEnd: .value("最高", maximum)
                        )
                        .lineStyle(StrokeStyle(lineWidth: 4, lineCap: .round))
                        .foregroundStyle(Color.pink.opacity(0.35))
                    }
                    LineMark(
                        x: .value("日期", point.day, unit: .day),
                        y: .value("均值", point.value),
                        series: .value("连续记录", point.series)
                    )
                    .foregroundStyle(.teal)
                    PointMark(
                        x: .value("日期", point.day, unit: .day),
                        y: .value("均值", point.value)
                    )
                    .foregroundStyle(.teal)
                }
            }
            .chartXScale(domain: trend.domain)
            .chartYScale(domain: .automatic(includesZero: showsBars))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) {
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                }
            }
            .frame(height: 210)
        }
        .padding(.vertical, 8)
    }
}
