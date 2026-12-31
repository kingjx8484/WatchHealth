import Foundation
import SwiftUI

@MainActor
struct MetricDetailView: View {
    let metric: HealthMetric
    let manager: HealthKitManager
    @Binding var period: TrendPeriod

    var body: some View {
        DetailList(metric: metric, manager: manager) {
            if case .electrocardiogram = metric.source {
                Section {
                    DisclosureGroup("每日记录次数趋势") {
                        trendContent
                    }
                }
            } else {
                Section("每日趋势") { trendContent }
            }
        }
    }

    @ViewBuilder
    private var trendContent: some View {
        Picker("时间范围", selection: $period) {
            ForEach(TrendPeriod.allCases, id: \.self) { option in
                Text("最近 \(option.rawValue) 天").tag(option)
            }
        }
        .modifier(AdaptivePickerLayout())

        MetricTrendPanel(metric: metric, manager: manager, period: period,
                         showsExerciseDetails: metric.id == HealthMetric.exerciseTime.id)
    }
}

@MainActor
struct MetricTrendPanel: View {
    @Environment(HomeModel.self) private var home
    let metric: HealthMetric
    let manager: HealthKitManager
    let period: TrendPeriod
    var showsExerciseDetails = false
    @State private var trend: DetailResponse<MetricTrend>?
    @State private var attempt = 0

    var body: some View {
        let request = "\(home.revision(for: metric)):\(period.rawValue):\(attempt)"
        VStack(alignment: .leading) {
            switch trend?.visible(for: request) {
            case .none:
                ProgressView("正在读取趋势…")
            case .some(.empty):
                Text("这段时间暂无可读记录").foregroundStyle(.secondary)
            case .some(.failed):
                Button("趋势读取失败，点击重试") { attempt += 1 }
            case .some(.value(let data)):
                MetricTrendChart(trend: data, exerciseGoal: showsExerciseDetails ? home.goals.values[.exercise] : nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: request) { @MainActor in
            guard !Task.isCancelled else { return }
            trend = nil
            let response = await manager.trend(for: metric, period: period, at: Date())
            guard !Task.isCancelled else { return }
            trend = DetailResponse(request: request, result: response)
        }
    }
}
