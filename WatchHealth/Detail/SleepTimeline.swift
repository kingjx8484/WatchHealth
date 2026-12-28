import Charts
import Foundation
import HealthKit
import SwiftUI

struct SleepTimeline: View {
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
                .foregroundStyle(color(for: segment.stage))
            }
            .chartYScale(domain: SleepSummary.stages.reversed().map { MetricFormatter.sleepStage($0) })
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: Date.FormatStyle().hour().minute())
                }
            }
            .frame(height: 170)
            .padding(.vertical, 8)
        }

        Section("分段明细") {
            ForEach(summary.segments) { segment in
                HStack {
                    Circle().fill(color(for: segment.stage)).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(MetricFormatter.sleepStage(segment.stage)).font(.subheadline.weight(.medium))
                        Text("\(clock(segment.start)) – \(clock(segment.end))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(MetricFormatter.duration(segment.duration)).font(.subheadline)
                }
                .monospacedDigit()
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().locale(Locale(identifier: "zh_CN")))
    }

    private func color(for stage: HKCategoryValueSleepAnalysis) -> Color {
        switch stage {
        case .awake: return .orange
        case .asleepREM: return .teal
        case .asleepCore: return .blue
        case .asleepDeep: return .indigo
        default: return .secondary
        }
    }
}
