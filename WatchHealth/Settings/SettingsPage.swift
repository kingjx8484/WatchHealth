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
            HealthAccessPanel()
            goalsCard
            PageLinkCard(route: .export, title: "数据导出", symbol: "square.and.arrow.up", color: tab.tint,
                         detail: "选择指标与时间范围，生成 JSON 或 CSV 文件")
            syncCard
            aboutCard
        }
        .foregroundStyle(HealthStyle.ink)
        .refreshable { await home.refresh() }
    }

    private var goalsCard: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 12) {
                CardHeading(title: "每日目标", symbol: "target", color: tab.tint)
                ForEach(GoalSetting.allCases) { setting in
                    Divider()
                    GoalRow(setting: setting, value: home.goals.binding(for: setting))
                }
                Text("锻炼目标用于今日习惯，不修改系统活动圆环。调整每杯容量会按今天已记的杯数重新计算喝水量。")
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
                Label("数据仅保存在本机", systemImage: "lock.shield.fill").font(.subheadline.bold())
                Text("只读取你允许的健康记录。计算、缓存和打卡都在本机完成，应用不会联网上传数据。导出文件仅由你主动分享。")
                    .font(.subheadline).foregroundStyle(HealthStyle.muted)
            }
        }
    }
}

private struct GoalRow: View {
    let setting: GoalSetting
    @Binding var value: Int

    private var appearance: (symbol: String, color: Color, unit: String) {
        switch setting {
        case .sleep: return ("moon.fill", HealthStyle.purple, "")
        case .steps: return ("figure.walk", HealthStyle.teal, "步")
        case .daylight: return ("sun.max.fill", HealthStyle.amber, "分钟")
        case .exercise: return ("figure.run", HealthStyle.rose, "分钟")
        case .water: return ("drop.fill", HealthStyle.blue, "毫升")
        case .cup: return ("mug.fill", HealthStyle.aqua, "毫升")
        }
    }

    private var formatted: String {
        setting == .sleep ? MetricFormatter.duration(Double(value) * 60) : "\(MetricFormatter.number(Double(value))) \(appearance.unit)"
    }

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

    private var control: some View {
        Stepper(setting.rawValue, value: $value, in: setting.configuration.range, step: setting.configuration.step)
            .labelsHidden().fixedSize().accessibilityLabel(setting.rawValue).accessibilityValue(formatted)
    }
}
