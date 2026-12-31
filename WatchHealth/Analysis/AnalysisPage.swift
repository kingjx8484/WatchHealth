import Charts
import Foundation
import SwiftUI

extension AnalysisMetric {
    var color: Color {
        switch self {
        case .stress: return HealthStyle.purple
        case .variability: return HealthStyle.aqua
        case .resting: return HealthStyle.rose
        case .sleep: return HealthStyle.blue
        case .exercise: return HealthStyle.green
        case .daylight: return HealthStyle.amber
        }
    }

    var symbol: String {
        switch self {
        case .stress: return "waveform"
        case .variability: return "waveform.path.ecg"
        case .resting: return "heart.fill"
        case .sleep: return "moon.stars.fill"
        case .exercise: return "figure.run"
        case .daylight: return "sun.max.fill"
        }
    }
}

@MainActor
struct AnalysisPage: View {
    private enum Anchor { case trend }

    @Environment(HomeModel.self) private var home
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selection = AnalysisSelection()
    @State private var favorites = AnalysisFavorites.load()
    @State private var loaded: (request: ReportRequest, history: AnalysisHistory)?
    @State private var showingWeeklyReport = false
    private var period: TrendPeriod { selection.period }
    private var metric: AnalysisMetric { selection.metric }

    var body: some View {
        let now = Date()
        let request = home.reportRequest(active: scenePhase == .active, at: now, scope: .analysis)
        let history = loaded?.request == request ? loaded?.history : nil
        let trend = AnalysisTrend(selection: selection, history: history, access: home.access,
                                  needsAccessGuide: home.needsAccessGuide, at: now, calendar: .current)
        ScrollViewReader { proxy in
            DashboardPage(tab: .analysis) {
                AnalysisHeader(period: $selection.period, days: trend.days)
            } content: {
                if trend.showsAccessGuide { HealthAccessPanel() }
                AnalysisTrendCard(metric: $selection.metric, comparisonMetric: $selection.comparisonMetric,
                                  dismissedNoticeDay: $selection.dismissedNoticeDay, favorites: $favorites, trend: trend,
                                  readings: trend.readings(goals: home.goals.values)).id(Anchor.trend)
                if let history = trend.visibleHistory {
                    AnalysisInsightsCard(history: history, period: period, goal: home.goals.values.sleep)
                    if period == .week {
                        Button { showingWeeklyReport = true } label: {
                            Label("制作近 7 天分享图", systemImage: "square.and.arrow.up").font(.headline)
                                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!AnalysisMetric.allCases.contains { WeeklyReport.row(for: $0, history: history) != nil })
                    }
                }
                DisclosureGroup(isExpanded: $selection.gridExpanded) {
                    if selection.gridExpanded { metricGrid(trend.visibleHistory, proxy: proxy) }
                } label: {
                    Text(AnalysisSelection.gridTitle)
                        .font(.title3.bold()).fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                }
                moreAnalysis
            }
        }
        .foregroundStyle(HealthStyle.ink)
        .sheet(isPresented: $showingWeeklyReport) {
            if let request, let history {
                WeeklyReportSheet(history: history, request: request)
            }
        }
        .onChange(of: request) { showingWeeklyReport = false }
        .refreshable { [home] in await home.refresh() }
        .task { [home] in await home.refreshIfDayChanged() }
        .task(id: request) { await loadHistory(for: request) }
    }

    @ViewBuilder
    private var moreAnalysis: some View {
        if home.access == .requested, home.manager != nil {
            Text("更多分析").font(.title.bold()).padding(.top, 4).accessibilityAddTraits(.isHeader)
            PageLinkCard(route: DashboardRoute(metric: .ecg), title: "心电图", symbol: HealthMetric.ecg.symbol,
                         color: HealthStyle.rose, detail: "查看记录、分类与波形")
            ForEach(MetricGroup.allCases, id: \.self) { group in
                PageLinkCard(route: .group(group), title: group.rawValue, symbol: group.symbol,
                             color: HealthStyle.blue, detail: "查看最新采样和近 30 天趋势")
            }
        }
    }

