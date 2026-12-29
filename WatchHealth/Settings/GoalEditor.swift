import Foundation
import SwiftUI

@MainActor
struct GoalEditor: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.dismiss) private var dismiss
    @State private var change: GoalChange
    @State private var capacityInput: String
    private let selectedNight: GoalChange.SelectedNight?

    init(setting: GoalSetting, goals: DailyGoals, selectedNight: GoalChange.SelectedNight? = nil) {
        _change = State(initialValue: GoalChange(setting: setting, goals: goals))
        _capacityInput = State(initialValue: String(goals[.cup]))
        self.selectedNight = selectedNight
    }

    private var impact: [String] {
        let now = Date()
        if change.setting == .cup {
            guard WaterServing.parse(capacityInput) != nil else { return ["请输入 10 至 2000 之间的整数（毫升）。"] }
            return [change.waterImpact(counts: home.log.previewCounts(at: now))]
        }
        return change.healthImpact(readings: home.readings, access: home.access,
                                   pending: home.manager?.pendingReadIDs ?? [], at: now, calendar: .current,
                                   isRefreshing: home.isRefreshing, selectedNight: selectedNight)
    }

    var body: some View {
        let setting = change.setting
        NavigationStack {
            Form {
                Section {
                    CardRow {
                        Text("当前值").font(.headline)
                    } trailing: {
                        Text(setting.formatted(change.original[setting])).font(.title2.bold()).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                    if setting == .sleep {
                        Menu {
                            Picker("每晚新目标", selection: $change.proposed) {
                                ForEach(SleepGoal.choices, id: \.self) { minutes in
                                    Text(setting.formatted(minutes)).tag(minutes)
                                }
                            }
                        } label: {
                            CardRow {
                                Text("每晚新目标").font(.headline)
                            } trailing: {
                                Label(setting.formatted(change.proposed), systemImage: "chevron.up.chevron.down")
                                    .font(.title3.bold()).monospacedDigit().lineLimit(nil)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .multilineTextAlignment(.leading)
                        }
                        .accessibilityLabel("每晚新目标").accessibilityValue(setting.formatted(change.proposed))
                    } else if setting == .cup {
                        WaterPresets(selection: change.proposed) { amount in
                            capacityInput = String(amount)
                            change.proposed = amount
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("自定义毫升").font(.headline).accessibilityHidden(true)
                            TextField("10 至 2000", text: Binding(get: { capacityInput }, set: { input in
                                capacityInput = input
                                change.proposed = WaterServing.parse(input) ?? 0
                            }))
                            .font(.title2.bold()).monospacedDigit().keyboardType(.numberPad)
                            .accessibilityLabel("自定义毫升")
                        }
                        Text("10 至 2000 毫升，从下一杯生效。")
                            .font(.subheadline).foregroundStyle(HealthStyle.muted)
                    } else {
                        CardRow {
                            Text("调整为 \(setting.formatted(change.proposed))").font(.title3.bold())
                                .fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                        } trailing: {
                            Stepper(setting.rawValue, value: $change.proposed, in: setting.configuration.range,
                                    step: setting.configuration.step)
                                .labelsHidden().fixedSize().accessibilityLabel("调整\(setting.rawValue)")
                                .accessibilityValue(setting.formatted(change.proposed))
                        }
                    }
                }
                Section {
                    ForEach(impact, id: \.self) { line in
                        Text(line).font(.body.weight(.medium)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    }
                    Text(change.explanation).font(.subheadline).foregroundStyle(HealthStyle.muted)
                } header: {
                    Text("影响预览")
                } footer: {
                    Text("确认后按新设置计算，不修改历史健康记录或打卡记录。")
                }
            }
            .environment(\.defaultMinListRowHeight, 56)
            .navigationTitle("调整\(setting.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认保存") {
                        home.confirmGoal(change)
                        dismiss()
                    }
                    .disabled(!change.canConfirm(in: home.goals.values))
                }
            }
        }
    }
}
