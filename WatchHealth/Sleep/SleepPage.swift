import Foundation
import SwiftUI

@MainActor
struct SleepPage: View {
    private enum Anchor: Hashable { case overview }

    @Environment(HomeModel.self) private var home
    @Environment(\.scenePhase) private var scenePhase
    @State private var mode = SleepMode.night
    @State private var selection = SleepSelection()
    @State private var boundary: (report: ReportRequest, failed: Bool)?
    @State private var loaded: (request: SleepRequest, result: QueryResult<SleepData>, readAt: Date)?
    @State private var loadedVitals: (request: SleepRequest, value: SleepVitals)?
    @State private var scoreExpanded = false
    @State private var showWeekShares = false
    @State private var choosingDate = false
    @State private var comparing = false
    @AccessibilityFocusState private var dateFocused: Bool

    private var sleepAccess: SleepAccess {
        guard let manager = home.manager else { return .hidden }
        return SleepAccess(access: home.access, pendingReadIDs: manager.pendingReadIDs)
    }

    private func currentRequest(at now: Date, calendar: Calendar, scope: ReportVersions.Scope = .sleep) -> SleepRequest {
        let active = scenePhase == .active && sleepAccess == .readable
        return SleepRequest(report: home.reportRequest(active: active, at: now, calendar: calendar, scope: scope),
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
        let current = loaded?.request == request ? loaded : nil
        let response = current?.result
        let readAt = current?.readAt ?? now
        let data = response?.payload
        let stages = data?.stages
        let goal = home.goals.values.sleep
        let score = data?.score(goal: goal, calendar: calendar)
        let vitalRequest: SleepRequest? = data?.vitalNights.isEmpty == false
            ? currentRequest(at: now, calendar: calendar, scope: .vitals) : nil
        let vitals: SleepVitals? = loadedVitals?.request == vitalRequest ? loadedVitals?.value : nil
        let historyReady = boundary?.report == request.report && boundary?.failed == false
        let dateRange = selection.pickerRange(historyReady: historyReady, at: now, calendar: calendar)
        let empty = SleepEmptyState(result: response, mode: mode, day: request.day, at: readAt, calendar: calendar)
        DashboardPage(tab: .sleep) {
            SleepHeader(mode: $mode, selection: $selection, date: request.day, today: today,
                        historyReady: historyReady, canChooseDate: dateRange != nil, choosingDate: $choosingDate,
                        dateFocus: $dateFocused, stages: stages, score: score,
                        scoreCaption: SleepScore.caption(for: response, mode: mode), conclusion: vitals?.conclusion) { target in
                if target == .score { scoreExpanded = true }
                withAnimation { proxy.scrollTo(target, anchor: .top) }
            }
            .id(Anchor.overview)
        } content: {
            if (sleepAccess != .readable || (stages == nil && empty.suggestsAccessCheck)) &&
                (home.needsAccessGuide || home.readings.snapshots[HealthMetric.sleep.id]?.isEmpty == true) {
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
                    SleepStagesCard(stages: stages, mode: mode).id(stages.summary.endDate)
                } else {
                    emptyCard(empty, day: request.day, now: readAt, calendar: calendar)
                }
                if mode == .night {
                    if dateRange != nil, response != nil {
                        Button { comparing = true } label: {
                            Label("两晚对比", systemImage: "calendar.badge.clock").font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }.buttonStyle(.bordered)
                    }
                    if stages?.summary.isOngoing == true {
                        Text("记录结束后再计算参考分、睡眠债和建议。")
                            .font(.subheadline).foregroundStyle(HealthStyle.muted)
                    } else if response != nil, response?.didFail != true {
                        let debt = data?.debt(goal: goal)
                        let summary = SleepDebtSummary(debt: debt, through: request.day, today: today, calendar: calendar)
                        let bedtime = BedtimeSuggestion(debt: debt, through: request.day, at: now,
                                                        wakeGoal: home.goals.wake, calendar: calendar,
                                                        tonightOngoing: data?.tonightOngoing ?? .empty)
                        SleepDebtCard(summary: summary, bedtime: bedtime, night: (day: request.day, data: data))
                    }
                    if let score {
                        SleepScoreCard(score: score, goal: goal, expanded: $scoreExpanded).id(SleepEvidence.score)
                    }
                    if let vitals {
                        SleepVitalsCard(vitals: vitals).id(SleepEvidence.vitals)
                    } else if vitalRequest != nil {
                        ProgressView("正在读取生命体征…")
                    }
                    if let data, let week = SleepWeek(data: data, through: request.day, calendar: calendar) {
                        SleepWeekCard(showShares: $showWeekShares, week: week, range: dateRange) { chosen in
                            guard selectDay(chosen, for: request) else { return }
                            proxy.scrollTo(Anchor.overview, anchor: .top)
                            dateFocused = true
                        }
                    }
                }
                PageLinkCard(route: .sleep, title: "睡眠记录", symbol: "bed.double.fill", color: HealthStyle.purple,
                             detail: "查看最近七晚、分段明细和原始记录")
            }
        }
        .foregroundStyle(HealthStyle.ink)
        .sheet(isPresented: $choosingDate) {
            if let dateRange {
                SleepDateSheet(day: request.day, range: dateRange, mode: mode) { chosen in
                    _ = selectDay(chosen, for: request)
                }
            }
        }
        .sheet(isPresented: $comparing) {
            if let report = request.report, let response, let dateRange, request.mode == .night {
                SleepComparisonView(selectedDay: request.day, selected: response, range: dateRange, report: report,
                                    vitals: vitals)
            }
        }
        .onChange(of: request) {
            choosingDate = false
            comparing = false
        }
        .onChange(of: request.day) { scoreExpanded = false }
        .refreshable { await home.refresh() }
        .task { await home.refreshIfDayChanged() }
        .task(id: request.report) { await loadBoundary(for: request.report) }
        .task(id: request) { await loadSleep(for: request) }
        .task(id: vitalRequest) { await loadVitals(for: vitalRequest, data: data) }
    }

