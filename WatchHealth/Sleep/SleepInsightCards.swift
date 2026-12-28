import SwiftUI

struct SleepDebtCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var goalMinutes: Int
    let debt: SleepDebt?
    let isToday: Bool
    private var goal: SleepGoal { SleepGoal(minutes: goalMinutes) }

    var body: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                layout {
                    CardHeading(title: "睡眠债", symbol: "moon.zzz.fill", color: HealthStyle.purple)
                    if typeSize < .xxLarge { Spacer(minLength: 4) }
                    Menu {
                        Picker("每晚睡眠目标", selection: $goalMinutes) {
                            ForEach(SleepGoal.choices, id: \.self) { minutes in
                                Text(MetricFormatter.duration(Double(minutes) * 60)).tag(minutes)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("目标 \(MetricFormatter.number(goal.hours, digits: 1)) 小时")
                            Image(systemName: "chevron.down")
                        }
                        .font(.caption.bold()).foregroundStyle(HealthStyle.purple)
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(HealthStyle.purple.opacity(0.1), in: Capsule())
                    }
                    .accessibilityLabel("调整每晚睡眠目标，当前\(MetricFormatter.duration(goal.seconds))")
                }
                layout {
                    amount("近 7 晚待补", value: debt.map {
                        $0.hasDeficit && $0.missingMinutes == 0 ? "不足 1 分钟" : "\($0.missingMinutes) 分钟"
                    }, color: HealthStyle.ink)
                    amount(isToday ? "今晚建议" : "当晚建议", value: debt.map { MetricFormatter.duration(Double($0.suggestedMinutes) * 60) },
                           color: HealthStyle.purple)
                }
                ProgressTrack(fraction: debt?.completion, color: HealthStyle.purple)
                if let debt {
                    HStack {
                        Text("有记录的 \(debt.recordedNights) 晚")
                        Spacer()
                        Text("目标完成 \(MetricFormatter.progressValue(GoalProgress(debt.completion * 100, goal: 100)))%")
                    }
                    .font(.caption.bold()).foregroundStyle(HealthStyle.muted)
                }
                Text(message).font(.subheadline).foregroundStyle(HealthStyle.muted)
            }
        }
    }

    private var message: String {
        guard let debt else { return "有夜间睡眠分期后才能估算待补时长。没有记录的夜晚不计入睡眠债。" }
        if !debt.hasDeficit { return "有记录的夜晚均达到目标，按平时的节奏休息就好。" }
        if debt.missingMinutes == 0 { return "累计不足半分钟，建议时长按整分钟取整。" }
        if debt.capped { return "建议时长最多为 9 小时，不必一晚补足。只累计未达标的部分，缺失记录不计。" }
        return "在每晚目标上加上待补时长。只累计未达标的部分，缺失记录不计。"
    }

    private func amount(_ title: String, value: String?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline).foregroundStyle(HealthStyle.muted)
            Text(value ?? "—").font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(color).monospacedDigit().minimumScaleFactor(0.6).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

