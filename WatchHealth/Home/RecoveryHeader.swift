import Foundation
import SwiftUI

struct RecoveryHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var scoreSize: CGFloat = 56
    @ScaledMetric(relativeTo: .largeTitle) private var ringDiameter: CGFloat = 166
    @State private var showsExplanation = false
    let date: Date
    let cards: TodayCards
    let showsSummary: Bool
    private var report: RecoveryReport { cards.report }
    private var recoveryColor: Color { report.level?.zone.color ?? .secondary }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(date.formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN"))))
                        .font(.body.weight(.medium)).foregroundStyle(HealthStyle.mint)
                    Text("今日").font(.system(.largeTitle, design: .rounded, weight: .bold))
                }
                Spacer()
                if showsSummary {
                    Button { showsExplanation = true } label: {
                        Image(systemName: "info.circle").font(.title3)
                            .frame(minWidth: 48, minHeight: 48).background(.white.opacity(0.13), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("了解恢复分与今日状态")
                }
            }
            if showsSummary { summary }
        }
        .sheet(isPresented: $showsExplanation) { ScoreExplanation() }
    }

    private var summary: some View {
        let stacked = DashboardLayout(typeSize: typeSize).stacked
        return VStack(alignment: .leading, spacing: 20) {
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 18)) : AnyLayout(HStackLayout(spacing: 18))
            layout {
                scoreDisplay
                VStack(alignment: .leading, spacing: 14) {
                    if let level = report.level {
                        Label {
                            Text(level.rawValue).foregroundStyle(.white)
                        } icon: {
                            Image(systemName: "sparkles").foregroundStyle(recoveryColor)
                        }
                            .font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 18))
                            .accessibilityLabel(Text(level.zoneLabel))
                    }
                    if cards.showsBuilding {
                        Label("建立中", systemImage: "circle.dotted")
                            .font(.subheadline.bold()).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 16))
                        if let reason = cards.buildingReason {
                            Text(reason).font(.footnote).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(cards.recoveryMessage)
                        .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    if let basis = cards.recoveryBasis {
                        Text(basis).font(.footnote).foregroundStyle(HealthStyle.mint)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            let statsLayout = stacked ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            statsLayout {
                stat("夜间心率变异性", symbol: "waveform.path.ecg", color: HealthStyle.mint,
                     value: MetricFormatter.number(report.night.hrv), unit: "毫秒",
                     caption: cards.hrvCaption)
                stat("睡眠心率", symbol: "heart.fill", color: Color(red: 1, green: 0.76, blue: 0.78),
                     value: MetricFormatter.number(report.night.heartRate), unit: "次/分",
                     caption: cards.pulseCaption)
            }
            stat("实际睡眠", symbol: "moon.fill", color: Color(red: 1, green: 0.90, blue: 0.61),
                 value: report.night.seconds.map { MetricFormatter.duration($0) } ?? "—", unit: "",
                 caption: [cards.sleepComparison, cards.sleepCaption].compactMap { $0 }.joined(separator: "\n"))
            if let note = cards.comparisonNote {
                Text(note).font(.footnote).foregroundStyle(.white.opacity(0.9))
            }
        }
    }

    private var scoreDisplay: some View {
        Group {
            if typeSize.isAccessibilitySize {
                ReadingLine(value: report.score.map { String($0) } ?? "—", unit: "恢复分",
                            font: .system(size: scoreSize, weight: .bold, design: .rounded), unitFont: .headline, unitColor: .white)
            } else {
                scoreRing
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MetricFormatter.scoreLabel("恢复分", score: report.score))
    }

    private var scoreRing: some View {
        ZStack {
            ProgressRing(fraction: report.score.map { Double($0) / 100 }, color: recoveryColor, width: 13,
                         track: .white.opacity(0.2), endColor: recoveryColor)
            Circle().stroke(.white.opacity(0.42), style: StrokeStyle(lineWidth: 3, dash: [1, 6])).padding(21)
            VStack(spacing: 0) {
                Text(report.score.map { String($0) } ?? "—")
                    .font(.system(size: scoreSize, weight: .bold, design: .rounded)).monospacedDigit()
                Text("恢复分").font(.headline).foregroundStyle(.white)
            }
        }
        .frame(width: ringDiameter, height: ringDiameter)
    }

    private func stat(_ title: String, symbol: String, color: Color, value: String, unit: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
                Text(title)
            }
            .font(.subheadline.bold())
            ReadingLine(value: value, unit: value == "—" ? "" : unit, unitColor: .white)
            Text(caption).font(.footnote).foregroundStyle(.white.opacity(0.92))
        }
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15)
        .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.16)))
        .accessibilityElement(children: .combine)
    }
}

