import Charts
import Foundation
import SwiftUI

struct AnalysisOverlayView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let overlay: AnalysisOverlay
    let axisDays: [Date]
    let readings: TrendReadings
    @Binding var selectedDay: Date?

    var body: some View {
        let selected = readings.selection(selectedDay ?? overlay.defaultDay)?.day
        VStack(alignment: .leading, spacing: 18) {
            if overlay.hasPoints, let first = axisDays.first, let last = axisDays.last, first < last, let selected {
                chart(domain: first...last, selected: selected)
                    .trendSelection($selectedDay, readings: readings, placement: .point)
                Text("纵轴为各项的相对位置，缺日断线。").font(.footnote).foregroundStyle(HealthStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !overlay.primary.points.isEmpty && !overlay.secondary.points.isEmpty && overlay.sharedDays == 0 {
                    Text("两项没有同日读数，不能逐日对照。")
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                }
                dateMenu(selected)
            }
            legend(overlay.primary, dashed: false, selected: selected)
            Divider()
            legend(overlay.secondary, dashed: true, selected: selected)
            DisclosureGroup("对比口径") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(AnalysisOverlay.scaleExplanation)
                    Text("默认选最近的共同记录日；没有共同记录时，选最近有读数的一天。今天统计至读取时。")
                    ForEach([overlay.primary.metric, overlay.secondary.metric], id: \.self) { metric in
                        Text("\(metric.rawValue)：\(metric.explanation)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
                .font(.footnote).foregroundStyle(HealthStyle.muted)
            }
            .font(.body.weight(.medium))
        }
    }

    private func dateMenu(_ selected: Date) -> some View {
        let style = Date.FormatStyle().month().day().weekday(.abbreviated).locale(Locale(identifier: "zh_CN"))
        return Menu {
            ForEach(readings.rows.reversed()) { row in
                Button(row.day.formatted(style)) { selectedDay = row.day }
            }
        } label: {
            Label("\(selected.formatted(style)) · 当日读数", systemImage: "calendar")
                .font(.headline).lineLimit(nil).fixedSize(horizontal: false, vertical: true).frame(minHeight: 48)
        }
        .accessibilityLabel("选择对比日期")
        .accessibilityValue(selected.formatted(style))
    }

    private func legend(_ line: AnalysisOverlay.Line, dashed: Bool, selected: Date?) -> some View {
        let metric = line.metric
        let style = dashed ? "虚线" : "实线"
        let title = line.points.isEmpty ? "\(metric.rawValue)（\(metric.unit)）" : metric.rawValue
        return VStack(alignment: .leading, spacing: 8) {
            CardRow {
                Label("\(style) · \(title)", systemImage: dashed ? "square.fill" : "circle.fill")
                    .font(.title3.bold()).foregroundStyle(metric.color)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                if let selected, !line.points.isEmpty {
                    if let value = line.value(on: selected) {
                        ReadingLine(value: MetricFormatter.trendNumber(value), unit: metric.unit)
                    } else {
                        Text(line.missingLabel(on: selected)).font(.headline).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text(line.summary).font(.body).foregroundStyle(HealthStyle.muted)
                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func chart(domain: ClosedRange<Date>, selected: Date) -> some View {
        let compact = DashboardLayout(typeSize: typeSize).stacked
        return Chart {
            RuleMark(x: .value("选中日期", selected)).foregroundStyle(HealthStyle.muted.opacity(0.5))
            marks(overlay.primary, dashed: false)
            marks(overlay.secondary, dashed: true)
        }
        .chartXScale(domain: domain, range: .plotDimension(startPadding: 12, endPadding: 12))
        .chartYScale(domain: 0.0...100.0, range: .plotDimension(startPadding: 8, endPadding: 8))
        .chartXAxis {
            AxisMarks(values: compact ? [domain.lowerBound, domain.upperBound] : axisDays) { _ in
                AxisValueLabel(format: Date.FormatStyle().month(.defaultDigits).day().locale(Locale(identifier: "zh_CN")))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0.0, 50.0, 100.0]) { _ in
                AxisGridLine().foregroundStyle(HealthStyle.track)
                AxisValueLabel()
            }
        }
        .chartLegend(.hidden).frame(height: typeSize.isAccessibilitySize ? 320 : 240)
        .accessibilityElement(children: .ignore).accessibilityLabel(overlay.accessibilitySummary)
    }

    @ChartContentBuilder
    private func marks(_ line: AnalysisOverlay.Line, dashed: Bool) -> some ChartContent {
        let symbolArea: CGFloat = overlay.period == .week ? 80 : 30
        ForEach(line.points) { point in
            let day = PlottableValue<Date>.value("日期", point.day)
            let position = PlottableValue<Double>.value("相对位置", point.position)
            LineMark(x: day, y: position, series: .value("连续记录", point.segment))
                .lineStyle(StrokeStyle(lineWidth: dashed ? 2.5 : 3.5, lineCap: .round, lineJoin: .round,
                                       dash: dashed ? [6, 5] : []))
                .foregroundStyle(line.metric.color)
            if dashed {
                PointMark(x: day, y: position).symbol(.square).symbolSize(symbolArea * 0.45).foregroundStyle(line.metric.color)
            } else {
                PointMark(x: day, y: position).symbolSize(symbolArea).foregroundStyle(line.metric.color)
            }
        }
    }
}