    private func selectDay(_ chosen: Date, for request: SleepRequest) -> Bool {
        let now = Date()
        let calendar = Calendar.current
        let ready = boundary?.report == request.report && boundary?.failed == false
        guard request.report != nil, request == currentRequest(at: now, calendar: calendar),
              let range = selection.pickerRange(historyReady: ready, at: now, calendar: calendar),
              range.contains(calendar.startOfDay(for: chosen)) else { return false }
        selection.select(chosen, at: now, calendar: calendar)
        return true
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

    private func loadSleep(for request: SleepRequest) async {
        guard !Task.isCancelled else { return }
        guard let report = request.report, let manager = home.manager else {
            loaded = nil
            return
        }
        let readAt = Date()
        let result = await manager.sleepData(mode: request.mode, day: request.day, at: readAt, calendar: report.calendar)
        guard request.accepts(current: currentRequest(at: Date(), calendar: .current), cancelled: Task.isCancelled) else { return }
        loaded = (request, result, readAt)
    }

    private func loadVitals(for vitalRequest: SleepRequest?, data: SleepData?) async {
        guard let vitalRequest, let data, let manager = home.manager, !Task.isCancelled else {
            if !Task.isCancelled { loadedVitals = nil }
            return
        }
        let readings = await manager.sleepVitals(for: data.vitalNights)
        let current = currentRequest(at: Date(), calendar: .current, scope: .vitals)
        guard vitalRequest.accepts(current: current, cancelled: Task.isCancelled) else { return }
        loadedVitals = (vitalRequest, readings)
    }

    private func emptyCard(_ state: SleepEmptyState, day: Date, now: Date, calendar: Calendar) -> some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                CardHeading(title: mode.rawValue, symbol: mode == .night ? "moon.fill" : "sun.max.fill", color: HealthStyle.purple)
                if state == .loading {
                    ProgressView(state.message(mode: mode))
                } else {
                    Text(state.message(mode: mode))
                }
                if state != .loading && state != .failed && state != .beforeNap {
                    Text(mode.windowDescription(for: day, at: now, calendar: calendar))
                }
                if state.suggestsAccessCheck {
                    Text("如果已有记录，请在“健康”中检查读取权限。")
                }
            }
            .font(.body).foregroundStyle(HealthStyle.muted)
        }
    }
}

