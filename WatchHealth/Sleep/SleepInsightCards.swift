import SwiftUI

@MainActor
struct SleepDebtCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(HomeModel.self) private var home
    @State private var editingGoal = false
    let summary: SleepDebtSummary
    let bedtime: BedtimeSuggestion?
    let night: GoalChange.SelectedNight
    private var goal: SleepGoal { home.goals.values.sleep }

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 20) {
                CardRow {
                    CardHeading(title: "睡眠债", symbol: "moon.zzz.fill", color: HealthStyle.purple)
                } trailing: {
                    Button {
                        editingGoal = true
                    } label: {
                        HStack(spacing: 5) {
                            Text("目标 \(MetricFormatter.number(goal.hours, digits: 1)) 小时")
                            Image(systemName: "slider.horizontal.3")
                        }
                        .font(.subheadline.bold()).foregroundStyle(HealthStyle.purple)
                        .fixedSize(horizontal: false, vertical: true).padding(12)
                        .background(HealthStyle.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 18))
                        .frame(minHeight: 48).contentShape(Rectangle())
                    }
                    .accessibilityLabel("调整每晚睡眠目标，当前\(MetricFormatter.duration(goal.seconds))")
                }
                Text(summary.coverage).font(.headline).monospacedDigit()
                let amounts = DashboardLayout(typeSize: typeSize).stacked
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                amounts {
                    VStack(alignment: .leading, spacing: 8) {
                        amount("待补时长", value: summary.missing, color: HealthStyle.ink)
                        if let excluded = summary.excluded {
                            Text(excluded).font(.footnote).foregroundStyle(HealthStyle.muted)
                        }
                    }
                    if let estimate = summary.estimate {
                        amount(summary.estimateTitle, value: estimate, color: HealthStyle.purple)
                    }
                }
                if let completion = summary.completion {
                    ProgressTrack(fraction: completion, color: HealthStyle.purple)
                    Text("目标完成 \(MetricFormatter.progressValue(GoalProgress(completion * 100, goal: 100)))%")
                        .font(.headline).foregroundStyle(HealthStyle.muted)
                }
                Text(summary.message).font(.body).foregroundStyle(HealthStyle.muted)
                if let bedtime, let day = Calendar.current.dateInterval(of: .day, for: night.day) {
                    TimelineView(.explicit(bedtime.updates(in: day))) { context in
                        if context.date < day.end {
                            VStack(alignment: .leading, spacing: 20) {
                                Divider()
                                bedtimeSection(bedtime.asOf(context.date))
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $editingGoal) {
            GoalEditor(setting: .sleep, goals: home.goals.values, selectedNight: night)
        }
    }

    @ViewBuilder
    private func bedtimeSection(_ suggestion: BedtimeSuggestion) -> some View {
        switch suggestion {
        case .unavailable(let message):
            Text(message).font(.body).foregroundStyle(HealthStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
        case .estimate(let start, let wake):
            let calendar = Calendar.current
            let tomorrow = calendar.startOfDay(for: wake)
            let day = start < tomorrow ? "今天" : "明天"
            let adjusted = calendar.timeZone.secondsFromGMT(for: start) != calendar.timeZone.secondsFromGMT(for: wake)
            VStack(alignment: .leading, spacing: 12) {
                Text("今晚建议入睡（估算）").font(.title3.bold())
                Text("\(day) \(MetricFormatter.clock(start, calendar: calendar))")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                    .foregroundStyle(HealthStyle.purple)
                Text("从明天 \(MetricFormatter.clock(wake, calendar: calendar)) 倒推建议时长。起床目标可在设置中调整。")
                    .font(.body).foregroundStyle(HealthStyle.muted)
                if adjusted {
                    Text("今晚调钟，按实际经过的时长计算。")
                        .font(.body).foregroundStyle(HealthStyle.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }

    private func amount(_ title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(HealthStyle.muted)
            Text(value).font(.system(.largeTitle, design: .rounded, weight: .bold))
                .foregroundStyle(color).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

struct SleepScoreCard: View {
    let score: SleepScore
    let goal: SleepGoal
    @Binding var expanded: Bool

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 20) {
                CardRow {
                    CardHeading(title: "睡眠参考分构成", symbol: "chart.pie.fill", color: HealthStyle.purple)
                } trailing: {
                    StatusBadge(title: "\(score.total) / 100", color: HealthStyle.purple, font: .title2.bold())
                }
                component("时长", points: score.duration, limit: 50, color: HealthStyle.purple)
                component("就寝时间", points: score.bedtime, limit: 30, color: HealthStyle.blue)
                component("中断", points: score.interruptions, limit: 20, color: HealthStyle.aqua)
                Text("按当前目标回算，仅供个人参考。")
                    .font(.footnote).foregroundStyle(HealthStyle.muted)
                Divider()
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("时长：核心睡眠、深睡和快速眼动的合计时长，除以目标（\(MetricFormatter.duration(goal.seconds))），乘 50 后四舍五入，最多 50 分。")
                        Text("\(score.bedtimeBasis)22:00 至次日 00:00 得 30 分。早于或晚于这个时段，每满 6 分钟扣 1 分。")
                        Text("中断：从 20 分起算。首次入睡到最后醒来之间，每段清醒扣 2 分，清醒累计每满 5 分钟再扣 1 分。没有记录的间隔不算清醒。")
                        Text("每项最低 0 分。小憩不参与夜间评分。")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    .font(.subheadline).foregroundStyle(HealthStyle.muted).lineSpacing(3)
                } label: {
                    Text("评分说明").font(.headline)
                }
            }
        }
    }

    private func component(_ title: String, points: Int, limit: Int, color: Color) -> some View {
        VStack(spacing: 10) {
            CardRow {
                Text(title).font(.headline)
            } trailing: {
                Text("\(points) / \(limit)").font(.title3.bold()).monospacedDigit().foregroundStyle(color)
            }
            ProgressTrack(fraction: Double(points) / Double(limit), color: color)
        }
        .accessibilityElement(children: .combine)
    }
}

struct SleepVitalsCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let vitals: SleepVitals

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 22) {
                CardRow {
                    CardHeading(title: "生命体征", symbol: "heart.text.square.fill", color: HealthStyle.rose)
                } trailing: {
                    switch vitals.conclusion {
                    case .stable: StatusBadge(title: "全部平稳", color: HealthStyle.teal)
                    case .deviation: StatusBadge(title: "有偏离项", color: HealthStyle.amber)
                    case .insufficient, .failed, .pending:
                        StatusBadge(title: vitals.conclusion.rawValue, color: HealthStyle.muted)
                    }
                }
                LazyVGrid(columns: DashboardLayout(typeSize: typeSize).metricColumns, spacing: 22) {
                    ForEach(SleepVital.allCases, id: \.self) { vital in
                        if let comparison = vitals.comparisons[vital] {
                            VitalColumn(vital: vital, comparison: comparison, status: vitals.status(for: vital))
                        }
                    }
                }
                if !vitals.failed.isEmpty {
                    Text("有体征读取失败，请解锁后下拉重试。").font(.subheadline).foregroundStyle(HealthStyle.amber)
                }
                if !vitals.pending.isEmpty {
                    Text("待授权的体征不参与比较，可在读取项目中选择。").font(.subheadline).foregroundStyle(HealthStyle.muted)
                }
                Text("圆点为当夜中位数。色带取此前 28 晚中至少 3 晚的记录，偏离只表示超出个人范围。")
                    .font(.footnote).foregroundStyle(HealthStyle.muted)
            }
        }
    }
}

