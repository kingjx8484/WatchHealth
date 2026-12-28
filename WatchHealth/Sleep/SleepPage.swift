import Foundation
import SwiftUI

@MainActor
struct SleepPage: View {
    private struct Request: Equatable {
        let report: ReportRequest?
        let day: Date
        let mode: SleepMode
    }

    @Environment(HomeModel.self) private var home
    @Environment(\.scenePhase) private var scenePhase
    @State private var mode = SleepMode.night
    @State private var selection = SleepSelection()
    @State private var boundary: (report: ReportRequest, failed: Bool)?
    @State private var loaded: (request: Request, result: QueryResult<SleepData>)?
    @State private var loadedVitals: (request: Request, value: SleepVitals)?
    @State private var scoreExpanded = false

    private var sleepAccess: SleepAccess {
        guard let manager = home.manager else { return .hidden }
        return SleepAccess(access: home.access, pendingReadIDs: manager.pendingReadIDs)
    }

    private func currentRequest(at now: Date, calendar: Calendar, scope: ReportVersions.Scope = .sleep) -> Request {
        let active = scenePhase == .active && sleepAccess == .readable
        return Request(report: home.reportRequest(active: active, at: now, calendar: calendar, scope: scope),
                       day: selection.day(at: now, calendar: calendar), mode: mode)
    }

    var body: some View {
        ScrollViewReader { proxy in
            page(proxy)
        }
    }

    @ViewBuilder
    private func page(_ proxy: ScrollViewProxy) -> some View {
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let request = currentRequest(at: now, calendar: calendar)
        let response: QueryResult<SleepData>? = loaded?.request == request ? loaded?.result : nil
        let data = response?.payload
        let stages = data?.stages
        let goal = home.goals.values.sleep
        let score = data?.score(goal: goal, calendar: calendar)
        let vitalRequest: Request? = data?.vitalNights.isEmpty == false
            ? currentRequest(at: now, calendar: calendar, scope: .vitals) : nil
        let vitals: SleepVitals? = loadedVitals?.request == vitalRequest ? loadedVitals?.value : nil
        let historyReady = boundary?.report == request.report && boundary?.failed == false
        DashboardPage(tab: .sleep) {
            SleepHeader(mode: $mode, selection: $selection, date: request.day, today: today,
                        historyReady: historyReady,
                        stages: stages, score: score, scoreCaption: SleepScore.caption(for: response, mode: mode),
                        conclusion: vitals?.conclusion) { target in
                if target == .score { scoreExpanded = true }
                withAnimation { proxy.scrollTo(target, anchor: .top) }
            }
        } content: {
            if home.needsAccessGuide || home.readings.snapshots[HealthMetric.sleep.id]?.hasReadableData == false {
                HealthAccessPanel()
            }
            if sleepAccess == .pending {
                Text("睡眠记录待授权。选择读取项目后，可查看睡眠分期、参考分和睡眠债。")
                    .font(.subheadline).foregroundStyle(HealthStyle.muted)
            } else if sleepAccess == .readable {
                if boundary?.report == request.report, boundary?.failed == true {
                    Text("暂时无法确定最早睡眠日期，请下拉重试。")
                        .font(.footnote).foregroundStyle(HealthStyle.muted)
                }
                if let stages {
                    if let note = stages.summary.boundaryNote {
                        Text(note).font(.footnote).foregroundStyle(HealthStyle.muted)
                    }
                    SleepStagesCard(stages: stages, mode: mode)
                } else {
                    emptyCard(response, day: request.day, now: now, calendar: calendar)
                }
                if mode == .night {
                    if stages?.summary.isOngoing == true {
                        Text("记录结束后再计算参考分、睡眠债和建议。")
                            .font(.subheadline).foregroundStyle(HealthStyle.muted)
                    } else if response != nil, response?.didFail != true {
                        let summary = SleepDebtSummary(debt: data?.debt(goal: goal), through: request.day,
                                                       today: today, calendar: calendar)
                        SleepDebtCard(goalMinutes: home.goals.binding(for: .sleep), summary: summary)
                    }
                    if let score {
                        SleepScoreCard(score: score, goal: goal, expanded: $scoreExpanded).id(SleepEvidence.score)
                    }
                    if let vitals {
                        SleepVitalsCard(vitals: vitals).id(SleepEvidence.vitals)
                    } else if vitalRequest != nil {
                        ProgressView("正在读取生命体征…")
                    }
                }
                PageLinkCard(route: .sleep, title: "睡眠记录", symbol: "bed.double.fill", color: HealthStyle.purple,
                             detail: "查看最近七晚、分段明细和原始记录")
            }
        }
        .foregroundStyle(HealthStyle.ink)
        .onChange(of: request.day) { scoreExpanded = false }
        .refreshable { await home.refresh() }
        .task { await home.refreshIfDayChanged() }
        .task(id: request.report) { await loadBoundary(for: request.report) }
        .task(id: request) { await loadSleep(for: request) }
        .task(id: vitalRequest) { await loadVitals(for: vitalRequest, data: data) }
    }

