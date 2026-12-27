import Foundation
import HealthKit
import SwiftUI

@MainActor
struct SleepDetailView: View {
    @Environment(HomeModel.self) private var home
    let metric: HealthMetric
    let manager: HealthKitManager
    @State private var showWeek = false
    @State private var nights: QueryResult<[SleepSummary]>?

    var body: some View {
        DetailList(metric: metric, manager: manager) {
            Section {
                Picker("睡眠范围", selection: $showWeek) {
                    Text("最近一晚").tag(false)
                    Text("最近 7 晚").tag(true)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("按起床日统计前一晚 18:00 至当日 12:00 的记录。实际睡着只计核心睡眠、深度睡眠和 REM。")
            }

            switch nights {
            case .none:
                ProgressView("正在读取睡眠分期…")
            case .some(.empty):
                Text("最近 7 晚暂无可读的睡眠分期").foregroundStyle(.secondary)
            case .some(.failed):
                Button("睡眠分期读取失败，点击重试") { Task { await loadNights() } }
            case .some(.value(let summaries)):
                if showWeek {
                    Section("每晚汇总") {
                        ForEach(summaries) { summary in
                            SleepSummaryRow(summary: summary)
                        }
                    }
                } else if let latest = summaries.first(where: { !$0.segments.isEmpty }) {
                    Section("最近有分期记录的一晚") {
                        SleepSummaryRow(summary: latest)
                    }
                    SleepTimeline(summary: latest)
                }
            }
        }
        .task { await loadNights() }
        .id(home.revisions[metric.id, default: 0])
    }

    private func loadNights() async {
        nights = nil
        let response = await manager.sleepNights(at: Date())
        guard !Task.isCancelled else { return }
        nights = response
    }
}

private struct SleepSummaryRow: View {
    let summary: SleepSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary.endDate.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN"))))
                .font(.headline)
            if summary.segments.isEmpty {
                Text("暂无分期记录").font(.subheadline).foregroundStyle(.secondary)
            } else {
                LabeledContent("实际睡着", value: MetricFormatter.duration(summary.asleepDuration))
                    .font(.headline)
                LabeledContent("分期合计（含清醒）", value: MetricFormatter.duration(summary.totalDuration))
                    .font(.subheadline)
                Divider()
                ForEach(SleepSummary.stages, id: \.self) { stage in
                    LabeledContent(
                        MetricFormatter.sleepStage(stage),
                        value: MetricFormatter.duration(summary.duration(for: stage))
                    )
                    .font(.subheadline)
                }
            }
        }
        .monospacedDigit()
        .padding(.vertical, 6)
    }
}
