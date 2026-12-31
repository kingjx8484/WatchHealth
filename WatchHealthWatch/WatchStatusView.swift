#if os(watchOS)
import Foundation
import SwiftUI

@MainActor
struct WatchStatusView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title) private var glanceDiameter: CGFloat = 76
    @State private var page = WatchPage.recovery
    @ObservedObject var receiver: WatchSnapshotReceiver
    let date: Date

    var body: some View {
        let display = WatchSnapshotDisplay(date: date, snapshot: receiver.snapshot)
        let hasReadings = display.notice == nil
        TabView(selection: $page) {
            ForEach(WatchPage.pages(hasReadings: hasReadings), id: \.self) { item in
                ScrollView {
                    VStack(spacing: 8) {
                        if item == .records {
                            WatchRecordsView(receiver: receiver, date: date)
                        } else if let notice = display.notice {
                            Image(systemName: "iphone").font(.title2).foregroundStyle(.mint).accessibilityHidden(true)
                            Text(notice == .expired ? "等待今日更新" : notice.rawValue)
                                .font(.headline).accessibilityAddTraits(.isHeader)
                            if notice == .expired, let last = receiver.snapshot, last.hasReadings {
                                Text("上次更新 \(last.updatedAt, format: .dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN")))")
                                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                            }
                            if let hint = display.hint { note(hint) }
                        } else if let snapshot = receiver.snapshot {
                            if item == .recovery { glance(snapshot) }
                            else if item == .sleep { sleep(snapshot) }
                            else { today(snapshot) }
                            Text("\(snapshot.timeTitle) \(snapshot.readAt ?? snapshot.updatedAt, format: .dateTime.hour().minute().locale(Locale(identifier: "zh_CN")))")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if receiver.activationFailed {
                            Text("同步失败").font(.footnote)
                            Button("重试同步") { receiver.activate() }.font(.footnote)
                        } else if item == .recovery, display.notice != nil {
                            Button("重新检查同步") { receiver.activate() }.font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.horizontal, 5)
                    .multilineTextAlignment(.center).monospacedDigit()
                }
                .tag(item)
            }
        }
        .tabViewStyle(.verticalPage)
        .onChange(of: hasReadings) { _, visible in page = page.selection(hasReadings: visible) }
        .privacySensitive()
    }

    private func glance(_ snapshot: WatchSnapshot) -> some View {
        let color = snapshot.level?.zone.color ?? .secondary
        let primary = score("恢复分", value: snapshot.recoveryScore, color: color, prominent: true)
        let details = VStack(spacing: 8) {
            metric("睡眠", value: snapshot.sleepGlance, color: .cyan)
            metric(snapshot.thirdTitle, value: snapshot.thirdGlance, color: .mint)
        }
        return VStack(spacing: 6) {
            if typeSize >= .xLarge {
                primary
                details
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { primary; details }.fixedSize()
                    VStack(spacing: 8) { primary; details }
                }
            }
            if snapshot.level != nil {
                Text(snapshot.recoveryText).font(.footnote.bold()).foregroundStyle(color)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let reading = snapshot.partialReading {
                Text(reading).font(.footnote.bold()).foregroundStyle(.mint)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Text(snapshot.accessoryReadings?.spoken ?? reading))
            }
        }
    }

    @ViewBuilder
    private func sleep(_ snapshot: WatchSnapshot) -> some View {
        if snapshot.sleepOngoing == true {
            Label("睡眠记录中", systemImage: "moon.fill").font(.headline).foregroundStyle(.cyan)
            metric("暂计时长", value: snapshot.sleepText, color: .cyan)
            note("记录结束后再查看评分、待补时长和建议。")
        } else {
            score("睡眠分", value: snapshot.sleepScore, color: .cyan)
            metric("夜间睡眠", value: snapshot.sleepText, color: .cyan)
            note(snapshot.sleepScore == nil ? "暂无睡眠参考分，请在手机查看分期。" : "按手机上的睡眠目标估算。")
            if let debt = snapshot.sleepDebt {
                Divider()
                metric("睡眠债", value: debt.coverage, color: .cyan)
                metric("待补时长", value: debt.missing, color: .cyan)
                metric(debt.suggestionTitle, value: debt.suggestion, color: .cyan)
                note(debt.limit)
                if debt.isTrial {
                    note("至少有 \(SleepDebtLimits.minimumBedtimeNights) 晚有效记录，手机才会估算入睡时刻。")
                }
            }
            if snapshot.hasNightBands {
                Divider()
                Text("个人过往范围").font(.headline).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                if let band = snapshot.nightHRVBand {
                    metric("夜间心率变异性", value: band.label, color: .cyan)
                }
                if let band = snapshot.nightPulseBand {
                    metric("静息心率", value: band.label, color: .cyan)
                }
                note("只看记录起点落在睡眠分期内的样本。每项与此前 28 晚相比，至少需 3 晚有效记录。")
            }
        }
    }

    @ViewBuilder
    private func today(_ snapshot: WatchSnapshot) -> some View {
        metric("今日状态", value: snapshot.stateText, color: .mint)
        if let stress = snapshot.stressScore {
            Text("压力参考 \(stress) 分").font(.title3.bold())
            note("与此前 28 天的个人基线相比，今日心率变异性越低，压力参考分越高。非实时测量。")
        } else {
            note("暂无压力参考分")
        }
        if let dailyHRVText = snapshot.dailyHRVText { Text(dailyHRVText).font(.body) }
        Divider()
        Label(snapshot.steps == nil ? "暂无步数记录" : snapshot.stepsText, systemImage: "figure.walk").font(.title3.bold())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text("步数，\(snapshot.stepsText)"))
        if let activity = snapshot.activity {
            if activity.hasProgress {
                ZStack {
                    if let move = activity.move { ring(move, color: .pink) }
                    if let exercise = activity.exercise { ring(exercise, color: .green).padding(9) }
                    if let stand = activity.stand { ring(stand, color: .cyan).padding(18) }
                }
                .frame(width: 70, height: 70).padding(3).accessibilityHidden(true)
            }
            if let value = activity.moveText {
                Text(value).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            if activity.hasProgress { Text(activity.ringText).font(.body).fixedSize(horizontal: false, vertical: true) }
            if activity.hasReference { note("部分圆环采用参考目标。") }
        }
    }

    private func metric(_ title: String, value: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(color)
        }
        .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func score(_ title: String, value: Int?, color: Color, prominent: Bool = false) -> some View {
        if let value {
            if typeSize >= .xLarge {
                Text("\(title) \(value)").font(prominent ? .title.bold() : .title2.bold()).foregroundStyle(color)
                    .fixedSize(horizontal: false, vertical: true).accessibilityLabel(Text("\(title)，\(value) 分"))
            } else {
                let diameter: CGFloat = prominent ? max(76, glanceDiameter) : 68
                ZStack {
                    ring(Double(value) / 100, color: color)
                    VStack(spacing: 0) {
                        Text(title).font(prominent ? .caption : .caption2)
                        Text("\(value)").font(.system(prominent ? .title : .title2, design: .rounded, weight: .bold))
                            .foregroundStyle(color)
                    }
                }
                .frame(width: diameter, height: diameter).padding(3)
                .accessibilityElement(children: .ignore).accessibilityLabel(Text("\(title)，\(value) 分"))
            }
        } else {
            Text("暂无\(title)").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func ring(_ fraction: Double, color: Color) -> some View {
        ZStack {
            Circle().stroke(color.opacity(0.18), lineWidth: 5)
            if fraction > 0 {
                Circle().trim(from: 0, to: CGFloat(fraction))
                    .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}
#endif
