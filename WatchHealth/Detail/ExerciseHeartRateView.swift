import Foundation
import SwiftUI

@MainActor
struct ExerciseHeartRateView: View {
    @Environment(HomeModel.self) private var home
    let day: Date?
    @State private var expanded = false
    @State private var attempt = 0
    @State private var response: DetailResponse<ExerciseHeartRateZones>?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 16) {
                    if let day {
                        if let manager = home.manager, home.access == .requested {
                            if manager.pendingReadIDs.contains(HealthMetric.heartRate.id) {
                                Text("心率待授权。可在“设置”的“健康权限”中补选“身体指标”。")
                            } else if manager.pendingReadIDs.contains(HealthMetric.exerciseTime.id) {
                                Text("锻炼时间待授权。可在“设置”的“健康权限”中补选“活动”。")
                            } else {
                                details(on: day, manager: manager)
                            }
                        } else {
                            Text("暂时无法读取健康数据。")
                        }
                    } else {
                        Text("请选择有锻炼时长的日期。")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
            }
        } label: {
            Text("锻炼详情 · 心率区间").font(.headline)
                .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
        }
        .lineLimit(nil)
        .multilineTextAlignment(.leading)
    }

    private func details(on day: Date, manager: HealthKitManager) -> some View {
        let exercise = home.revision(for: .exerciseTime)
        let pulse = home.revision(for: .heartRate)
        let request = "\(day.timeIntervalSinceReferenceDate):\(exercise):\(pulse):\(attempt)"
        return VStack(alignment: .leading, spacing: 16) {
            switch response?.visible(for: request) {
            case .none:
                ProgressView("正在读取锻炼心率…")
            case .some(.failed):
                Button("锻炼心率读取失败，点击重试") { attempt += 1 }
                    .buttonStyle(.borderless)
            case .some(.empty):
                Text("所选日的锻炼时段内暂无可计时的心率样本。可在“健康”中检查读取权限。")
            case .some(.value(let zones)):
                Text("心率覆盖时长 · 估算").font(.headline)
                duration(zones.coveredSeconds)
                Text("以所选日参与计时的锻炼心率峰值（\(MetricFormatter.trendNumber(zones.peak)) 次/分）为 100% 估算，不代表个人最大心率，也不是医学结论。")
                ForEach(ExerciseHeartRateZones.Zone.allCases, id: \.self) { zone in
                    let seconds = zones.seconds(in: zone)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(zone.rawValue).font(.headline)
                        duration(seconds)
                        ProgressView(value: seconds, total: zones.coveredSeconds)
                            .tint(HealthStyle.rose).accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                }
                Text("只统计能定位的锻炼时段。单点心率计至下一次采样，间隔超过 \(Int(ExerciseHeartRateZones.maximumGap)) 秒不计。缺测不补，覆盖时长可能少于锻炼时间。")
                    .font(.body).foregroundStyle(HealthStyle.muted)
            }
        }
        .task(id: request) { @MainActor in
            guard !Task.isCancelled else { return }
            response = nil
            let result = await manager.exerciseHeartRateZones(on: day, at: Date())
            guard !Task.isCancelled else { return }
            response = DetailResponse(request: request, result: result)
        }
    }

    private func duration(_ seconds: TimeInterval) -> some View {
        let minutes = seconds >= 60
        return ReadingLine(value: MetricFormatter.trendNumber(minutes ? seconds / 60 : seconds),
                           unit: minutes ? "分钟" : "秒")
    }
}
