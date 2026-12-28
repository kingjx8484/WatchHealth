import Charts
import Foundation
import SwiftUI

private extension AnalysisMetric {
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
                AnalysisTrendCard(metric: $selection.metric, dismissedNoticeDay: $selection.dismissedNoticeDay,
                                  trend: trend, readings: trend.readings(goals: home.goals.values)).id(Anchor.trend)
                if let history = trend.visibleHistory {
                    AnalysisInsightsCard(history: history, period: period, goal: home.goals.values.sleep)
                    if period == .week {
                        Button { showingWeeklyReport = true } label: {
                            Label("制作近 7 天分享图", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!AnalysisMetric.allCases.contains { WeeklyReport.row(for: $0, history: history) != nil })
                    }
                }
                DisclosureGroup(isExpanded: $selection.gridExpanded) {
                    if selection.gridExpanded { metricGrid(trend.visibleHistory, proxy: proxy) }
                } label: {
                    Text(AnalysisSelection.gridTitle)
                        .font(.headline).frame(minHeight: 44)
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
            Text("更多分析").font(.title2.bold()).padding(.top, 4).accessibilityAddTraits(.isHeader)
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
        let count = typeSize.isAccessibilitySize ? 1 : (typeSize >= .xLarge ? 2 : 3)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(AnalysisMetric.allCases, id: \.self) { option in
                let reading = AnalysisGridReading(metric: option, period: period, history: history, access: home.access)
                metricButton(option, reading: reading, proxy: proxy)
            }
        }
    }

    private func metricButton(_ option: AnalysisMetric, reading: AnalysisGridReading, proxy: ScrollViewProxy) -> some View {
        let selected = metric == option
        return Button {
            selection.selectFromGrid(option)
            withAnimation { proxy.scrollTo(Anchor.trend, anchor: .top) }
        } label: {
            HealthCard(inset: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        IconBadge(symbol: option.symbol, color: option.color, size: 32)
                        Spacer(minLength: 0)
                        if selected {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(option.color)
                                .font(.caption).accessibilityHidden(true)
                        }
                    }
                    Text(option.rawValue).font(.subheadline.bold())
                    if reading.unit.isEmpty {
                        Text(reading.value).font(.subheadline).foregroundStyle(HealthStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ReadingLine(value: reading.value, unit: reading.unit,
                                    font: .system(.title3, design: .rounded, weight: .bold), unitFont: .caption2)
                    }
                }
                .minimumScaleFactor(0.6)
            }
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(selected ? option.color : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(option.rawValue).accessibilityValue(reading.accessibilityValue)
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
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 18) {
            layout {
                Text("分析").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                HeaderSwitch(selection: $period, options: TrendPeriod.allCases, tint: AppTab.analysis.start) {
                    "近 \($0.rawValue) 天"
                }
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 190)
            }
            Text(dateLabel).font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(.white.opacity(0.9))
        }
    }
}