struct SleepScoreCard: View {
    let score: SleepScore
    let goal: SleepGoal

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    CardHeading(title: "睡眠参考分构成", symbol: "chart.pie.fill", color: HealthStyle.purple)
                    Spacer(minLength: 4)
                    StatusBadge(title: "\(score.total) / 100", color: HealthStyle.purple)
                }
                component("时长", points: score.duration, limit: 50, color: HealthStyle.purple)
                component("就寝时间", points: score.bedtime, limit: 30, color: HealthStyle.blue)
                component("中断", points: score.interruptions, limit: 20, color: HealthStyle.aqua)
                Text("三项合计 \(score.total) 分，满分 100 分。仅供个人记录参考。")
                    .font(.caption).foregroundStyle(HealthStyle.muted)
                Divider()
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("时长：核心睡眠、深睡和快速眼动的合计时长，除以目标（\(MetricFormatter.duration(goal.seconds))），乘 50 后四舍五入，最多 50 分。")
                        Text("就寝时间：按首次入睡的本地时间，22:00 至次日 00:00 得 30 分。早于或晚于这个时段，每满 6 分钟扣 1 分。")
                        Text("中断：从 20 分起算。首次入睡到最后醒来之间，每段清醒扣 2 分，清醒累计每满 5 分钟再扣 1 分。没有记录的间隔不算清醒。")
                        Text("每项最低 0 分。小憩不参与夜间评分。")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    .font(.subheadline).foregroundStyle(HealthStyle.muted).lineSpacing(3)
                } label: {
                    Text("评分说明").font(.subheadline.bold())
                }
            }
        }
    }

    private func component(_ title: String, points: Int, limit: Int, color: Color) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                Text("\(points) / \(limit)").font(.subheadline.bold()).monospacedDigit().foregroundStyle(color)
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
        HealthCard(inset: 16) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    CardHeading(title: "生命体征", symbol: "heart.text.square.fill", color: HealthStyle.rose)
                    Spacer(minLength: 4)
                    switch vitals.conclusion {
                    case .stable: StatusBadge(title: "全部平稳", color: HealthStyle.teal)
                    case .deviation: StatusBadge(title: "有偏离项", color: HealthStyle.amber)
                    case .insufficient: StatusBadge(title: "记录不足", color: HealthStyle.muted)
                    }
                }
                let count = typeSize >= .accessibility3 ? 1 : (typeSize >= .xLarge ? 2 : 5)
                let columns = Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: count)
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(SleepVital.allCases, id: \.self) { vital in
                        if let comparison = vitals.comparisons[vital] {
                            VitalColumn(vital: vital, comparison: comparison, failed: vitals.failed.contains(vital))
                        }
                    }
                }
                if !vitals.failed.isEmpty {
                    Text("部分体征读取失败，请解锁后下拉重试。").font(.caption).foregroundStyle(HealthStyle.amber)
                }
                Text("圆点为当夜中位数，色带是此前 28 晚的个人范围。每项至少需要 3 晚记录，偏离仅表示超出过往范围。")
                    .font(.caption).foregroundStyle(HealthStyle.muted)
            }
        }
    }
}

private struct VitalColumn: View {
    let vital: SleepVital
    let comparison: VitalComparison
    let failed: Bool

    private var color: Color {
        switch vital {
        case .variability: return HealthStyle.purple
        case .pulse: return HealthStyle.rose
        case .breathing: return HealthStyle.aqua
        case .oxygen: return HealthStyle.blue
        case .wrist: return HealthStyle.amber
        }
    }

    private var status: String {
        if failed { return "读取失败" }
        switch comparison.status {
        case .within: return "范围内"
        case .above: return "偏高"
        case .below: return "偏低"
        case .none: return comparison.value == nil ? "暂无" : "积累中"
        }
    }

    private func number(_ value: Double?) -> String {
        MetricFormatter.number(value, digits: vital == .wrist ? 2 : 1)
    }

    var body: some View {
        VStack(spacing: 5) {
            Text(vital.rawValue).font(.caption.weight(.semibold))
            Text(number(comparison.value)).font(.system(.headline, design: .rounded, weight: .bold)).monospacedDigit()
            Text(vital.unit.displayName).font(.caption2).foregroundStyle(HealthStyle.muted)
            ZStack(alignment: .bottom) {
                Capsule().fill(HealthStyle.track).frame(width: 16, height: 84)
                if comparison.range != nil {
                    Capsule().fill(color.opacity(0.28)).frame(width: 16, height: 52).padding(.bottom, 16)
                }
                if let position = comparison.position {
                    Circle().fill(comparison.status == .within ? color : HealthStyle.amber)
                        .overlay(Circle().stroke(HealthStyle.surface, lineWidth: 2))
                        .frame(width: 16, height: 16).offset(y: -68 * CGFloat(position))
                }
            }
            .padding(.vertical, 4).accessibilityHidden(true)
            Text(status).font(.caption2.bold()).foregroundStyle(statusColor)
            if let range = comparison.range {
                Text("\(number(range.lowerBound))–\(number(range.upperBound))")
                    .font(.caption2).foregroundStyle(HealthStyle.muted).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity).minimumScaleFactor(0.58).multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
    }

    private var statusColor: Color {
        guard let status = comparison.status else { return HealthStyle.muted }
        return status == .within ? HealthStyle.teal : HealthStyle.amber
    }
}
