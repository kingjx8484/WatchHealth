import Foundation
import SwiftUI

@MainActor
struct GoalEditor: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.dismiss) private var dismiss
    @State private var change: GoalChange
    private let selectedNight: GoalChange.SelectedNight?

    init(setting: GoalSetting, goals: DailyGoals, selectedNight: GoalChange.SelectedNight? = nil) {
        _change = State(initialValue: GoalChange(setting: setting, goals: goals))
        self.selectedNight = selectedNight
    }

    private var impact: [String] {
        let now = Date()
        if change.setting == .cup {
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
                    LabeledContent("当前值", value: setting.formatted(change.original[setting]))
                    if setting == .sleep {
                        Picker("每晚新目标", selection: $change.proposed) {
                            ForEach(SleepGoal.choices, id: \.self) { minutes in
                                Text(setting.formatted(minutes)).tag(minutes)
                            }
                        }
                        .pickerStyle(.menu)
                    } else {
                        Stepper(value: $change.proposed, in: setting.configuration.range, step: setting.configuration.step) {
                            Text("调整为 \(setting.formatted(change.proposed))")
                        }
                    }
                }
                Section {
                    ForEach(impact, id: \.self) { line in
                        Text(line).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    }
                    Text(change.explanation).font(.subheadline).foregroundStyle(HealthStyle.muted)
                } header: {
                    Text("影响预览")
                } footer: {
                    Text("确认后只改变本机目标和计算结果，不修改历史健康记录或打卡记录。")
                }
            }
            .navigationTitle("调整\(setting.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认保存") {
                        home.goals.confirm(change)
                        dismiss()
                    }
                    .disabled(!change.canConfirm(in: home.goals.values))
                }
            }
        }
    }
}
