import SwiftUI

struct HabitsCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let habits: DailyHabits
    let note: String?

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 22) {
                CardRow {
                    CardHeading(title: "今日习惯", symbol: "checkmark.circle.fill", color: HealthStyle.teal)
                } trailing: {
                    Text(habits.completionLabel).font(.title3.bold()).monospacedDigit().foregroundStyle(HealthStyle.teal)
                }
                LazyVGrid(columns: DashboardLayout(typeSize: typeSize).metricColumns, spacing: 22) {
                    habit("睡眠", symbol: "moon.fill", progress: habits.sleep, color: HealthStyle.purple, unit: "小时")
                    habit("步数", symbol: "figure.walk", progress: habits.steps, color: HealthStyle.teal, unit: "步")
                    habit("日光", symbol: "sun.max.fill", progress: habits.daylight, color: HealthStyle.amber, unit: "分")
                    habit("锻炼", symbol: "figure.run", progress: habits.exercise, color: HealthStyle.rose, unit: "分")
                    habit("慢呼吸", symbol: "wind", progress: habits.breathing, color: HealthStyle.blue, unit: "分", personal: false)
                }
                if let note { Text(note).font(.subheadline).foregroundStyle(HealthStyle.muted) }
            }
        }
    }

    private func habit(_ title: String, symbol: String, progress: GoalProgress, color: Color, unit: String,
                       personal: Bool = true) -> some View {
        let reading = MetricFormatter.habitReading(progress, unit: unit)
        let goal = MetricFormatter.habitGoal(progress, unit: unit, personal: personal)
        return VStack(spacing: 8) {
            ZStack {
                ProgressRing(fraction: progress.fraction, color: color, width: 7)
                Image(systemName: progress.achieved ? "checkmark" : symbol)
                    .font(.title2.bold()).foregroundStyle(color)
            }
            .frame(width: typeSize.isAccessibilitySize ? 108 : 76, height: typeSize.isAccessibilitySize ? 108 : 76)
            Text(title).font(.headline)
            Text(reading.value).font(.system(.title, design: .rounded, weight: .bold))
            Text(goal).font(.footnote).foregroundStyle(HealthStyle.muted)
        }
        .frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
        .monospacedDigit().multilineTextAlignment(.center)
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
            VStack(alignment: .leading, spacing: 22) {
                CardHeading(title: "活动圆环", symbol: "circle.circle.fill", color: HealthStyle.rose)
                let layout = DashboardLayout(typeSize: typeSize).stacked ? AnyLayout(VStackLayout(spacing: 20)) : AnyLayout(HStackLayout(spacing: 20))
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
                    .aspectRatio(1, contentMode: .fit).frame(minWidth: 108, idealWidth: 132, maxWidth: 156)
                    VStack(alignment: .leading, spacing: 16) {
                        reading(rings.moveTitle, progress: rings.move, unit: rings.moveUnit, color: HealthStyle.rose)
                        reading("锻炼", progress: rings.exercise, unit: "分钟", color: HealthStyle.green)
                        reading("站立", progress: rings.stand, unit: "小时", color: HealthStyle.aqua)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let note { Text(note).font(.subheadline).foregroundStyle(HealthStyle.muted) }
            }
        }
    }

    private func reading(_ title: String, progress: GoalProgress, unit: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 10, height: 10)
                Text(title).font(.headline).foregroundStyle(HealthStyle.muted)
            }
            ReadingLine(value: MetricFormatter.progressValue(progress), unit: MetricFormatter.activityGoal(progress, unit: unit),
                        font: .system(.title, design: .rounded, weight: .bold))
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
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: count), spacing: 10) {
            ForEach(WaterServing.presets, id: \.self) { amount in
                Button { select(amount) } label: {
                    Text("\(amount)").font(.title3.bold()).monospacedDigit()
                        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 50)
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
                Label("快捷记录暂不可用，请下拉刷新后重试。", systemImage: "exclamationmark.circle")
                    .font(.body).foregroundStyle(HealthStyle.muted)
            }
        }
        .sheet(isPresented: $showsCapacity) { GoalEditor(setting: .cup, goals: home.goals.values) }
        .fullScreenCover(isPresented: $showsBreathing) { BreathingView(log: home.log) }
    }

    private func controls(_ counts: CheckIns) -> some View {
        let capacity = home.goals[.cup]
        let water = counts.waterLabels(using: home.goals.values)
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Label(counts.waterCaption, systemImage: "drop.fill").font(.title3.bold())
                Text(water.amount).font(.system(.title, design: .rounded, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .monospacedDigit().accessibilityElement(children: .combine)
            CardRow {
                Button { home.changeDrink(nil) } label: {
                    Text("撤销上笔").font(.headline).frame(minHeight: 48).contentShape(Rectangle())
                }
                .disabled(!counts.canUndoDrink)
            } trailing: {
                action(water.add, color: HealthStyle.blue) { home.changeDrink(capacity) }
            }
            CardRow {
                Text("下一杯（毫升）").foregroundStyle(HealthStyle.muted)
            } trailing: {
                Button("自定义") { showsCapacity = true }
                    .foregroundStyle(HealthStyle.blue).frame(minHeight: 48)
            }.font(.headline)
            WaterPresets(selection: capacity) { home.goals[.cup] = $0 }
            Divider()
            CardRow {
                VStack(alignment: .leading, spacing: 8) {
                    Label(counts.breathingCaption, systemImage: "wind").font(.headline)
                    Text(BreathingCycle.instruction).font(.subheadline).foregroundStyle(HealthStyle.muted)
                }
                .monospacedDigit().accessibilityElement(children: .combine)
            } trailing: {
                action(BreathingCycle.startTitle, color: HealthStyle.teal) { showsBreathing = true }
            }
        }
        .buttonStyle(.plain)
    }

    private func action(_ title: String, color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.headline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.vertical, 8).frame(minWidth: 48, minHeight: 50)
                .background(color, in: RoundedRectangle(cornerRadius: 20)).foregroundStyle(HealthStyle.surface)
                .contentShape(Rectangle())
        }
    }
}
