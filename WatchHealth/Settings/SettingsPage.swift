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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsReadStatus = false
    @State private var editingGoal: GoalSetting?
    private let tab = AppTab.settings

    var body: some View {
        DashboardPage(tab: tab) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tab.rawValue).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("个人目标与数据管理").font(.body.weight(.medium)).foregroundStyle(.white)
                }
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                    ZStack {
                        Circle().stroke(.white.opacity(0.16), lineWidth: 1)
                        Circle().fill(.white.opacity(0.12)).padding(8)
                        Image(systemName: tab.symbol).font(.system(size: 38, weight: .medium))
                    }
                    .frame(width: 86, height: 86).accessibilityHidden(true)
                }
            }
            .padding(.vertical, 18)
        } content: {
            HealthAccessPanel(onReadStatus: { showsReadStatus = true })
            TodayCardEditor()
            goalsCard
            WaterReminderCard(reminders: home.waterReminders)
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
            VStack(alignment: .leading, spacing: 16) {
                CardHeading(title: "每日目标", symbol: "target", color: tab.tint)
                ForEach(GoalSetting.allCases) { setting in
                    Divider()
                    GoalRow(setting: setting, value: home.goals.binding(for: setting)) { editingGoal = setting }
                    if setting == .sleep {
                        Divider()
                        wakeGoalRow
                    }
                }
                Text("睡眠时长、锻炼和每杯容量需确认保存。起床时间等其他调整立即生效。")
                    .font(.subheadline).foregroundStyle(HealthStyle.muted)
                Divider()
                CardRow {
                    Text("达标小庆祝").font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                } trailing: {
                    Toggle("达标小庆祝", isOn: Binding(get: { home.celebrations.enabled },
                                                      set: { home.celebrations.enabled = $0 }))
                        .labelsHidden().frame(minHeight: 52)
                }
                Text("达标时手机轻振并短暂显示徽章，每项目标每天一次。当天补记也算，后台收到的打卡和往日记录不补弹。")
                    .font(.body).foregroundStyle(HealthStyle.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var wakeGoalRow: some View {
        CardRow {
            HStack(spacing: 14) {
                IconBadge(symbol: "sunrise.fill", color: HealthStyle.amber, size: 42)
                VStack(alignment: .leading, spacing: 6) {
                    Text("目标起床时间").font(.headline)
                    Text("按本地时间估算入睡时刻，不设闹钟").font(.subheadline).foregroundStyle(HealthStyle.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityHidden(true)
        } trailing: {
            DatePicker("目标起床时间", selection: Binding(
                get: { home.goals.wake.pickerDate },
                set: { home.goals.wake = WakeGoal(pickerDate: $0) }
            ), displayedComponents: .hourAndMinute)
            .datePickerStyle(.compact).labelsHidden().controlSize(.large)
            .environment(\.timeZone, WakeGoal.pickerZone)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .accessibilityHint("按本地时间估算今晚入睡时间，不设置闹钟")
            .frame(minHeight: 52)
        }
        .frame(minHeight: 64)
    }

    private var syncCard: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                Toggle(isOn: Binding(get: { home.backgroundEnabled }, set: { enabled in
                    Task { await home.setBackgroundEnabled(enabled) }
                })) {
                    if typeSize.isAccessibilitySize {
                        Text("后台同步").font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                    } else {
                        CardHeading(title: "后台同步", symbol: "arrow.triangle.2.circlepath", color: HealthStyle.teal)
                    }
                }
                .frame(minHeight: 52)
                .disabled(home.updatingDelivery || home.manager == nil || (!home.backgroundEnabled && home.access != .requested))
                Text(home.backgroundMessage).font(.body).foregroundStyle(HealthStyle.muted)
                Text("首次安装默认关闭。开启后，系统可在后台更新心率、睡眠和血氧。")
                    .font(.footnote).foregroundStyle(HealthStyle.muted)
            }
        }
    }

    private var aboutCard: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                CardHeading(title: "关于", symbol: "info.circle.fill", color: HealthStyle.blue)
                CardRow {
                    Text("应用版本").font(.headline)
                } trailing: {
                    Text("\(version)（\(build)）").font(.title3).monospacedDigit()
                }
                .frame(minHeight: 52).accessibilityElement(children: .combine)
                Divider()
                Label("数据保存在你的设备上", systemImage: "lock.shield.fill").font(.headline)
                Text("手机只读你允许的健康记录，不联网上传。导出文件由你主动分享。")
                    .font(.body).foregroundStyle(HealthStyle.muted)
                DisclosureGroup("评分依据与数据同步") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("恢复分参考夜间记录，睡眠参考分采用已确认的时长目标。压力参考比较今日心率变异性日均值与此前 28 天的个人记录，不是实时测量或医学诊断。")
                        Text("桌面小组件只读取本机保存的恢复分、睡眠时长、步数和更新时间。跨日或切换时区后，请打开应用刷新。")
                        Text("配对手表接收恢复分、睡眠分和时长、近 7 晚有效晚数、待补与建议时长、压力参考分、心率变异性日均值、今日状态、步数、活动圆环和报告时间。表盘只读手表上的健康摘要。")
                        Text("夜间心率变异性和静息心率只同步与个人过往范围的比较结果，不发送夜间数值或范围上下限。静息心率取自睡眠分期内开始的静息心率记录，不用普通心率代替。")
                        Text("喝水进度单独同步。喝水与慢呼吸由手机逐笔保存，不写入“健康”。")
                    }
                    .padding(.top, 10).font(.subheadline).foregroundStyle(HealthStyle.muted)
                }
                .font(.headline).frame(minHeight: 48)
            }
        }
    }
}

