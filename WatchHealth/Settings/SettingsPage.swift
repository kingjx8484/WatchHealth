import Foundation
import SwiftUI

extension GoalPreferences {
    func binding(for setting: GoalSetting) -> Binding<Int> {
        Binding(get: { self[setting] }, set: { self[setting] = $0 })
    }
}

@MainActor
struct SettingsPage: View {
    @Environment(HomeModel.self) private var home
    @State private var showsReadStatus = false
    @State private var editingGoal: GoalSetting?
    private let tab = AppTab.settings

    var body: some View {
        DashboardPage(tab: tab) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tab.rawValue).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("个人目标与数据管理").font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.9))
                }
                Spacer(minLength: 0)
                ZStack {
                    Circle().stroke(.white.opacity(0.16), lineWidth: 1)
                    Circle().fill(.white.opacity(0.12)).padding(8)
                    Image(systemName: tab.symbol).font(.system(size: 38, weight: .medium))
                }
                .frame(width: 86, height: 86).accessibilityHidden(true)
            }
            .padding(.vertical, 18)
        } content: {
            HealthAccessPanel(onReadStatus: { showsReadStatus = true })
            goalsCard
            PageLinkCard(route: .export, title: "数据导出", symbol: "square.and.arrow.up", color: tab.tint,
                         detail: "选择指标与时间范围，生成 JSON 或 CSV 文件")
            syncCard
            aboutCard
        }
        .foregroundStyle(HealthStyle.ink)
        .refreshable { await home.refresh() }
        .onChange(of: home.goals[.water]) { home.publishWater() }
        .sheet(isPresented: $showsReadStatus) { HealthReadStatusView() }
        .sheet(item: $editingGoal) { setting in
            GoalEditor(setting: setting, goals: home.goals.values)
        }
    }

    private var goalsCard: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 12) {
                CardHeading(title: "每日目标", symbol: "target", color: tab.tint)
                ForEach(GoalSetting.allCases) { setting in
                    Divider()
                    GoalRow(setting: setting, value: home.goals.binding(for: setting)) { editingGoal = setting }
                }
                Text("睡眠时长、锻炼时间和每杯容量可先预览再保存，其他目标调整后立即生效。")
                    .font(.footnote).foregroundStyle(HealthStyle.muted)
            }
        }
    }

    private var syncCard: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(get: { home.backgroundEnabled }, set: { enabled in
                    Task { await home.setBackgroundEnabled(enabled) }
                })) {
                    CardHeading(title: "后台同步", symbol: "arrow.triangle.2.circlepath", color: HealthStyle.teal)
                }
                .disabled(home.updatingDelivery || home.manager == nil || (!home.backgroundEnabled && home.access != .requested))
                Text(home.backgroundMessage).font(.subheadline).foregroundStyle(HealthStyle.muted)
                Text("首次安装默认关闭。主动开启后，系统可在后台投递心率、睡眠和血氧更新。")
                    .font(.footnote).foregroundStyle(HealthStyle.muted)
            }
        }
    }

    private var aboutCard: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return HealthCard {
            VStack(alignment: .leading, spacing: 12) {
                CardHeading(title: "关于", symbol: "info.circle.fill", color: HealthStyle.blue)
                LabeledContent("应用版本", value: "\(version)（\(build)）").monospacedDigit()
                Divider()
                Label("数据保存在你的设备上", systemImage: "lock.shield.fill").font(.subheadline.bold())
                Text("手机只读你允许的健康记录。恢复分参考夜间数据，睡眠参考分使用已确认的时长目标。压力参考比较今天的心率变异性日均值与此前 28 天的个人记录，不是实时测量或医学诊断。")
                    .font(.subheadline).foregroundStyle(HealthStyle.muted)
                Text("配对手表接收恢复分、睡眠分和时长、压力参考分、心率变异性日均值、今日状态、步数、活动圆环和报告时间。表盘只读手表上的健康摘要。喝水进度单独同步，喝水和慢呼吸由手机逐笔保存，不写入健康。应用不会联网上传数据，导出文件仅由你主动分享。")
                    .font(.subheadline).foregroundStyle(HealthStyle.muted)
            }
        }
    }
}

@MainActor
private struct HealthReadStatusView: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let readings = home.currentReadings
        let status = HealthReadStatus(access: home.access, pending: home.manager?.pendingReadIDs ?? [],
                                      readings: readings, isRefreshing: home.isRefreshing)
        NavigationStack {
            List {
                Section {
                    Text(status.message).font(.headline)
                    if home.access == .requested, readings.day != nil {
                        Text("最新一条记录（不限日期）或今日零点至读取时的汇总有值，即为有记录。圆环与站立只看今天。暂无记录不等于拒绝读取，单项有记录也不代表全部已授权。")
                            .font(.footnote).foregroundStyle(HealthStyle.muted)
                        if readings.hasReadFailures {
                            Text("读取失败的项目已标出，请解锁设备后下拉重试。")
                                .font(.footnote).foregroundStyle(HealthStyle.rose)
                        }
                    }
                }
                ForEach(status.groups) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            VStack(alignment: .leading, spacing: 5) {
                                LabeledContent(item.title) {
                                    Text(item.state.rawValue).font(.subheadline)
                                        .foregroundStyle(color(for: item.state))
                                }
                                if !item.failures.isEmpty {
                                    Text("失败项：" + item.failures.joined(separator: "、"))
                                        .font(.footnote).foregroundStyle(HealthStyle.rose)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .refreshable { await home.refresh() }
            .navigationTitle("健康读取状态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private func color(for state: HealthReadStatus.State) -> Color {
        switch state {
        case .recorded: return HealthStyle.teal
        case .failed, .partial: return HealthStyle.rose
        case .pending: return HealthStyle.amber
        case .empty, .reading, .notNeeded: return HealthStyle.muted
        }
    }
}

private struct GoalRow: View {
    let setting: GoalSetting
    @Binding var value: Int
    let edit: () -> Void

    private var appearance: (symbol: String, color: Color) {
        switch setting {
        case .sleep: return ("moon.fill", HealthStyle.purple)
        case .steps: return ("figure.walk", HealthStyle.teal)
        case .daylight: return ("sun.max.fill", HealthStyle.amber)
        case .exercise: return ("figure.run", HealthStyle.rose)
        case .water: return ("drop.fill", HealthStyle.blue)
        case .cup: return ("mug.fill", HealthStyle.aqua)
        }
    }

    private var formatted: String { setting.formatted(value) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                description.fixedSize()
                Spacer(minLength: 0)
                control
            }
            VStack(alignment: .leading, spacing: 8) {
                description
                control
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var description: some View {
        HStack(spacing: 11) {
            IconBadge(symbol: appearance.symbol, color: appearance.color, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(setting.rawValue).font(.caption).foregroundStyle(HealthStyle.muted)
                Text(formatted).font(.system(.headline, design: .rounded, weight: .bold)).monospacedDigit()
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var control: some View {
        if setting.requiresPreview {
            Button(action: edit) {
                Label("调整", systemImage: "slider.horizontal.3").font(.subheadline.bold()).frame(minHeight: 44)
            }
            .accessibilityLabel("调整\(setting.rawValue)").accessibilityValue(formatted)
        } else {
            Stepper(setting.rawValue, value: $value, in: setting.configuration.range, step: setting.configuration.step)
                .labelsHidden().fixedSize().accessibilityLabel(setting.rawValue).accessibilityValue(formatted)
        }
    }
}