private struct ScoreExplanation: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("恢复分") {
                    Text("恢复分 0 至 54 分为红区，55 至 69 分为黄区，70 分起为绿区。绿区内，85 分起显示“黄金恢复”。颜色不代表今日状态或压力。")
                    Text("夜间心率变异性占 40%，睡眠心率占 25%，实际睡眠时长占 20%，深睡和快速眼动睡眠占比占 15%。缺项时仅按可用项目加权，没有数据就不评分。")
                    Text("仅统计前一晚 18 时至当天中午的核心、深度和快速眼动睡眠。每晚先取睡着时的心率与心率变异性中位数，再用此前 28 晚的中位数作为个人基线。")
                    Text("实际睡眠显示当晚睡着的时长，与此前 28 晚有效时长的中位数比较，不把缺失的夜晚当作零。")
                    Text("任一夜间基线不足 14 晚，或当晚评分项目不全时，显示“建立中”。进度卡统计有夜间心率变异性的历史晚数。")
                }
                Section("今日状态") {
                    Text("综合夜间心率变异性的变化和今日静息心率偏离个人基线的程度。缺少任一指标或基线时，不评估状态。")
                }
                Section("如何看图") {
                    Text("身体指标显示最新采样，趋势图按最近 7 天的日均值绘制。虚线基线和血氧常态标记取此前 28 天日均值的中位数。血氧和最大摄氧量刻度标记最新值，不是周趋势。最大摄氧量按 30、40、50 分段，未按年龄或性别调整。")
                    Text("这些分数和分段仅用于了解自己的记录变化，不用于诊断。")
                }
            }
            .navigationTitle("指标说明").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct BaselineCard: View {
    let days: Int
    let message: String
    let onClose: () -> Void

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                CardRow {
                    CardHeading(title: "个人基线", symbol: "chart.line.uptrend.xyaxis", color: HealthStyle.teal)
                } trailing: {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.headline)
                            .foregroundStyle(HealthStyle.muted).frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("关闭基线进度卡")
                }
                Text(message)
                    .font(.headline)
                ProgressTrack(fraction: DashboardMath.fraction(Double(days), of: Double(RecoveryReport.targetDays)),
                              color: HealthStyle.teal)
                Text("睡觉时佩戴手表，积累 \(RecoveryReport.targetDays) 晚心率变异性记录。")
                    .font(.footnote).foregroundStyle(HealthStyle.muted)
            }
        }
    }
}

struct DailyStateCard: View {
    let state: DailyState?
    let message: String

    private var tint: Color {
        switch state {
        case .great: return HealthStyle.green
        case .steady: return HealthStyle.teal
        case .elevated: return HealthStyle.amber
        case .high: return HealthStyle.rose
        case nil: return HealthStyle.muted
        }
    }

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 14) {
                CardRow {
                    CardHeading(title: "今日状态", symbol: "waveform", color: tint)
                } trailing: {
                    SignalBars(filled: state?.bars, color: tint)
                }
                Text(state?.rawValue ?? "—").font(.title.bold()).foregroundStyle(tint)
                Text(message)
                    .font(.body).foregroundStyle(HealthStyle.muted)
            }
        }
    }
}
