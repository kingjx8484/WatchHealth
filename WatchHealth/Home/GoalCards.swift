import SwiftUI

struct HabitsCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let habits: DailyHabits
    let note: String?

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: HealthDesignTokens.cardSpacing) {
                CardRow {
                    CardHeading(title: "今日习惯", symbol: "checkmark.circle.fill", color: HealthStyle.teal)
                } trailing: {
                    Text(habits.completionLabel).font(.headline.weight(.semibold)).monospacedDigit().foregroundStyle(HealthStyle.teal)
                }
                LazyVGrid(columns: DashboardLayout(typeSize: typeSize).metricColumns, spacing: HealthDesignTokens.cardSpacing) {
                    habit("睡眠", symbol: "moon.fill", progress: habits.sleep, color: HealthStyle.purple, unit: "小时")
                    habit("步数", symbol: "figure.walk", progress: habits.steps, color: HealthStyle.teal, unit: "步")
                    habit("日光", symbol: "sun.max.fill", progress: habits.daylight, color: HealthStyle.amber, unit: "分")
                    habit("锻炼", symbol: "figure.run", progress: habits.exercise, color: HealthStyle.rose, unit: "分")
                    habit("慢呼吸", symbol: "wind", progress: habits.breathing, color: HealthStyle.blue, unit: "分", personal: false)
                }
                if let note { Text(note).font(HealthDesignTokens.footnoteFont).foregroundStyle(HealthStyle.muted)
                    .lineLimit(2).minimumScaleFactor(0.8) }
            }
        }
    }

    private func habit(_ title: String, symbol: String, progress: GoalProgress, color: Color, unit: String,
                       personal: Bool = true) -> some View {
        let reading = MetricFormatter.habitReading(progress, unit: unit)
        let goal = MetricFormatter.habitGoal(progress, unit: unit, personal: personal)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: progress.achieved ? "checkmark.circle.fill" : symbol)
                    .font(.caption.weight(.semibold)).foregroundStyle(color).accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            CardRow {
                ReadingLine(value: reading.value, unit: reading.value == "—" ? "" : unit,
                            font: .system(.title, design: .rounded, weight: .bold))
            } trailing: {
                Text(goal).font(.caption2).foregroundStyle(HealthStyle.muted)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            ProgressTrack(fraction: progress.fraction, color: color)
        }
        .padding(10)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(reading.spoken)，\(goal)")
    }
}

struct ActivityCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let rings: ActivityRings
    let note: String?

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: HealthDesignTokens.cardSpacing) {
                CardHeading(title: "活动圆环", symbol: "circle.circle.fill", color: HealthStyle.rose)
                let layout = DashboardLayout(typeSize: typeSize).stacked ? AnyLayout(VStackLayout(spacing: HealthDesignTokens.cardSpacing)) : AnyLayout(HStackLayout(spacing: HealthDesignTokens.cardSpacing))
                layout {
                    ZStack {
                        ProgressRing(fraction: rings.move.fraction, color: HealthStyle.rose, width: 12)
                        ProgressRing(fraction: rings.exercise.fraction, color: HealthStyle.green, width: 12).padding(16)
                        ProgressRing(fraction: rings.stand.fraction, color: HealthStyle.aqua, width: 12).padding(32)
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "figure.walk").font(.title3.bold()).foregroundStyle(HealthStyle.ink)
                                .accessibilityHidden(true)
                        }
                    }
                    .aspectRatio(1, contentMode: .fit).frame(width: HealthDesignTokens.compactRingSize,
                                                            height: HealthDesignTokens.compactRingSize)
                    VStack(alignment: .leading, spacing: 8) {
                        reading(rings.moveTitle, progress: rings.move, unit: rings.moveUnit, color: HealthStyle.rose)
                        reading("锻炼", progress: rings.exercise, unit: "分钟", color: HealthStyle.green)
                        reading("站立", progress: rings.stand, unit: "小时", color: HealthStyle.aqua)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let note { Text(note).font(HealthDesignTokens.footnoteFont).foregroundStyle(HealthStyle.muted)
                    .lineLimit(2).minimumScaleFactor(0.8) }
            }
        }
    }

    private func reading(_ title: String, progress: GoalProgress, unit: String, color: Color) -> some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(HealthStyle.muted)
            }
            Spacer(minLength: 0)
            ReadingLine(value: MetricFormatter.progressValue(progress), unit: MetricFormatter.activityGoal(progress, unit: unit),
                        font: .system(.title3, design: .rounded, weight: .bold))
        }
        .accessibilityElement(children: .combine)
    }
}

