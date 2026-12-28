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
                    habit("慢呼吸", symbol: "wind", progress: habits.breathing, color: HealthStyle.blue, unit: "分")
                }
                if let note { Text(note).font(.caption).foregroundStyle(HealthStyle.muted) }
            }
        }
    }

    private func habit(_ title: String, symbol: String, progress: GoalProgress, color: Color, unit: String) -> some View {
        let value = unit == "小时" && !progress.achieved && (progress.value ?? 0) < 0.1
            ? MetricFormatter.sleepHours(progress.value, digits: 1)
            : MetricFormatter.progressValue(progress, digits: unit == "小时" ? 1 : 0)
        let goal = MetricFormatter.number(progress.goal, digits: unit == "小时" ? 1 : 0)
        return VStack(spacing: 5) {
            ZStack {
                ProgressRing(fraction: progress.fraction, color: color, width: 5)
                Image(systemName: progress.achieved ? "checkmark" : symbol)
                    .font(.body.bold()).foregroundStyle(color)
            }
            .aspectRatio(1, contentMode: .fit).frame(maxWidth: 57)
            Text(title).font(.caption.weight(.medium))
            Text(value).font(.system(.subheadline, design: .rounded, weight: .bold))
            Text("/ \(goal)\(unit)").font(.caption2).foregroundStyle(HealthStyle.muted)
        }
        .minimumScaleFactor(0.65).monospacedDigit().multilineTextAlignment(.center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(value)\(unit)，目标 \(goal)\(unit)")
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

@MainActor
struct WaterCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let log: DailyLog
    let goals: DailyGoals

    var body: some View {
        let water = log.counts.water(using: goals)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        HealthCard {
            VStack(alignment: .leading, spacing: 15) {
                layout {
                    CardHeading(title: "今日喝水", symbol: "drop.fill", color: HealthStyle.blue)
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Button {
                        log.record { $0.undoDrink() }
                    } label: {
                        Label("撤销一杯", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.medium)).frame(minHeight: 44)
                    }
                    .tint(HealthStyle.muted)
                    .disabled(log.counts.cups == 0)
                }
                ReadingLine(value: MetricFormatter.number(water.value), unit: "/ \(MetricFormatter.number(water.goal)) 毫升",
                            font: .system(.largeTitle, design: .rounded, weight: .bold), unitFont: .body)
                ProgressTrack(fraction: water.fraction, color: HealthStyle.blue)
                layout {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(log.counts.waterCaption).font(.subheadline)
                        Text("每杯 \(goals[.cup]) 毫升").font(.caption)
                    }
                    .foregroundStyle(HealthStyle.muted)
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Button {
                        log.record { $0.drink() }
                    } label: {
                        Label("喝一杯", systemImage: "plus").font(.subheadline.bold())
                            .padding(.horizontal, 16).frame(minHeight: 44)
                            .background(HealthStyle.blue.opacity(0.12), in: Capsule())
                            .foregroundStyle(HealthStyle.blue)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
