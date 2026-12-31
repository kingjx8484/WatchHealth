import SwiftUI
import UIKit
import UserNotifications

@MainActor
struct WaterReminderCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let reminders: WaterReminders

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                CardRow {
                    CardHeading(title: "喝水提醒", symbol: "drop.fill", color: HealthStyle.blue)
                        .accessibilityHidden(true)
                } trailing: {
                    Toggle("喝水提醒", isOn: Binding(get: { reminders.enabled }, set: { reminders.setEnabled($0) }))
                        .labelsHidden().frame(minHeight: 52)
                        .accessibilityHint("开启时会检查系统通知权限，与健康读取权限无关")
                }
                Text("仅在本地时间 09:00 至 17:00 提醒，从 09:00 起按间隔安排。当天喝水达标后暂停，撤销后未达标会恢复。")
                    .foregroundStyle(HealthStyle.muted)
                if reminders.enabled {
                    Divider()
                    Text("提醒间隔").font(.title3.bold())
                    intervalOptions
                    Text("每次打开应用会更新从今天起 7 天的本地通知，超过 7 天需再打开应用。")
                        .foregroundStyle(HealthStyle.muted)
                }
                permissionStatus
            }
            .font(.body).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var intervalOptions: some View {
        let layout = DashboardLayout(typeSize: typeSize).stacked
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(WaterReminderPlan.intervals, id: \.self) { hours in
                let selected = hours == reminders.interval
                Button { reminders.setInterval(hours) } label: {
                    Text("\(hours) 小时").font(.title3.bold()).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(selected ? HealthStyle.surface : HealthStyle.blue)
                        .background(selected ? HealthStyle.blue : HealthStyle.blue.opacity(0.1),
                                    in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("每 \(hours) 小时提醒一次")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var permissionStatus: some View {
        if reminders.authorization == .denied {
            Text("系统通知已关闭，暂时不会提醒。请在系统设置中允许通知，喝水记录不受影响。")
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                Link("前往通知设置", destination: url).font(.headline).frame(minHeight: 48)
            }
        } else if reminders.enabled {
            if reminders.authorization == nil {
                ProgressView("正在检查通知权限…")
            } else if reminders.authorization == .notDetermined {
                Text("尚未取得通知权限，请关闭再开启喝水提醒以请求授权。")
            } else if reminders.failed {
                Text("部分提醒未能安排，请重试。")
                Button("重新安排") { reminders.refresh() }.font(.headline).frame(minHeight: 48)
            } else if let progress = reminders.today {
                if progress.achieved { Text("今日已达标，今天不再提醒。").font(.headline).foregroundStyle(HealthStyle.teal) }
            } else {
                Text("暂时无法读取今天的喝水记录，今天的提醒已暂停。请下拉刷新。")
            }
        }
    }
}
