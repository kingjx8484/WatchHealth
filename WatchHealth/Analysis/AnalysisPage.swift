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

    var explanation: String {
        switch self {
        case .stress:
            return "以此前 28 天心率变异性日均值的中位数为基线，至少需要 3 天记录。与基线相同为 50 分，每低 1% 加 1 分，每高 1% 减 1 分，限于 0 至 100 分。仅供个人趋势参考。"
        case .variability: return "取每天心率变异性的平均值，单位为毫秒。"
        case .resting: return "取每天的静息心率平均值。"
        case .sleep: return "按起床日统计夜间实际睡眠，只计核心睡眠、深睡和快速眼动。"
        case .exercise: return "按本地自然日累计锻炼时间。"
        case .daylight: return "按本地自然日累计日光照射时间。"
        }
    }

    func number(_ value: Double?) -> String {
        self == .sleep ? MetricFormatter.sleepHours(value, digits: 2) : MetricFormatter.number(value, digits: 1)
    }
}

@MainActor
struct AnalysisPage: View {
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
        let days = history?.dates(in: period) ?? period.dates(endingAt: now, calendar: .current)
        let series = history.map { selection.series(in: $0) } ?? AnalysisSeries(metric: metric, days: days, values: [:])
        DashboardPage(tab: .analysis) {
            AnalysisHeader(period: $selection.period, metric: metric, series: series, days: days)
        } content: {
            if home.needsAccessGuide || history?.hasRecords == false { HealthAccessPanel() }
            metricGrid(history)
            AnalysisTrendCard(metric: metric, series: series, days: days, message: emptyMessage(history))
            moreAnalysis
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

    private func emptyMessage(_ history: AnalysisHistory?) -> String {
        guard home.access == .requested else { return "获得读取权限后可查看趋势。" }
        guard let history else { return "正在读取近期记录…" }
        if history.failed.contains(metric) { return "读取失败，请解锁设备后下拉重试。" }
        if metric == .stress { return "心率变异性记录不足，暂时无法计算压力分。" }
        return "近 \(period.rawValue) 天暂无可读记录，请检查同步和读取权限。"
    }

    private func metricGrid(_ history: AnalysisHistory?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("选择指标").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("近 \(period.rawValue) 天中位数").font(.caption).foregroundStyle(HealthStyle.muted)
            }
            .padding(.horizontal, 3)
            let count = typeSize.isAccessibilitySize ? 1 : (typeSize >= .xLarge ? 2 : 3)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(AnalysisMetric.allCases, id: \.self) { option in
                    metricButton(option, median: history?.series(option, in: period).median)
                }
            }
        }
    }

    private func metricButton(_ option: AnalysisMetric, median: Double?) -> some View {
        let selected = metric == option
        return Button { selection.metric = option } label: {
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
                    ReadingLine(value: option.number(median), unit: option.unit,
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
    let metric: AnalysisMetric
    let series: AnalysisSeries
    let days: [Date]

    private var dateLabel: String {
        guard let start = days.first, let end = days.last else { return "—" }
        let style = Date.FormatStyle().month().day().locale(Locale(identifier: "zh_CN"))
        return "\(start.formatted(style)) 至 \(end.formatted(style))"
    }

    private var rangeLabel: String {
        guard let range = series.range else { return "本期区间  —" }
        return "本期区间  \(metric.number(range.lowerBound)) – \(metric.number(range.upperBound)) \(metric.unit)"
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
            VStack(alignment: .leading, spacing: 13) {
                layout {
                    Label("\(metric.rawValue) · 中位数", systemImage: metric.symbol).font(.headline)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Text(dateLabel).font(.caption)
                }
                .minimumScaleFactor(0.68)
                layout {
                    ReadingLine(value: metric.number(series.median), unit: metric.unit,
                                font: typeSize.isAccessibilitySize ? .largeTitle.bold() : .system(size: 46, weight: .bold, design: .rounded),
                                unitFont: .subheadline.bold(), unitColor: .white)
                        .layoutPriority(1)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    if !series.points.isEmpty {
                        Sparkline(values: series.dailyValues, color: HealthStyle.mint)
                            .frame(maxWidth: 125).frame(height: 48)
                    }
                }
                Text(rangeLabel).font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(.white.opacity(0.88))
            }
            .padding(18).background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.22), lineWidth: 1))
        }
    }
}

private struct AnalysisTrendCard: View {
    let metric: AnalysisMetric
    let series: AnalysisSeries
    let days: [Date]
    let message: String

    var body: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    CardHeading(title: "\(metric.rawValue)趋势", symbol: "chart.xyaxis.line", color: metric.color)
                    Spacer(minLength: 4)
                    if !series.points.isEmpty {
                        StatusBadge(title: "记录 \(series.points.count) 天", color: metric.color)
                    }
                }
                if let median = series.median, let first = days.first, let last = days.last, first < last {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        ReadingLine(value: metric.number(median), unit: metric.unit,
                                    font: .system(.largeTitle, design: .rounded, weight: .bold), unitFont: .subheadline)
                            .layoutPriority(1)
                        Spacer()
                        Text("虚线为中位数").font(.caption).foregroundStyle(HealthStyle.muted)
                    }
                    .minimumScaleFactor(0.7).monospacedDigit()
                    chart(median: median, domain: first...last)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "chart.line.uptrend.xyaxis").font(.largeTitle).accessibilityHidden(true)
                        Text(message).font(.subheadline).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 138).foregroundStyle(HealthStyle.muted)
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
        let symbolArea: CGFloat = days.count == 7 ? 45 : 24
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