    private func loadBoundary(for report: ReportRequest?) async {
        guard let report, let manager = home.manager, !Task.isCancelled else { return }
        let start = await manager.firstSleepStart(at: Date())
        guard !Task.isCancelled, report == home.reportRequest(active: scenePhase == .active, scope: .sleep) else { return }
        switch start {
        case .value(let date): selection.updateHistory(firstSleepStart: date, at: report.today, calendar: report.calendar)
        case .empty: selection = SleepSelection()
        case .failed:
            boundary = (report, true)
            return
        }
        boundary = (report, false)
    }

    private func loadSleep(for request: Request) async {
        guard !Task.isCancelled else { return }
        guard let report = request.report, let manager = home.manager else {
            loaded = nil
            return
        }
        let result = await manager.sleepData(mode: request.mode, day: request.day, at: Date(), calendar: report.calendar)
        guard !Task.isCancelled, request == currentRequest(at: Date(), calendar: .current) else { return }
        loaded = (request, result)
    }

    private func loadVitals(for vitalRequest: Request?, data: SleepData?) async {
        guard let vitalRequest, let data, let manager = home.manager, !Task.isCancelled else {
            if !Task.isCancelled { loadedVitals = nil }
            return
        }
        let readings = await manager.sleepVitals(for: data.vitalNights)
        guard !Task.isCancelled, vitalRequest == currentRequest(at: Date(), calendar: .current, scope: .vitals) else { return }
        loadedVitals = (vitalRequest, readings)
    }

    private func emptyCard(_ result: QueryResult<SleepData>?, day: Date, now: Date, calendar: Calendar) -> some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 12) {
                CardHeading(title: mode.rawValue, symbol: mode == .night ? "moon.fill" : "sun.max.fill", color: HealthStyle.purple)
                switch result {
                case .none:
                    ProgressView("正在读取睡眠记录…")
                case .some(.failed):
                    Text("睡眠记录读取失败，请解锁设备后下拉重试。")
                default:
                    Text(mode.emptyMessage(hasUnstagedSleep: result?.payload?.hasUnstagedSleep == true))
                    Text(mode.windowDescription(for: day, at: now, calendar: calendar))
                    Text("如果已有记录，请在“健康”中检查读取权限。")
                }
            }
            .font(.subheadline).foregroundStyle(HealthStyle.muted)
        }
    }
}