private struct AnalysisTrendCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var metric: AnalysisMetric
    @Binding var dismissedNoticeDay: Date?
    let trend: AnalysisTrend
    let readings: TrendReadings
    @State private var selectedDay: Date?
    private var series: AnalysisSeries { trend.series }

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    Menu {
                        Picker("选择指标", selection: $metric) {
                            ForEach(AnalysisMetric.allCases, id: \.self) { option in
                                Label(option.rawValue, systemImage: option.symbol).tag(option)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            CardHeading(title: metric.rawValue, symbol: metric.symbol, color: metric.color)
                            Image(systemName: "chevron.down").font(.caption.bold())
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityLabel("选择指标，当前为\(metric.rawValue)")
                    if typeSize < .xxLarge { Spacer(minLength: 4) }
                    if let recorded = trend.recordedLabel { StatusBadge(title: recorded, color: metric.color) }
                }
                if let message = trend.message {
                    VStack(spacing: 12) {
                        if trend.isLoading {
                            ProgressView(message)
                        } else {
                            Image(systemName: "chart.line.uptrend.xyaxis").font(.largeTitle).accessibilityHidden(true)
                            Text(message).font(.subheadline).multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 138).foregroundStyle(HealthStyle.muted)
                    if trend.showsEmptyExerciseList {
                        TrendReadingList(readings: readings, selection: $selectedDay)
                    }
                } else if let median = series.median, let first = trend.days.first, let last = trend.days.last, first < last {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("本期中位数").font(.caption).foregroundStyle(HealthStyle.muted)
                        ReadingLine(value: MetricFormatter.trendNumber(median), unit: metric.unit,
                                    font: .system(.largeTitle, design: .rounded, weight: .bold), unitFont: .subheadline)
                        if let range = trend.rangeLabel {
                            Text(range).font(.subheadline).monospacedDigit().foregroundStyle(HealthStyle.muted)
                        }
                    }
                    if let notice = trend.notice { noticeView(notice) }
                    chart(median: median, domain: first...last)
                        .trendSelection($selectedDay, readings: readings, placement: .point).id(metric)
                    Text("横虚线为本期中位数，竖虚线为选中日期").font(.caption).foregroundStyle(HealthStyle.muted)
                    TrendReadingList(readings: readings, selection: $selectedDay)
                }
                Text(metric.explanation).font(.caption).foregroundStyle(HealthStyle.muted).lineSpacing(3)
                DisclosureGroup("趋势变化提示规则") {
                    VStack(alignment: .leading, spacing: 6) {
                        if let reason = trend.noticeReason { Text(reason).fontWeight(.medium) }
                        Text(trend.noticeRule)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.caption).foregroundStyle(HealthStyle.muted).padding(.top, 6)
                }.font(.subheadline)
                if let completeness = trend.completeness {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("数据完整度 · 近 \(completeness.totalDays) 天").font(.subheadline.bold())
                        Text(completeness.summary).font(.subheadline)
                        Text(completeness.status)
                        if case .days = completeness.coverage {
                            Text("今天仅统计至读取时。中位数和范围只用有效日，缺失不补零。")
                            if metric == .exercise || metric == .daylight || metric == .stress {
                                Text("有记录的零值也算有效。")
                            }
                            if metric == .stress {
                                Text("基线不足、无法计算压力分的日期也计为缺失。")
                            } else if metric == .sleep {
                                Text("按起床日计，睡眠债另按近 \(SleepDebt.windowNights) 晚计算。")
                            }
                        }
                    }
                    .font(.caption).foregroundStyle(HealthStyle.muted).monospacedDigit()
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .onChange(of: metric) { selectedDay = nil }
        .onChange(of: trend.days) { selectedDay = nil }
    }

    private func noticeView(_ notice: AnalysisComparison) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text("今日截至读取时，\(notice.differenceLabel)。").font(.subheadline.weight(.medium))
                Text("已达到变化阈值（\(notice.thresholdLabel)）。仅供个人趋势参考。")
                    .font(.caption).foregroundStyle(HealthStyle.muted)
            }
            Spacer(minLength: 0)
            Button { dismissedNoticeDay = notice.day } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("关闭本次趋势提示")
        }
        .padding(10).background(metric.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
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
            AxisMarks(values: typeSize.isAccessibilitySize ? [domain.lowerBound, domain.upperBound] : series.axisDays) { _ in
                AxisValueLabel(format: Date.FormatStyle().month(.defaultDigits).day())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(HealthStyle.track)
                AxisValueLabel()
            }
        }
        .chartLegend(.hidden).frame(height: typeSize.isAccessibilitySize ? 280 : 200)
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
                VStack(alignment: .leading, spacing: 14) {
                    Text("每项至少记录 3 天。用最新有效日值与本期中位数的差值绝对值除以中位数，最多列出变化最大的两项。缺失日不计入，中位数为零不排名，今天仅统计至读取时。")
                        .font(.caption).foregroundStyle(HealthStyle.muted)
                    if let message = insights.emptyMessage { Text(message).font(.subheadline) }
                    ForEach(insights.highlights) { item in
                        highlight(item)
                    }
                    if let debt = insights.debt {
                        Divider()
                        Text("近 \(SleepDebt.windowNights) 晚有 \(debt.recordedNights) 晚记录 · 待补 \(debt.missingLabel)")
                            .font(.subheadline.bold())
                        Text("每晚目标 \(MetricFormatter.duration(goal.seconds))，仅累加有记录夜晚的不足时长。")
                            .font(.caption).foregroundStyle(HealthStyle.muted)
                    } else if history.sleepOngoing {
                        Text("本次睡眠结束后再计算睡眠债。")
                            .font(.caption).foregroundStyle(HealthStyle.muted)
                    }
                    if !insights.failed.isEmpty {
                        Text("\(insights.failed.map(\.rawValue).joined(separator: "、"))读取失败，未计入。请下拉重试。")
                            .font(.caption).foregroundStyle(HealthStyle.muted)
                    }
                    if !insights.pending.isEmpty {
                        Text("\(insights.pending.map(\.rawValue).joined(separator: "、"))所需的记录待授权，未计入。")
                            .font(.caption).foregroundStyle(HealthStyle.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
            } label: {
                CardHeading(title: "本期洞察 · 近 \(period.rawValue) 天", symbol: "chart.bar.xaxis", color: HealthStyle.teal)
                    .frame(minHeight: 44)
            }
        }
    }

    private func highlight(_ item: AnalysisComparison) -> some View {
        let style = Date.FormatStyle().month().day().locale(Locale(identifier: "zh_CN"))
        return VStack(alignment: .leading, spacing: 5) {
            Label("\(item.metric.rawValue) · 有效 \(item.recorded) 天", systemImage: item.metric.symbol)
                .font(.subheadline.bold()).foregroundStyle(item.metric.color)
            Text("\(item.day.formatted(style))：\(MetricFormatter.trendNumber(item.value)) \(item.metric.unit)，\(item.differenceLabel)。")
                .font(.subheadline)
            Text("本期中位数 \(MetricFormatter.trendNumber(item.median)) \(item.metric.unit)")
                .font(.caption).foregroundStyle(HealthStyle.muted)
        }
        .monospacedDigit().accessibilityElement(children: .combine)
    }
}
