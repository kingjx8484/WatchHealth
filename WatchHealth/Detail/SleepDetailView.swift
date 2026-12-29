import Foundation
import HealthKit
import SwiftUI

@MainActor
struct SleepDetailView: View {
    @Environment(HomeModel.self) private var home
    let metric: HealthMetric
    let manager: HealthKitManager
    @Binding var showWeek: Bool
    @State private var nights: DetailResponse<[SleepSummary]>?
    @State private var attempt = 0

    var body: some View {
        let request = "\(home.revision(for: metric)):\(attempt)"
        DetailList(metric: metric, manager: manager) {
            if manager.canQuery(metric.sampleType), let snapshot = home.snapshots[metric.id] {
                Section {
                    Text(MetricFormatter.summary(snapshot.today, for: metric)).monospacedDigit()
                } footer: {
                    Text("从今天零点统计至今，包括小憩和今晚已睡的部分。跨零点的睡眠只计今天的时长。")
                }
            }
            Section {
                Picker("睡眠范围", selection: $showWeek) {
                    Text("昨夜").tag(false)
                    Text("最近 7 晚").tag(true)
                }
                .modifier(AdaptivePickerLayout())
            } footer: {
                Text("按起床日统计前一晚 18:00 至当日 12:00 的记录。实际睡眠只计核心睡眠、深度睡眠和快速眼动睡眠。")
            }

            switch nights?.visible(for: request) {
            case .none:
                ProgressView("正在读取睡眠分期…")
            case .some(.empty):
                Text(showWeek ? "最近 7 晚暂无可读的睡眠分期" : "昨夜暂无可读的睡眠分期").foregroundStyle(.secondary)
            case .some(.failed):
                Button("睡眠分期读取失败，点击重试") { attempt += 1 }
            case .some(.value(let summaries)):
                if showWeek {
                    Section("每晚汇总") {
                        ForEach(summaries) { summary in
                            SleepSummaryRow(summary: summary)
                        }
                    }
                } else if let latest = summaries.first {
                    Section("昨夜睡眠") {
                        SleepSummaryRow(summary: latest)
                    }
                    if !latest.segments.isEmpty { SleepTimeline(summary: latest) }
                }
            }
        }
        .task(id: request) { @MainActor in
            guard !Task.isCancelled else { return }
            nights = nil
            let response = await manager.sleepNights(at: Date())
            guard !Task.isCancelled else { return }
            nights = DetailResponse(request: request, result: response)
        }
    }
}

private struct SleepSummaryRow: View {
    let summary: SleepSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary.endDate.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN"))))
                .font(.headline)
            if let duration = summary.recordedSleepDuration {
                if let note = summary.boundaryNote {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                reading("实际睡着", seconds: duration, font: .title.bold())
                reading("分期合计（含清醒）", seconds: summary.totalDuration)
                Divider()
                ForEach(SleepSummary.stages, id: \.self) { stage in
                    reading(MetricFormatter.sleepStage(stage), seconds: summary.duration(for: stage))
                }
            } else {
                LabeledContent("实际睡着", value: "—")
                if summary.segments.isEmpty || summary.hasUnstagedSleep {
                    Text(SleepMode.night.emptyMessage(hasUnstagedSleep: summary.hasUnstagedSleep))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if !summary.segments.isEmpty {
                    reading(summary.hasUnstagedSleep ? "清醒分期" : "仅有清醒分期", seconds: summary.duration(for: .awake))
                }
            }
        }
        .monospacedDigit()
        .padding(.vertical, 6)
    }

    private func reading(_ title: String, seconds: TimeInterval, font: Font = .title3.bold()) -> some View {
        CardRow {
            Text(title).font(.body).foregroundStyle(.secondary)
        } trailing: {
            Text(MetricFormatter.duration(seconds)).font(font).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