    private func loadHistory(for request: ReportRequest?) async {
        guard !Task.isCancelled else { return }
        guard let request, let manager = home.manager else {
            loaded = nil
            return
        }
        let result = await manager.analysisHistory(at: Date(), calendar: request.calendar)
        guard !Task.isCancelled, request == home.reportRequest(active: scenePhase == .active, scope: .analysis) else { return }
        loaded = (request, result)
    }

    private func metricGrid(_ history: AnalysisHistory?, proxy: ScrollViewProxy) -> some View {
        LazyVGrid(columns: DashboardLayout(typeSize: typeSize).metricColumns, spacing: 14) {
            ForEach(favorites.orderedMetrics(), id: \.self) { option in
                let reading = AnalysisGridReading(metric: option, period: period, history: history, access: home.access)
                HealthCard(inset: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        metricButton(option, reading: reading, proxy: proxy)
                        Divider()
                        AnalysisFavoriteButton(metric: option, favorites: $favorites)
                            .buttonStyle(.plain).foregroundStyle(option.color)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(metric == option ? option.color : .clear, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func metricButton(_ option: AnalysisMetric, reading: AnalysisGridReading, proxy: ScrollViewProxy) -> some View {
        let selected = metric == option
        return Button {
            selection.selectFromGrid(option)
            withAnimation { proxy.scrollTo(Anchor.trend, anchor: .top) }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    IconBadge(symbol: option.symbol, color: option.color, size: 40)
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(option.color)
                            .font(.title3).accessibilityHidden(true)
                    }
                }
                Text(option.rawValue).font(.title3.bold())
                if reading.unit.isEmpty {
                    Text(reading.value).font(.headline).foregroundStyle(HealthStyle.muted)
                } else {
                    ReadingLine(value: reading.value, unit: reading.unit)
                    if let note = reading.note { Text(note).font(.footnote).foregroundStyle(HealthStyle.muted) }
                }
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(option.rawValue).accessibilityValue(reading.accessibilityValue)
    }
}

private struct AnalysisFavoriteButton: View {
    let metric: AnalysisMetric
    @Binding var favorites: AnalysisFavorites
    var inMenu = false

    var body: some View {
        let saved = favorites.contains(metric)
        let action = saved ? "取消收藏" : "收藏"
        let symbol = saved ? "star.fill" : "star"
        Button {
            favorites = AnalysisFavorites.update(metric, favorite: !saved)
        } label: {
            if inMenu {
                Label(saved ? "取消收藏" : "收藏当前项", systemImage: symbol)
            } else {
                Label(saved ? "已收藏" : "收藏", systemImage: symbol)
                    .font(.headline).multilineTextAlignment(.leading).lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
        .accessibilityLabel(Text("\(action)\(metric.rawValue)"))
        .accessibilityHint(Text(saved ? "恢复原有排序" : "按收藏先后置顶"))
    }
}

private struct AnalysisHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var period: TrendPeriod
    let days: [Date]

    private var dateLabel: String {
        guard let start = days.first, let end = days.last else { return "—" }
        let style = Date.FormatStyle().month().day().locale(Locale(identifier: "zh_CN"))
        return "\(start.formatted(style)) 至 \(end.formatted(style))"
    }

    var body: some View {
        let stacked = DashboardLayout(typeSize: typeSize).stacked
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 18) {
            layout {
                Text("分析").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if !stacked { Spacer(minLength: 0) }
                HeaderSwitch(selection: $period, options: TrendPeriod.allCases, tint: AppTab.analysis.start) {
                    "近 \($0.rawValue) 天"
                }
                .frame(maxWidth: stacked ? .infinity : 190)
            }
            Text(dateLabel).font(.body.weight(.medium)).monospacedDigit().foregroundStyle(.white)
        }
    }
}

private struct AnalysisTrendCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var metric: AnalysisMetric
    @Binding var comparisonMetric: AnalysisMetric?
    @Binding var dismissedNoticeDay: Date?
    @Binding var favorites: AnalysisFavorites
    let trend: AnalysisTrend
    let readings: TrendReadings
    @State private var selectedDay: Date?
    private var series: AnalysisSeries { trend.series }
    private var stacked: Bool { DashboardLayout(typeSize: typeSize).stacked }

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 20) {
                CardRow {
                    Menu {
                        Picker("选择指标", selection: $metric) {
                            ForEach(favorites.orderedMetrics(), id: \.self) { option in
                                metricLabel(option).tag(option)
                            }
                        }
                        Divider()
                        AnalysisFavoriteButton(metric: metric, favorites: $favorites, inMenu: true)
                    } label: {
                        HStack(spacing: 6) {
                            CardHeading(title: metric.rawValue, symbol: metric.symbol, color: metric.color, font: .title2.bold())
                            Image(systemName: "chevron.down").font(.subheadline.bold()).accessibilityHidden(true)
                        }
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                    }
                    .accessibilityLabel("选择指标，当前为\(metric.rawValue)")
                } trailing: {
                    if trend.visibleHistory != nil { comparisonMenu }
                }
                if let overlay = trend.overlay {
                    AnalysisOverlayView(overlay: overlay, axisDays: series.axisDays, readings: readings, selectedDay: $selectedDay)
                } else if let message = trend.message {
                    VStack(spacing: 12) {
                        if trend.isLoading {
                            ProgressView(message)
                        } else {
                            Image(systemName: "chart.line.uptrend.xyaxis").font(.largeTitle).accessibilityHidden(true)
                            Text(message).font(.body).multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 138).foregroundStyle(HealthStyle.muted)
                    if trend.showsEmptyExerciseList {
                        TrendReadingList(readings: readings, selection: $selectedDay)
                    }
                } else if let median = series.median, let first = trend.days.first, let last = trend.days.last, first < last {
                    VStack(alignment: .leading, spacing: 8) {
                        CardRow {
                            Text("本期中位数").font(.headline).foregroundStyle(HealthStyle.muted)
                        } trailing: {
                            if let recorded = trend.recordedLabel {
                                StatusBadge(title: recorded, color: metric.color)
                            }
                        }
                        ReadingLine(value: MetricFormatter.trendNumber(median), unit: metric.unit)
                        if let note = series.provisionalNote { Text(note).font(.body).foregroundStyle(HealthStyle.muted) }
                        if let range = trend.rangeLabel {
                            Text(range).font(.body).monospacedDigit().foregroundStyle(HealthStyle.muted)
                        }
                    }
                    if let summary = trend.noticeSummary { noticeView(summary) }
                    chart(median: median, domain: first...last)
                        .trendSelection($selectedDay, readings: readings, placement: .point).id(metric)
                    Text("横虚线：本期中位数 · 竖虚线：选中日期").font(.footnote).foregroundStyle(HealthStyle.muted)
                    TrendReadingList(readings: readings, selection: $selectedDay)
                }
                if trend.overlay == nil {
                    if let completeness = trend.completeness {
                        Divider()
                        completenessView(completeness)
                    }
                    rules
                }
            }
        }
        .onChange(of: metric) { selectedDay = nil }
        .onChange(of: comparisonMetric) { selectedDay = nil }
        .onChange(of: trend.days) { selectedDay = nil }
    }

    private func metricLabel(_ option: AnalysisMetric) -> some View {
        let saved = favorites.contains(option)
        return Label(option.rawValue, systemImage: saved ? "star.fill" : option.symbol)
            .accessibilityLabel(Text(saved ? "\(option.rawValue)，已收藏" : option.rawValue))
    }

    private var comparisonMenu: some View {
        Menu {
            Picker("对比指标", selection: $comparisonMetric) {
                Text("关闭对比").tag(Optional<AnalysisMetric>.none)
                ForEach(favorites.orderedMetrics(excluding: metric), id: \.self) { option in
                    metricLabel(option).tag(Optional(option))
                }
            }
        } label: {
            Label(comparisonMetric.map { "对比：\($0.rawValue)" } ?? "添加对比",
                  systemImage: comparisonMetric == nil ? "plus.circle" : "chevron.down.circle")
                .font(.headline).multilineTextAlignment(.leading).lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true).frame(minHeight: 48)
        }
        .accessibilityLabel("选择对比指标")
        .accessibilityValue(comparisonMetric?.rawValue ?? "未开启")
    }