@MainActor
private struct HealthReadStatusView: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.dismiss) private var dismiss
    @State private var showsReadGuide = false

    var body: some View {
        let readings = home.currentReadings
        let status = home.readStatus
        NavigationStack {
            List {
                Section {
                    Text(status.message).font(.title3.bold())
                    ReadRequestWarning()
                    if home.authorization.requestsAuthorization {
                        Button { showsReadGuide = true } label: {
                            Text("分步选择读取项目").font(.headline).fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 50)
                        }
                        .disabled(!home.authorization.canRequest)
                    }
                    if home.access == .requested, readings.day != nil {
                        Text("暂无记录不等于拒绝读取，单项有记录也不代表全部已授权。")
                            .font(.subheadline).foregroundStyle(HealthStyle.muted)
                        DisclosureGroup("怎样判断有记录") {
                            Text("最新记录（不限日期）或今日零点至读取时的汇总有值即可。圆环与站立只看今天。")
                                .font(.subheadline).foregroundStyle(HealthStyle.muted)
                        }
                        if readings.hasReadFailures {
                            Text("读取失败的项目已标出，请解锁设备后下拉重试。")
                                .font(.subheadline).foregroundStyle(HealthStyle.rose)
                        }
                    }
                }
                ForEach(status.groups) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                CardRow {
                                    Text(item.title).font(.headline)
                                } trailing: {
                                    Text(item.state.rawValue).font(.body)
                                        .foregroundStyle(color(for: item.state))
                                }
                                if !item.failures.isEmpty {
                                    Text("失败项：" + item.failures.joined(separator: "、"))
                                        .font(.subheadline).foregroundStyle(HealthStyle.rose)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .environment(\.defaultMinListRowHeight, 56)
            .refreshable { await home.refresh() }
            .navigationTitle("健康读取状态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .modifier(ReadGuidePresenter(isPresented: $showsReadGuide))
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

@MainActor
private struct TodayCardEditor: View {
    @Environment(HomeModel.self) private var home

    var body: some View {
        HealthCard {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 16) {
                    Text("用箭头调整顺序，关闭开关可隐藏卡片。授权和重试提示始终保留。")
                        .font(.body).foregroundStyle(HealthStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(home.todayCardPreferences.order, id: \.self) { card in
                        Divider()
                        CardRow {
                            Text(card.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                        } trailing: {
                            HStack(spacing: 12) {
                                moveButton(card, up: true)
                                moveButton(card, up: false)
                                Toggle("显示\(card.title)", isOn: Binding(
                                    get: { !home.todayCardPreferences.hidden.contains(card) },
                                    set: { home.todayCardPreferences.setVisible($0, for: card) }
                                ))
                                .labelsHidden().frame(minHeight: 48)
                            }
                        }
                        .accessibilityElement(children: .contain)
                    }
                    Divider()
                    Button {
                        home.todayCardPreferences.restoreDefaults()
                    } label: {
                        Text("恢复默认").font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("恢复今日卡片的默认顺序和显示设置")
                    .disabled(home.todayCardPreferences == TodayCardPreferences())
                }
                .padding(.top, 16)
            } label: {
                CardHeading(title: "今日卡片", symbol: "rectangle.stack", color: AppTab.settings.tint)
            }
        }
    }

    private func moveButton(_ card: TodayCard, up: Bool) -> some View {
        let order = home.todayCardPreferences.order
        return Button {
            home.todayCardPreferences.move(card, up: up)
        } label: {
            Image(systemName: up ? "arrow.up" : "arrow.down").font(.headline)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(up ? "上移\(card.title)" : "下移\(card.title)")
        .disabled(card == (up ? order.first : order.last))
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
        CardRow {
            description
        } trailing: {
            control
        }
        .frame(minHeight: 64)
        .accessibilityElement(children: .contain)
    }

    private var description: some View {
        HStack(spacing: 14) {
            IconBadge(symbol: appearance.symbol, color: appearance.color, size: 42)
            VStack(alignment: .leading, spacing: 6) {
                Text(setting.rawValue).font(.headline).foregroundStyle(HealthStyle.muted)
                Text(formatted).font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var control: some View {
        if setting.requiresPreview {
            Button(action: edit) {
                Label("调整", systemImage: "slider.horizontal.3").font(.headline).frame(minHeight: 50)
            }
            .accessibilityLabel("调整\(setting.rawValue)").accessibilityValue(formatted)
        } else {
            Stepper(setting.rawValue, value: $value, in: setting.configuration.range, step: setting.configuration.step)
                .labelsHidden().fixedSize().frame(minHeight: 50).accessibilityLabel(setting.rawValue).accessibilityValue(formatted)
        }
    }
}