struct SleepDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Date
    let range: ClosedRange<Date>
    let mode: SleepMode
    let excludedDay: Date?
    let confirm: (Date) -> Void

    init(day: Date, range: ClosedRange<Date>, mode: SleepMode, excludedDay: Date? = nil, confirm: @escaping (Date) -> Void) {
        _draft = State(initialValue: day)
        self.range = range
        self.mode = mode
        self.excludedDay = excludedDay
        self.confirm = confirm
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("选择日期", selection: $draft, in: range, displayedComponents: .date)
                    .datePickerStyle(.graphical).environment(\.locale, Locale(identifier: "zh_CN"))
                if excludedDay != nil { Text("请选择与所选晚不同的起床日。").font(.footnote) }
                Text("夜间按本地起床日统计，小憩按当天统计。可选范围内不一定每天都有记录。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle(excludedDay != nil ? "选择对照晚" : (mode == .night ? "选择起床日" : "选择小憩日期"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") {
                        confirm(draft)
                        dismiss()
                    }
                    .disabled(excludedDay.map { Calendar.current.isDate($0, inSameDayAs: draft) } ?? false)
                }
            }
        }
    }
}

private struct SleepHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var durationSize: CGFloat = 46
    @ScaledMetric(relativeTo: .largeTitle) private var scoreSize: CGFloat = 40
    @Binding var mode: SleepMode
    @Binding var selection: SleepSelection
    let date: Date
    let today: Date
    let historyReady: Bool
    let canChooseDate: Bool
    @Binding var choosingDate: Bool
    let dateFocus: AccessibilityFocusState<Bool>.Binding
    let stages: SleepStages?
    let score: SleepScore?
    let scoreCaption: String?
    let conclusion: SleepVitals.Conclusion?
    let showEvidence: (SleepEvidence) -> Void

    private var isToday: Bool { date == today }
    private var isNight: Bool { mode == .night }
    private var stacked: Bool { DashboardLayout(typeSize: typeSize).stacked }
    private var lavender: Color { Color(red: 0.83, green: 0.79, blue: 1) }

    var body: some View {
        let links = SleepEvidence.links(mode: mode, hasScore: score != nil, conclusion: conclusion)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 20) {
            layout {
                HStack(spacing: 9) {
                    Image(systemName: "moon.stars.fill").font(.title)
                        .foregroundStyle(Color(red: 1, green: 0.91, blue: 0.69))
                        .shadow(color: .white.opacity(0.5), radius: 12).accessibilityHidden(true)
                    Text("睡眠").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HeaderSwitch(selection: $mode, options: SleepMode.allCases, tint: AppTab.sleep.start) { $0.rawValue }
                    .frame(maxWidth: stacked ? .infinity : 215)
            }
            datePicker
            layout {
                VStack(alignment: .leading, spacing: 12) {
                    if links.contains(.vitals), let conclusion {
                        CardRow {
                            StatusBadge(title: periodLabel, color: .white)
                        } trailing: {
                            vitalsLink(conclusion)
                        }
                    } else {
                        StatusBadge(title: periodLabel, color: .white)
                    }
                    duration
                    if !isNight, let stages, stages.sessions.count > 1 {
                        Text("共 \(stages.sessions.count) 段小憩").font(.headline).foregroundStyle(lavender)
                    } else if let stages {
                        let times = SleepStages.clocks(in: stages.span, calendar: .current)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                if stages.summary.clippedStart { Text(stages.startLabel).font(.footnote) }
                                Text(times.start)
                                Image(systemName: "arrow.right").font(.footnote)
                                if stages.summary.clippedEnd || stages.summary.isOngoing { Text(stages.endLabel).font(.footnote) }
                                Text(times.end)
                            }
                            .fixedSize()
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(stages.startLabel) \(times.start)")
                                Text("\(stages.endLabel) \(times.end)")
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.headline).monospacedDigit().foregroundStyle(lavender)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(stages.startLabel) \(times.start)，\(stages.endLabel) \(times.end)")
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
                                        Label("查看\(scoreCaption)", systemImage: "chevron.down").font(.footnote)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        } else {
                            scoreDisplay
                        }
                        if !links.contains(.score), let scoreCaption {
                            Text(scoreCaption).font(.footnote).foregroundStyle(lavender)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: stacked ? .infinity : 150)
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
                Image(systemName: "chevron.down").font(.footnote).accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint("查看五项体征范围")
    }

    private var scoreDisplay: some View {
        Group {
            if stacked {
                ReadingLine(value: score.map { String($0.total) } ?? "—", unit: "睡眠参考分",
                            font: .system(size: scoreSize, weight: .bold, design: .rounded), unitFont: .headline, unitColor: lavender)
            } else {
                scoreRing
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MetricFormatter.scoreLabel("睡眠参考分", score: score?.total))
    }

    private var periodLabel: String {
        if stages == nil { return isNight ? "实际睡眠" : "小憩时长" }
        if isNight { return isToday ? "昨夜睡眠" : "当夜睡眠" }
        return isToday ? "今日小憩" : "当日小憩"
    }

    private var datePicker: some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            if typeSize.isAccessibilitySize {
                dateButton
                HStack(spacing: 24) {
                    pageButton(.previous)
                    pageButton(.next)
                }
            } else {
                HStack(spacing: 0) {
                    pageButton(.previous)
                    dateButton
                    pageButton(.next)
                }
            }
            if !stacked { Spacer(minLength: 0) }
            if !isToday {
                Button(isNight ? "回到昨夜" : "回到今天") { selection.returnToToday() }
                    .font(.footnote.bold()).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 7).background(.white.opacity(0.16), in: Capsule())
            }
        }
        .buttonStyle(.plain).padding(.leading, typeSize.isAccessibilitySize ? 0 : -10)
    }

    private var dateButton: some View {
        Button { choosingDate = true } label: {
            HStack(spacing: 4) {
                Text(date.formatted(.dateTime.year().month().day().weekday().locale(Locale(identifier: "zh_CN"))))
                if canChooseDate { Image(systemName: "calendar").accessibilityHidden(true) }
            }
            .font(.headline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(!canChooseDate)
        .accessibilityFocused(dateFocus)
        .accessibilityHint(canChooseDate ? "选择睡眠日期" : "")
    }

    private func pageButton(_ direction: SleepSelection.Direction) -> some View {
        let enabled = historyReady && selection.canMove(direction, at: today, calendar: .current)
        return Button {
            selection.move(direction, at: Date(), calendar: .current)
        } label: {
            Image(systemName: direction == .previous ? "chevron.left" : "chevron.right")
                .font(.headline).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.32)
        .accessibilityLabel(direction == .previous ? (isNight ? "上一夜" : "前一天") : (isNight ? "下一夜" : "后一天"))
    }

    private var duration: some View {
        let seconds = stages?.summary.asleepDuration
        let label = seconds.map { MetricFormatter.duration($0) } ?? "—"
        return Group {
            if typeSize.isAccessibilitySize {
                Text(label)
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
                    Text(label).font(.system(.largeTitle, design: .rounded, weight: .bold))
                }
            } else {
                Text(label).font(.largeTitle.bold())
            }
        }
        .font(.system(size: durationSize, weight: .bold, design: .rounded)).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore).accessibilityLabel(isNight ? "实际睡眠，\(label)" : "小憩时长，\(label)")
    }

    private var scoreRing: some View {
        ZStack {
            ProgressRing(fraction: score.map { Double($0.total) / 100 }, color: lavender, width: 11,
                         track: .white.opacity(0.16), endColor: HealthStyle.mint)
            Circle().stroke(.white.opacity(0.38), style: StrokeStyle(lineWidth: 2, dash: [1, 6])).padding(17)
            VStack(spacing: 1) {
                Text(score.map { String($0.total) } ?? "—").font(.system(size: scoreSize, weight: .bold, design: .rounded))
                Text("睡眠参考分").font(.footnote.bold()).foregroundStyle(lavender)
            }
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16)
        }
        .aspectRatio(1, contentMode: .fit).frame(minWidth: 124, idealWidth: 140, maxWidth: 150)
    }
}
