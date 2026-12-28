import SwiftUI

struct HabitsCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let habits: DailyHabits
    let note: String?

    var body: some View {
        HealthCard {
            VStack(spacing: 18) {
                HStack {
                    CardHeading(title: "今日习惯", symbol: "checkmark.circle.fill", color: HealthStyle.teal)
                    Spacer()
                    Text("\(habits.completed)/5 达成").font(.subheadline.bold()).foregroundStyle(HealthStyle.teal)
                }
                let count = typeSize >= .accessibility3 ? 1 : (typeSize >= .xLarge ? 2 : 5)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: count), spacing: 16) {
                    habit("睡眠", symbol: "moon.fill", progress: habits.sleep, color: HealthStyle.purple, unit: "小时")
                    habit("步数", symbol: "figure.walk", progress: habits.steps, color: HealthStyle.teal, unit: "步")
                    habit("日光", symbol: "sun.max.fill", progress: habits.daylight, color: HealthStyle.amber, unit: "分")
                    habit("锻炼", symbol: "figure.run", progress: habits.exercise, color: HealthStyle.rose, unit: "分")
                    habit("慢呼吸", symbol: "wind", progress: habits.breathing, color: HealthStyle.blue, unit: "分", personal: false)
                }
                if let note { Text(note).font(.caption).foregroundStyle(HealthStyle.muted) }
            }
        }
    }

    private func habit(_ title: String, symbol: String, progress: GoalProgress, color: Color, unit: String,
                       personal: Bool = true) -> some View {
        let value = MetricFormatter.progressValue(progress, digits: unit == "小时" ? 1 : 0)
        let goal = MetricFormatter.habitGoal(progress, unit: unit, personal: personal)
        return VStack(spacing: 5) {
            ZStack {
                ProgressRing(fraction: progress.fraction, color: color, width: 5)
                Image(systemName: progress.achieved ? "checkmark" : symbol)
                    .font(.body.bold()).foregroundStyle(color)
            }
            .aspectRatio(1, contentMode: .fit).frame(maxWidth: 57)
            Text(title).font(.caption.weight(.medium))
            Text(value).font(.system(.subheadline, design: .rounded, weight: .bold))
            Text(goal).font(.caption2).foregroundStyle(HealthStyle.muted).fixedSize(horizontal: false, vertical: true)
        }
        .minimumScaleFactor(0.65).monospacedDigit().multilineTextAlignment(.center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(value)\(unit)，\(goal)")
    }
}

struct ActivityCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let rings: ActivityRings
    let note: String?

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 18) {
                CardHeading(title: "活动圆环", symbol: "circle.circle.fill", color: HealthStyle.rose)
                let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 20))
                layout {
                    ZStack {
                        ProgressRing(fraction: rings.move.fraction, color: HealthStyle.rose, width: 12)
                        ProgressRing(fraction: rings.exercise.fraction, color: HealthStyle.green, width: 12).padding(16)
                        ProgressRing(fraction: rings.stand.fraction, color: HealthStyle.aqua, width: 12).padding(32)
                        Image(systemName: "figure.walk").font(.title3.bold()).foregroundStyle(HealthStyle.ink)
                            .accessibilityHidden(true)
                    }
                    .aspectRatio(1, contentMode: .fit).frame(minWidth: 108, idealWidth: 132, maxWidth: 156)
                    VStack(alignment: .leading, spacing: 10) {
                        reading(rings.moveTitle, progress: rings.move, unit: rings.moveUnit, color: HealthStyle.rose)
                        reading("锻炼", progress: rings.exercise, unit: "分钟", color: HealthStyle.green)
                        reading("站立", progress: rings.stand, unit: "小时", color: HealthStyle.aqua)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let note { Text(note).font(.caption).foregroundStyle(HealthStyle.muted) }
            }
        }
    }

    private func reading(_ title: String, progress: GoalProgress, unit: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title).font(.caption.weight(.medium)).foregroundStyle(HealthStyle.muted)
            }
            ReadingLine(value: MetricFormatter.progressValue(progress), unit: MetricFormatter.activityGoal(progress, unit: unit),
                        font: .system(.title3, design: .rounded, weight: .bold))
        }
        .accessibilityElement(children: .combine)
    }
}

struct WaterPresets: View {
    @ScaledMetric(relativeTo: .subheadline) private var cellWidth: CGFloat = 46
    let selection: Int
    let select: (Int) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: max(44, cellWidth)), spacing: 6)], spacing: 6) {
            ForEach(WaterServing.presets, id: \.self) { amount in
                Button { select(amount) } label: {
                    Text("\(amount)").font(.subheadline.bold()).monospacedDigit()
                        .frame(maxWidth: .infinity, minHeight: 44)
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
        HealthCard(inset: 16) {
            if let counts = home.log.counts {
                controls(counts)
            } else {
                Label("快捷记录暂不可用，请下拉刷新后重试。", systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(HealthStyle.muted)
            }
        }
        .sheet(isPresented: $showsCapacity) { GoalEditor(setting: .cup, goals: home.goals.values) }
        .fullScreenCover(isPresented: $showsBreathing) { BreathingView(log: home.log) }
    }

    private func controls(_ counts: CheckIns) -> some View {
        let capacity = home.goals[.cup]
        let water = counts.waterLabels(using: home.goals.values)
        return VStack(alignment: .leading, spacing: 12) {
            row(counts.waterCaption, detail: water.amount, symbol: "drop.fill") {
                HStack(spacing: 8) {
                    Button { home.changeDrink(nil) } label: {
                        Text("撤销上笔").font(.caption.bold())
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .disabled(!counts.canUndoDrink)
                    action(water.add, color: HealthStyle.blue) { home.changeDrink(capacity) }
                }
            }
            HStack {
                Text("下一杯（毫升）").foregroundStyle(HealthStyle.muted)
                Spacer()
                Button("自定义") { showsCapacity = true }
                    .foregroundStyle(HealthStyle.blue).frame(minHeight: 44)
            }.font(.subheadline.bold())
            WaterPresets(selection: capacity) { home.goals[.cup] = $0 }
            Divider()
            row(counts.breathingCaption, detail: BreathingCycle.instruction, symbol: "wind") {
                action(BreathingCycle.startTitle, color: HealthStyle.teal) { showsBreathing = true }
            }
        }
        .buttonStyle(.plain)
    }

    private func row<Actions: View>(_ title: String, detail: String, symbol: String,
                                    @ViewBuilder actions: () -> Actions) -> some View {
        let summary = VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol).font(.subheadline.bold())
            Text(detail).font(.caption).foregroundStyle(HealthStyle.muted)
        }
        .monospacedDigit().accessibilityElement(children: .combine)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                summary.fixedSize()
                Spacer(minLength: 0)
                actions().fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                summary
                actions()
            }
        }
    }

    private func action(_ title: String, color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.subheadline.bold()).padding(.horizontal, 14)
                .frame(minWidth: 44, minHeight: 44)
                .background(color, in: Capsule()).foregroundStyle(HealthStyle.surface)
                .contentShape(Rectangle())
        }
    }
}
