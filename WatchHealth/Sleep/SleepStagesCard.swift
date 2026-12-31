import HealthKit
import SwiftUI

private extension SleepStages.Portion {
    var title: String {
        switch stage {
        case .asleepDeep: return "深睡"
        default: return MetricFormatter.sleepStage(stage)
        }
    }

    var differenceColor: Color {
        switch differenceTone {
        case .neutral: return HealthStyle.muted
        case .increased: return HealthStyle.teal
        case .decreased: return HealthStyle.rose
        }
    }

    var color: Color { HealthStyle.sleepStageColor(stage) }
}

struct SleepStageBar: View {
    let portions: [SleepStages.Portion]

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(portions) { portion in
                    portion.color.frame(width: geometry.size.width * CGFloat(portion.share))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 14).accessibilityHidden(true)
    }
}

struct SleepStagesCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var laneWidth: CGFloat = 330
    @State private var expanded = false
    let stages: SleepStages
    let mode: SleepMode

    var body: some View {
        let layout = DashboardLayout(typeSize: typeSize)
        HealthCard {
            VStack(alignment: .leading, spacing: 20) {
                CardHeading(title: "睡眠阶段", symbol: "bed.double.fill", color: HealthStyle.purple)
                if mode == .nap, stages.sessions.count > 1 {
                    ForEach(stages.sessions, id: \.start) { session in
                        let times = SleepStages.clocks(in: session, calendar: .current)
                        CardRow {
                            Text("\(times.start) → \(times.end)")
                                .fixedSize(horizontal: false, vertical: true)
                        } trailing: {
                            Text("小憩时段")
                        }
                        .font(.body).monospacedDigit().foregroundStyle(HealthStyle.muted)
                        .accessibilityElement(children: .combine)
                    }
                }
                if layout.stacked {
                    ScrollView(.horizontal) {
                        SleepLanes(stages: stages).frame(width: laneWidth).padding(.bottom, 6)
                    }
                } else {
                    SleepLanes(stages: stages)
                }
                if let note = stages.laneClockNote(calendar: .current) {
                    Text(note).font(.body).foregroundStyle(HealthStyle.muted).fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("分段明细", isExpanded: $expanded) {
                    if expanded {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            Text("仅列统计时段内的分段。空白间隔不算清醒，不计入占比。")
                                .font(.footnote).foregroundStyle(HealthStyle.muted)
                            ForEach(stages.summary.timelineRows(calendar: .current)) { row in
                                Divider()
                                SleepSegmentRow(row: row)
                            }
                        }.padding(.top, 8)
                    }
                }.font(.headline)
                SleepStageBar(portions: stages.portions)
                LazyVGrid(columns: layout.metricColumns, spacing: 14) {
                    ForEach(stages.portions) { portion in
                        stageTile(portion)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(mode == .night ? "均值取此前 7 晚的有效记录" : "均值参考此前 7 天的小憩记录")
                        .fontWeight(.semibold)
                    Text("占比含清醒时长，实际睡眠不含清醒时长。")
                    if mode == .nap { Text("统计 12:00 到 18:00 的小憩，不计入夜间评分。") }
                }
                .font(.footnote).foregroundStyle(HealthStyle.muted)
            }
        }
    }

    private func stageTile(_ portion: SleepStages.Portion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(portion.color).frame(width: 10, height: 10)
                Text(portion.title).font(.headline)
            }
            Text("\(portion.displayPercent)%").font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(portion.color)
            Text(MetricFormatter.duration(portion.seconds))
                .font(.system(.title2, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                if let delta = portion.differenceMinutes?.rounded() {
                    let sign = delta > 0 ? "+" : ""
                    let number = MetricFormatter.number(delta == 0 ? 0 : delta)
                    Text("较均值 \(sign)\(number) 分钟")
                        .foregroundStyle(portion.differenceColor)
                } else {
                    Text("较均值 —").foregroundStyle(HealthStyle.muted)
                }
                if portion.stage == .awake {
                    Text("醒来 \(stages.awakenings) 次").foregroundStyle(HealthStyle.muted)
                } else {
                    let mean = portion.meanSeconds.map { MetricFormatter.duration($0) } ?? "—"
                    Text("均值 \(mean)").foregroundStyle(HealthStyle.muted)
                }
            }
            .font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(portion.color.opacity(0.085), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct SleepLanes: View {
    let stages: SleepStages
    @ScaledMetric(relativeTo: .footnote) private var rowHeight: CGFloat = 44
    @ScaledMetric(relativeTo: .footnote) private var tickWidth: CGFloat = 42

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(stages.portions) { portion in
                    Text(portion.title).font(.footnote.weight(.medium)).foregroundStyle(HealthStyle.muted)
                        .fixedSize().frame(height: rowHeight)
                }
            }
            VStack(spacing: 5) {
                Canvas { context, size in
                    guard size.width.isFinite, size.width > 0, size.height.isFinite, size.height > 0,
                          !stages.portions.isEmpty else { return }
                    let height = size.height / CGFloat(stages.portions.count)
                    for row in stages.portions.indices {
                        let rect = CGRect(x: 0, y: CGFloat(row) * height + 3, width: size.width, height: max(0, height - 6))
                        context.fill(Path(roundedRect: rect, cornerRadius: 8), with: .color(HealthStyle.track.opacity(0.55)))
                    }
                    for index in stages.ticks.indices {
                        guard let offset = stages.tickOffset(index, width: size.width) else { continue }
                        var guide = Path()
                        guide.move(to: CGPoint(x: offset, y: 0))
                        guide.addLine(to: CGPoint(x: offset, y: size.height))
                        context.stroke(guide, with: .color(HealthStyle.muted.opacity(0.25)),
                                       style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    }
                    for bar in stages.bars {
                        guard let range = bar.horizontalRange(width: size.width), stages.portions.indices.contains(bar.row) else { continue }
                        let left = range.lowerBound
                        let center = height * (CGFloat(bar.row) + 0.5)
                        let color = stages.portions[bar.row].color
                        if let previous = bar.previousRow {
                            var link = Path()
                            link.move(to: CGPoint(x: left, y: height * (CGFloat(previous) + 0.5)))
                            link.addLine(to: CGPoint(x: left, y: center))
                            context.stroke(link, with: .color(color.opacity(0.46)), lineWidth: 2)
                        }
                        let width = range.upperBound - left
                        let rect = CGRect(x: left, y: center - height * 0.29, width: width, height: height * 0.58)
                        context.fill(Path(roundedRect: rect, cornerRadius: min(5, width / 2)), with: .color(color))
                    }
                }
                .frame(height: rowHeight * CGFloat(stages.portions.count)).clipped()
                Canvas { context, size in
                    guard stages.laneClockNote(calendar: .current) == nil else { return }
                    for index in stages.tickLabelIndices(width: size.width, labelWidth: tickWidth) {
                        guard let offset = stages.tickOffset(index, width: size.width) else { continue }
                        let anchor: UnitPoint = index == 0 ? .leading : (index == stages.ticks.count - 1 ? .trailing : .center)
                        let label: Text = Text(MetricFormatter.clock(stages.ticks[index], includingSeconds: stages.ticks.count == 2))
                            .font(.footnote.monospacedDigit()).foregroundStyle(HealthStyle.muted)
                        context.draw(label, at: CGPoint(x: offset, y: size.height / 2), anchor: anchor)
                    }
                }
                .frame(height: rowHeight * 0.5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("睡眠分期时间线")
        .accessibilityValue(stages.summary.timelineDescription)
        .accessibilityHint("可展开分段明细逐段查看。")
    }
}