struct WaterPresets: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let selection: Int
    let select: (Int) -> Void

    var body: some View {
        let count = DashboardLayout(typeSize: typeSize).waterColumnCount
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: HealthDesignTokens.headingSpacing), count: count),
                  spacing: HealthDesignTokens.headingSpacing) {
            ForEach(WaterServing.presets, id: \.self) { amount in
                Button { select(amount) } label: {
                    Text("\(amount)").font(.headline.weight(.semibold)).monospacedDigit()
                        .padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: HealthDesignTokens.controlHeight)
                        .foregroundStyle(amount == selection ? HealthStyle.surface : HealthStyle.blue)
                        .background(amount == selection ? HealthStyle.blue : HealthStyle.blue.opacity(0.1),
                                    in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(amount) 毫升")
                .accessibilityAddTraits(amount == selection ? .isSelected : [])
            }
        }
    }
}

@MainActor
struct QuickRecordCard: View {
    @Environment(HomeModel.self) private var home
    @State private var showsBreathing = false
    @State private var showsCapacity = false

    var body: some View {
        HealthCard {
            if let counts = home.log.counts {
                controls(counts)
            } else {
                CardRow {
                    CardHeading(title: "快捷记录", symbol: "drop.fill", color: HealthStyle.blue)
                } trailing: {
                    Text("暂不可用 · 下拉刷新").font(.caption).foregroundStyle(HealthStyle.muted)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
            }
        }
        .sheet(isPresented: $showsCapacity) { GoalEditor(setting: .cup, goals: home.goals.values) }
        .fullScreenCover(isPresented: $showsBreathing) { BreathingView(log: home.log) }
    }

    private func controls(_ counts: CheckIns) -> some View {
        let capacity = home.goals[.cup]
        let water = counts.waterLabels(using: home.goals.values)
        return VStack(alignment: .leading, spacing: HealthDesignTokens.cardSpacing) {
            CardRow {
                CardHeading(title: "喝水", symbol: "drop.fill", color: HealthStyle.blue)
            } trailing: {
                Text(counts.waterCaption).font(.caption).foregroundStyle(HealthStyle.muted)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            CardRow {
                Text(water.amount).font(.system(.title, design: .rounded, weight: .bold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            } trailing: {
                action(water.add, color: HealthStyle.blue) { home.changeDrink(capacity) }
            }
            CardRow {
                Button { home.changeDrink(nil) } label: {
                    Text("撤销上笔").font(.subheadline.weight(.semibold))
                        .frame(minHeight: HealthDesignTokens.controlHeight).contentShape(Rectangle())
                }
                .disabled(!counts.canUndoDrink)
            } trailing: {
                Button("自定义") { showsCapacity = true }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(HealthStyle.blue)
                    .frame(minHeight: HealthDesignTokens.controlHeight)
            }
            WaterPresets(selection: capacity) { home.goals[.cup] = $0 }
            Divider()
            CardRow {
                CardHeading(title: "慢呼吸", symbol: "wind", color: HealthStyle.teal)
            } trailing: {
                action(BreathingCycle.startTitle, color: HealthStyle.teal) { showsBreathing = true }
            }
            CardRow {
                Text(counts.breathingCaption).font(.caption).foregroundStyle(HealthStyle.muted)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            } trailing: {
                Text(BreathingCycle.instruction).font(.caption).foregroundStyle(HealthStyle.muted)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .buttonStyle(.plain)
    }

    private func action(_ title: String, color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.subheadline.weight(.semibold)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .frame(minWidth: HealthDesignTokens.controlHeight, minHeight: HealthDesignTokens.controlHeight)
                .background(color, in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(HealthStyle.surface)
                .contentShape(Rectangle())
        }
    }
}
