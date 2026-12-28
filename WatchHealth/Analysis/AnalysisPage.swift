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
                AnalysisTrendCard(metric: $selection.metric, trend: trend).id(Anchor.trend)
                DisclosureGroup(isExpanded: $selection.gridExpanded) {
                    metricGrid(history, proxy: proxy)
                } label: {
                    Text(AnalysisSelection.gridTitle)
                        .font(.headline).frame(minHeight: 44)
                }
                moreAnalysis
            }
        }
        .foregroundStyle(HealthStyle.ink)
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
                metricButton(option, median: history?.series(option, in: period).median, proxy: proxy)
            }
        }
    }

    private func metricButton(_ option: AnalysisMetric, median: Double?, proxy: ScrollViewProxy) -> some View {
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
                    ReadingLine(value: option.number(median), unit: median == nil ? "" : option.unit,
                                font: .system(.title3, design: .rounded, weight: .bold), unitFont: .caption2)
                }
                .minimumScaleFactor(0.6)
            }
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(selected ? option.color : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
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
    let trend: AnalysisTrend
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
                        Image(systemName: "chart.line.uptrend.xyaxis").font(.largeTitle).accessibilityHidden(true)
                        Text(message).font(.subheadline).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 138).foregroundStyle(HealthStyle.muted)
                } else if let median = series.median, let first = trend.days.first, let last = trend.days.last, first < last {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("本期中位数").font(.caption).foregroundStyle(HealthStyle.muted)
                        ReadingLine(value: metric.number(median), unit: metric.unit,
                                    font: .system(.largeTitle, design: .rounded, weight: .bold), unitFont: .subheadline)
                        if let range = trend.rangeLabel {
                            Text(range).font(.subheadline).monospacedDigit().foregroundStyle(HealthStyle.muted)
                        }
                    }
                    chart(median: median, domain: first...last).id(metric)
                    Text("虚线为本期中位数").font(.caption).foregroundStyle(HealthStyle.muted)
                }
                Text(metric.explanation).font(.caption).foregroundStyle(HealthStyle.muted).lineSpacing(3)
            }
        }
    }

    private func chart(median: Double, domain: ClosedRange<Date>) -> some View {
        Chart {
            RuleMark(y: .value("中位数", median))
                .lineStyle(StrokeStyle(lineWidth: 1.3, dash: [5, 4])).foregroundStyle(metric.color.opacity(0.65))
            ForEach(series.points) { point in marks(for: point) }
        }
        .chartXScale(domain: domain, range: .plotDimension(startPadding: 12, endPadding: 12))
        .chartYScale(domain: series.verticalDomain, range: .plotDimension(startPadding: 5, endPadding: 5))
        .chartXAxis {
            AxisMarks(values: series.axisDays) { _ in
                AxisValueLabel(format: Date.FormatStyle().month(.defaultDigits).day())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(HealthStyle.track)
                AxisValueLabel()
            }
        }
        .chartLegend(.hidden).frame(height: 200)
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
        LineMark(x: day, y: reading, series: segment)
            .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            .foregroundStyle(metric.color)
        PointMark(x: day, y: reading)
            .symbolSize(symbolArea).foregroundStyle(metric.color)
    }
}
