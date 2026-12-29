import Foundation
import SwiftUI

@MainActor
struct SleepComparisonView: View {
    @Environment(HomeModel.self) private var home
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Date?
    @State private var choosing = false
    @State private var loaded: (day: Date, result: QueryResult<SleepData>)?
    let selectedDay: Date
    let selected: QueryResult<SleepData>
    let range: ClosedRange<Date>
    let report: ReportRequest
    let vitals: SleepVitals?

    private var referenceDay: Date? {
        SleepComparison.referenceDay(chosen, selected: selectedDay, range: range, calendar: report.calendar)
    }

    private func label(_ day: Date) -> String {
        day.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))
    }

    var body: some View {
        let day = referenceDay
        let goal = home.goals.values.sleep
        NavigationStack {
            List {
                Section {
                    Text("所选晚：\(label(selectedDay))")
                    Button { choosing = true } label: {
                        Label("对照晚：\(day.map { label($0) } ?? "选择日期")", systemImage: "calendar")
                            .frame(minHeight: 44)
                    }
                    if day == nil { Text("前一晚不在可选范围内，请另选一晚。") }
                    Text("按本地起床日统计前一天 18:00 至当天 12:00，今天未到中午时截至读取时。默认对照前一自然日。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let day {
                    if let loaded, loaded.day == day {
                        comparisonSections(reference: loaded.result, goal: goal)
                    } else {
                        ProgressView("正在读取对照晚…")
                    }
                }
            }
            .navigationTitle("两晚对比").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .sheet(isPresented: $choosing) {
                SleepDateSheet(day: day ?? selectedDay, range: range, mode: .night, excludedDay: selectedDay) { date in
                    chosen = date
                }
            }
            .task(id: day) { await load(day) }
        }
    }

    @ViewBuilder
    private func comparisonSections(reference: QueryResult<SleepData>, goal: SleepGoal) -> some View {
        let comparison = SleepComparison(selected: selected, reference: reference, goal: goal,
                                         calendar: report.calendar, vitals: vitals)
        if let note = comparison.selectedNote { Text("所选晚：\(note)") }
        if let note = comparison.referenceNote { Text("对照晚：\(note)") }
        if selected.payload?.stages != nil || reference.payload?.stages != nil {
            Section("差值＝所选晚 − 对照晚") {
                Text("两晚均按当前目标（\(MetricFormatter.duration(goal.seconds))）回算参考分。缺整晚或未见某分期时用横线表示，不补零、不找其他夜晚替代。任一晚仍在记录时不计算差值。")
                    .font(.footnote).foregroundStyle(.secondary)
                rows(comparison.rows)
            }
            Section {
                DisclosureGroup("四阶段占比") {
                    Text("按四阶段总时长计算，包含清醒，不计无记录间隔。沿用睡眠阶段卡的整数占比，短段可能显示为 0%。差值用百分点表示。")
                        .font(.footnote).foregroundStyle(.secondary)
                    rows(comparison.shareRows)
                }
                DisclosureGroup("睡眠体征 · 每晚中位数") {
                    if selected.payload?.stages == nil {
                        Text("所选晚没有可用的睡眠分期，未读取体征。")
                    } else if vitals == nil {
                        ProgressView("正在读取睡眠体征…")
                    } else {
                        Text("只使用所选晚及此前 \(RecoveryReport.historyDays) 晚已读取的睡眠体征。超出范围标为“未覆盖”，不代表没有记录。血氧差值用百分点表示。")
                            .font(.footnote).foregroundStyle(.secondary)
                        rows(comparison.vitalRows)
                    }
                }
            }
        }
    }

    private func rows(_ items: [SleepComparison.Row]) -> some View {
        ForEach(items) { row in
            VStack(alignment: .leading, spacing: 9) {
                Text(row.title).font(.title3.bold())
                Text("所选晚：\(row.selectedLabel)").font(.title3)
                Text("对照晚：\(row.referenceLabel)").font(.title3)
                Text("差值：\(row.differenceLabel)").font(.title3.weight(.medium))
            }
            .padding(.vertical, 6).monospacedDigit().accessibilityElement(children: .combine)
        }
    }

    private func load(_ day: Date?) async {
        guard let day, let manager = home.manager, !Task.isCancelled,
              report == home.reportRequest(active: scenePhase == .active, scope: .sleep) else { return }
        let request = SleepRequest(report: report, day: day, mode: .night)
        let result: QueryResult<SleepData>
        if let cached = selected.payload?.comparisonNight(on: day, calendar: report.calendar) {
            result = .value(cached)
        } else {
            result = await manager.comparisonNight(day: day, at: Date(), calendar: report.calendar)
        }
        guard let referenceDay else { return }
        let current = SleepRequest(report: home.reportRequest(active: scenePhase == .active, scope: .sleep),
                                   day: referenceDay, mode: .night)
        guard request.accepts(current: current, cancelled: Task.isCancelled) else { return }
        loaded = (day, result)
    }
}