    private func noticeView(_ summary: String) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            Text(summary).font(.headline).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button { dismissedNoticeDay = trend.notice?.day } label: {
                Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("关闭本次趋势提示")
        }
        .padding(14).background(metric.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private func completenessView(_ completeness: AnalysisCompleteness) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("数据完整度 · 近 \(completeness.totalDays) 天").font(.headline)
            if case .days(let valid, let missing) = completeness.coverage {
                let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 16))
                layout {
                    dayCount("有效", count: valid)
                    dayCount("缺失", count: missing)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(completeness.summary)
            } else {
                Text(completeness.summary).font(.body)
            }
            if let status = completeness.status {
                Text(status).font(.subheadline).foregroundStyle(HealthStyle.muted)
            }
        }
        .monospacedDigit().accessibilityElement(children: .combine)
    }

    private func dayCount(_ title: String, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(HealthStyle.muted)
            ReadingLine(value: String(count), unit: "天")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rules: some View {
        DisclosureGroup("统计口径与提示规则") {
            VStack(alignment: .leading, spacing: 10) {
                if let reason = trend.noticeReason { Text(reason).fontWeight(.medium) }
                Text(trend.noticeRule)
                Text(metric.explanation)
                if let completeness = trend.completeness, case .days = completeness.coverage {
                    Text("今天统计至读取时。中位数和范围只用有效日，缺失不补零。")
                    if metric == .stress {
                        Text("基线不足、无法计算压力分的日期也计为缺失。")
                    } else if metric == .sleep {
                        Text("按起床日计，睡眠债另按近 \(SleepDebt.windowNights) 晚计算。")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.footnote).foregroundStyle(HealthStyle.muted).padding(.top, 10)
        }
        .font(.body.weight(.medium))
    }

    private func chart(median: Double, domain: ClosedRange<Date>) -> some View {
        Chart {
            RuleMark(y: .value("中位数", median))
                .lineStyle(StrokeStyle(lineWidth: 1.3, dash: [5, 4])).foregroundStyle(metric.color.opacity(0.65))
            ForEach(series.points) { point in marks(for: point) }
            if let row = readings.selection(selectedDay) {
                RuleMark(x: .value("选中日期", row.day))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(HealthStyle.muted)
                    .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: domain, range: .plotDimension(startPadding: 12, endPadding: 12))
        .chartYScale(domain: series.verticalDomain, range: .plotDimension(startPadding: 5, endPadding: 5))
        .chartXAxis {
            AxisMarks(values: stacked ? [domain.lowerBound, domain.upperBound] : series.axisDays) { _ in
                AxisValueLabel(format: Date.FormatStyle().month(.defaultDigits).day())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(HealthStyle.track)
                AxisValueLabel()
            }
        }
        .chartLegend(.hidden).frame(height: typeSize.isAccessibilitySize ? 300 : 220)
        .accessibilityLabel("\(metric.rawValue)趋势，近 \(trend.days.count) 天，单位\(metric.unit)")
    }

    @ChartContentBuilder
    private func marks(for point: MetricTrend.Point) -> some ChartContent {
        let day = PlottableValue<Date>.value("日期", point.day)
        let reading = PlottableValue<Double>.value(metric.rawValue, point.value)
        let segment = PlottableValue<Int>.value("连续记录", point.series)
        let symbolArea: CGFloat = series.dailyValues.count == TrendPeriod.week.rawValue ? 45 : 24
        AreaMark(x: day, yStart: .value("下界", series.verticalDomain.lowerBound), yEnd: reading, series: segment)
            .foregroundStyle(LinearGradient(colors: [metric.color.opacity(0.3), metric.color.opacity(0.015)],
                                            startPoint: .top, endPoint: .bottom))
            .accessibilityHidden(true)
        LineMark(x: day, y: reading, series: segment)
            .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            .foregroundStyle(metric.color)
        PointMark(x: day, y: reading)
            .symbolSize(symbolArea).foregroundStyle(metric.color)
            .accessibilityHidden(true)
    }
}

private struct AnalysisInsightsCard: View {
    let history: AnalysisHistory
    let period: TrendPeriod
    let goal: SleepGoal

    var body: some View {
        let insights = AnalysisInsights(history: history, period: period, goal: goal)
        HealthCard {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 18) {
                    if let message = insights.emptyMessage { Text(message).font(.body) }
                    ForEach(insights.highlights) { item in
                        highlight(item)
                    }
                    if let debt = insights.debt {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("近 \(SleepDebt.windowNights) 晚有 \(debt.recordedNights) 晚记录").font(.headline)
                            Text("待补 \(debt.missingLabel)").font(.largeTitle.bold()).monospacedDigit()
                            Text("每晚目标 \(MetricFormatter.duration(goal.seconds))，只累计有记录夜晚的不足时长。")
                                .font(.subheadline).foregroundStyle(HealthStyle.muted)
                        }
                        .accessibilityElement(children: .combine)
                    } else if history.sleepOngoing {
                        Text("本次睡眠结束后再计算睡眠债。")
                            .font(.subheadline).foregroundStyle(HealthStyle.muted)
                    }
                    if !insights.failed.isEmpty {
                        Text("\(insights.failed.map(\.rawValue).joined(separator: "、"))读取失败，未计入。请下拉重试。")
                            .font(.subheadline).foregroundStyle(HealthStyle.muted)
                    }
                    if !insights.pending.isEmpty {
                        Text("\(insights.pending.map(\.rawValue).joined(separator: "、"))所需的记录待授权，未计入。")
                            .font(.subheadline).foregroundStyle(HealthStyle.muted)
                    }
                    DisclosureGroup("洞察如何排序") {
                        Text("每项至少 \(AnalysisComparison.minimumDays) 天有效。取最新有效日与本期中位数的差值绝对值，除以中位数，列出变化最大的两项。缺失日不计，中位数为零不排名。今天统计至读取时。")
                            .font(.footnote).foregroundStyle(HealthStyle.muted).padding(.top, 8)
                    }
                    .font(.body.weight(.medium))
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 16)
            } label: {
                CardHeading(title: "本期洞察 · 近 \(period.rawValue) 天", symbol: "chart.bar.xaxis", color: HealthStyle.teal,
                            font: .title2.bold())
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
            }
        }
    }

    private func highlight(_ item: AnalysisComparison) -> some View {
        let style = Date.FormatStyle().month().day().locale(Locale(identifier: "zh_CN"))
        return VStack(alignment: .leading, spacing: 8) {
            Label(item.metric.rawValue, systemImage: item.metric.symbol)
                .font(.title3.bold()).foregroundStyle(item.metric.color)
            Text("\(item.day.formatted(style)) · 本期有效 \(item.recorded) 天")
                .font(.subheadline).foregroundStyle(HealthStyle.muted)
            ReadingLine(value: MetricFormatter.trendNumber(item.value), unit: item.metric.unit)
            Text(item.differenceLabel).font(.headline)
            Text("本期中位数 \(MetricFormatter.trendNumber(item.median)) \(item.metric.unit)")
                .font(.subheadline).foregroundStyle(HealthStyle.muted)
        }
        .monospacedDigit().accessibilityElement(children: .combine)
    }
}
