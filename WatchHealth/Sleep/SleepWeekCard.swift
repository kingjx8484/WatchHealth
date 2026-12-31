import HealthKit
import SwiftUI

struct SleepWeekCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var showShares: Bool
    let week: SleepWeek
    let range: ClosedRange<Date>?
    let select: (Date) -> Void

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 14) {
                CardHeading(title: "近 7 晚", symbol: "chart.bar.fill", color: HealthStyle.purple)
                    .accessibilityAddTraits(.isHeader)
                Text("从所选起床日往前看，缺少有效分期的夜晚留空。")
                    .font(.body).foregroundStyle(HealthStyle.muted)
                if week.longest != nil {
                    Picker("周视图", selection: $showShares) {
                        Text("睡眠时长").tag(false)
                        Text("分期占比").tag(true)
                    }
                    .modifier(AdaptivePickerLayout())
                    Text(showShares ? "占比包含清醒，不计记录间隔。仅列已记录的分期，短段取整后可能为 0%。"
                                    : "实际睡眠不含清醒。最长的一晚占满整条。")
                        .font(.body).foregroundStyle(HealthStyle.muted)
                }
                ForEach(week.nights) { night in
                    Divider()
                    nightRow(night)
                }
            }
        }
    }

    private func nightRow(_ night: SleepWeek.Night) -> some View {
        let selected = night.day == week.nights.first?.day
        let canOpen = night.canOpen(in: range)
        let date = night.day.formatted(.dateTime.year().month().day().weekday().locale(Locale(identifier: "zh_CN")))
        let content = VStack(alignment: .leading, spacing: 10) {
            CardRow {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(night.day.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN"))))
                            .fixedSize(horizontal: false, vertical: true)
                        if canOpen {
                            Image(systemName: "chevron.right").foregroundStyle(HealthStyle.purple).accessibilityHidden(true)
                        }
                    }
                    .font(.headline)
                    if selected { Text("所选晚").font(.subheadline.bold()).foregroundStyle(HealthStyle.purple) }
                    if let status = night.statusLabel {
                        Text(status).font(.headline).foregroundStyle(HealthStyle.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } trailing: {
                Text(night.durationLabel ?? "—")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(night.seconds == nil ? HealthStyle.muted : HealthStyle.ink)
            }
            .monospacedDigit().fixedSize(horizontal: false, vertical: true)
            if let fraction = week.durationFraction(for: night) {
                if showShares {
                    SleepStageBar(portions: night.portions)
                    LazyVGrid(columns: DashboardLayout(typeSize: typeSize).metricColumns, alignment: .leading, spacing: 10) {
                        ForEach(night.portions) { portion in
                            let color = HealthStyle.sleepStageColor(portion.stage)
                            ReadingLine(value: "\(portion.displayPercent)%", unit: MetricFormatter.sleepStage(portion.stage),
                                        font: .system(.title, design: .rounded, weight: .bold), unitFont: .headline, unitColor: color)
                                .foregroundStyle(color)
                        }
                    }
                } else {
                    GeometryReader { geometry in
                        Capsule().fill(HealthStyle.purple).frame(width: geometry.size.width * CGFloat(fraction))
                    }
                    .frame(height: 14).background(HealthStyle.track, in: Capsule()).accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .multilineTextAlignment(.leading).contentShape(Rectangle())

        return Group {
            if canOpen {
                Button { select(night.day) } label: { content }
                    .buttonStyle(.plain)
                    .accessibilityHint("查看这一晚的睡眠详情")
            } else {
                content.accessibilityElement(children: .ignore)
            }
        }
        .accessibilityLabel("起床日，\(date)")
        .accessibilityValue(night.readingLabel(showShares: showShares))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