private struct VitalColumn: View {
    let vital: SleepVital
    let comparison: VitalComparison
    let status: String

    private var color: Color {
        switch vital {
        case .variability: return HealthStyle.purple
        case .pulse: return HealthStyle.rose
        case .breathing: return HealthStyle.aqua
        case .oxygen: return HealthStyle.blue
        case .wrist: return HealthStyle.amber
        }
    }

    private func number(_ value: Double) -> String {
        MetricFormatter.number(value, digits: vital == .wrist ? 2 : 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(vital.rawValue).font(.headline)
            if let value = comparison.value {
                ReadingLine(value: number(value), unit: vital.unit.displayName,
                            font: .system(.title, design: .rounded, weight: .bold))
            }
            if let position = comparison.position {
                ZStack(alignment: .leading) {
                    Capsule().fill(HealthStyle.track).frame(width: 84, height: 16)
                    Capsule().fill(color.opacity(0.28)).frame(width: 52, height: 16).padding(.leading, 16)
                    Circle().fill(comparison.status == .within ? color : HealthStyle.amber)
                        .overlay(Circle().stroke(HealthStyle.surface, lineWidth: 2))
                        .frame(width: 16, height: 16).offset(x: 68 * CGFloat(position))
                }
                .padding(.vertical, 4).accessibilityHidden(true)
            }
            Text(status).font(comparison.value == nil ? .headline : .subheadline.bold()).foregroundStyle(statusColor)
            if let range = comparison.range {
                Text("个人范围：\(number(range.lowerBound)) 至 \(number(range.upperBound)) \(vital.unit.displayName)")
                    .font(.footnote).foregroundStyle(HealthStyle.muted).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var statusColor: Color {
        guard let status = comparison.status else { return HealthStyle.muted }
        return status == .within ? HealthStyle.teal : HealthStyle.amber
    }
}
