import Charts
import Foundation
import HealthKit
import SwiftUI

struct SleepTimeline: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var chartHeight: CGFloat = 170
    let summary: SleepSummary

    var body: some View {
        Section("睡眠分期时间线") {
            Chart(summary.segments) { segment in
                BarMark(
                    xStart: .value("开始", segment.start),
                    xEnd: .value("结束", segment.end),
                    y: .value("分期", MetricFormatter.sleepStage(segment.stage)),
                    height: .fixed(18)
                )
                .foregroundStyle(HealthStyle.sleepStageColor(segment.stage))
            }
            .chartYScale(domain: SleepSummary.stages.reversed().map { MetricFormatter.sleepStage($0) })
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: typeSize >= .xxLarge ? 2 : 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: Date.FormatStyle().hour().minute())
                }
            }
            .frame(height: chartHeight)
            .padding(.vertical, 8)
            .accessibilityLabel("睡眠分期时间线")
            .accessibilityValue(summary.timelineDescription)
            .accessibilityHint("下方分段明细列出各段起止时间和时长。")
        }

        Section("分段明细") {
            ForEach(summary.timelineRows(calendar: .current)) { row in
                SleepSegmentRow(row: row)
            }
        }
    }
}

extension HealthStyle {
    static func sleepStageColor(_ stage: HKCategoryValueSleepAnalysis) -> Color {
        switch stage {
        case .awake: return amber
        case .asleepREM: return aqua
        case .asleepCore: return blue
        case .asleepDeep: return purple
        default: return muted
        }
    }
}

struct SleepSegmentRow: View {
    let row: SleepSummary.TimelineRow

    var body: some View {
        let time = row.timeLabel
        let duration = row.durationLabel
        HStack(spacing: 10) {
            if let stage = row.stage {
                Circle().fill(HealthStyle.sleepStageColor(stage)).frame(width: 9, height: 9)
            } else {
                Circle().stroke(.secondary).frame(width: 9, height: 9)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(row.title) · \(duration)").font(.subheadline.weight(.medium))
                Text(time).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(time)，\(row.title)，\(duration)")
    }
}