private struct SleepHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var mode: SleepMode
    @Binding var selection: SleepSelection
    let date: Date
    let today: Date
    let historyReady: Bool
    let stages: SleepStages?
    let score: SleepScore?
    let scoreCaption: String?
    let conclusion: SleepVitals.Conclusion?
    let showEvidence: (SleepEvidence) -> Void

    private var isToday: Bool { date == today }
    private var isNight: Bool { mode == .night }
    private var lavender: Color { Color(red: 0.83, green: 0.79, blue: 1) }

    var body: some View {
        let links = SleepEvidence.links(mode: mode, hasScore: score != nil, conclusion: conclusion)
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 16) {
            layout {
                HStack(spacing: 9) {
                    Image(systemName: "moon.stars.fill").font(.title)
                        .foregroundStyle(Color(red: 1, green: 0.91, blue: 0.69))
                        .shadow(color: .white.opacity(0.5), radius: 12).accessibilityHidden(true)
                    Text("睡眠").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HeaderSwitch(selection: $mode, options: SleepMode.allCases, tint: AppTab.sleep.start) { $0.rawValue }
                    .frame(maxWidth: typeSize >= .xxLarge ? .infinity : 215)
            }
            datePicker
            layout {
                VStack(alignment: .leading, spacing: 12) {
                    let badges = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
                    badges {
                        StatusBadge(title: periodLabel, color: .white)
                        if links.contains(.vitals), let conclusion {
                            vitalsLink(conclusion)
                        }
                    }
                    .minimumScaleFactor(0.75)
                    duration
                    if !isNight, let stages, stages.sessions.count > 1 {
                        Text("共 \(stages.sessions.count) 段小憩").font(.headline).foregroundStyle(lavender)
                    } else if let stages {
                        let span = stages.span
                        HStack(spacing: 8) {
                            if stages.summary.clippedStart { Text(stages.startLabel).font(.caption) }
                            Text(MetricFormatter.clock(span.start))
                            Image(systemName: "arrow.right").font(.caption)
                            if stages.summary.clippedEnd { Text(stages.endLabel).font(.caption) }
                            Text(MetricFormatter.clock(span.end))
                        }
                        .font(.headline).monospacedDigit().foregroundStyle(lavender)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(stages.startLabel) \(MetricFormatter.clock(span.start))，\(stages.endLabel) \(MetricFormatter.clock(span.end))")
                    } else {
                        Text("入睡 —  →  醒来 —").font(.subheadline).foregroundStyle(lavender)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isNight {
                    VStack(spacing: 10) {
                        if links.contains(.score) {
                            Button { showEvidence(.score) } label: {
                                VStack(spacing: 8) {
                                    scoreDisplay
                                    if let scoreCaption {
                                        Label("查看\(scoreCaption)", systemImage: "chevron.down").font(.caption)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        } else {
                            scoreDisplay
                        }
                        if !links.contains(.score), let scoreCaption {
                            Text(scoreCaption).font(.caption).foregroundStyle(lavender)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: typeSize >= .xxLarge ? .infinity : 150)
                } else {
                    Image(systemName: "cloud.sun.fill").font(.system(size: 64))
                        .foregroundStyle(.white.opacity(0.86), Color.yellow.opacity(0.9))
                        .shadow(color: .white.opacity(0.3), radius: 18).padding(.trailing, 20).accessibilityHidden(true)
                }
            }
            .padding(.vertical, 5)
        }
    }

    private func vitalsLink(_ result: SleepVitals.Conclusion) -> some View {
        let color: Color
        switch result {
        case .stable: color = HealthStyle.mint
        case .deviation: color = Color(red: 1, green: 0.85, blue: 0.64)
        case .insufficient, .failed, .pending: color = .white
        }
        return Button { showEvidence(.vitals) } label: {
            HStack(spacing: 3) {
                StatusBadge(title: "体征" + result.rawValue, color: color)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint("查看五项体征范围")
    }

    @ViewBuilder
    private var scoreDisplay: some View {
        if typeSize.isAccessibilitySize {
            ReadingLine(value: score.map { String($0.total) } ?? "—", unit: "睡眠参考分",
                        font: .largeTitle.bold(), unitFont: .headline, unitColor: lavender)
        } else {
            scoreRing
        }
    }

    private var periodLabel: String {
        if stages == nil { return isNight ? "实际睡眠" : "小憩时长" }
        if isNight { return isToday ? "昨夜睡眠" : "当夜睡眠" }
        return isToday ? "今日小憩" : "当日小憩"
    }

    private var datePicker: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            HStack(spacing: 0) {
                pageButton(.previous)
                Text(date.formatted(.dateTime.year().month().day().weekday().locale(Locale(identifier: "zh_CN"))))
                    .font(.subheadline.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.68)
                pageButton(.next)
            }
            if typeSize < .xxLarge { Spacer(minLength: 0) }
            if !isToday {
                Button(isNight ? "回到昨夜" : "回到今天") { selection.returnToToday() }
                    .font(.caption.bold()).minimumScaleFactor(0.75)
                    .padding(.horizontal, 10).padding(.vertical, 7).background(.white.opacity(0.16), in: Capsule())
            }
        }
        .buttonStyle(.plain).padding(.leading, -10)
    }

    private func pageButton(_ direction: SleepSelection.Direction) -> some View {
        let enabled = (direction == .next || historyReady) && selection.canMove(direction, at: today, calendar: .current)
        return Button {
            selection.move(direction, at: Date(), calendar: .current)
        } label: {
            Image(systemName: direction == .previous ? "chevron.left" : "chevron.right")
                .font(.subheadline.bold()).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.32)
        .accessibilityLabel(direction == .previous ? (isNight ? "上一夜" : "前一天") : (isNight ? "下一夜" : "后一天"))
    }

    private var duration: some View {
        let seconds = stages?.summary.asleepDuration
        let label = seconds.map { MetricFormatter.duration($0) } ?? "—"
        return Group {
            if typeSize.isAccessibilitySize {
                Text(label).font(.largeTitle.bold())
            } else if let seconds, let minutes = MetricFormatter.wholeMinutes(seconds), minutes > 0 {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if minutes >= 60 {
                            Text("\(minutes / 60)")
                            Text("小时").font(.callout.bold())
                        }
                        Text("\(minutes % 60)")
                        Text("分").font(.callout.bold())
                    }
                    .fixedSize()
                    Text(label).font(.system(.title, design: .rounded, weight: .bold))
                }
            } else {
                Text(label).font(.largeTitle.bold())
            }
        }
        .font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
        .minimumScaleFactor(0.55)
        .accessibilityElement(children: .ignore).accessibilityLabel("实际睡眠，\(label)")
    }

    private var scoreRing: some View {
        ZStack {
            ProgressRing(fraction: score.map { Double($0.total) / 100 }, color: lavender, width: 11,
                         track: .white.opacity(0.16), endColor: HealthStyle.mint)
            Circle().stroke(.white.opacity(0.38), style: StrokeStyle(lineWidth: 2, dash: [1, 6])).padding(17)
            VStack(spacing: 1) {
                Text(score.map { String($0.total) } ?? "—").font(.system(size: 38, weight: .bold, design: .rounded))
                Text("睡眠参考分").font(.caption.bold()).foregroundStyle(lavender)
            }
            .lineLimit(1).minimumScaleFactor(0.65).padding(.horizontal, 20)
        }
        .aspectRatio(1, contentMode: .fit).frame(minWidth: 112, idealWidth: 132, maxWidth: 144)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(score.map { "睡眠参考分，\($0.total) 分" } ?? "睡眠参考分，暂未评分")
    }
}
