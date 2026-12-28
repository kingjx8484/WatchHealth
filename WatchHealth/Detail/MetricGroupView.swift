import HealthKit
import SwiftUI

enum MetricGroup: String, CaseIterable {
    case mobility = "步态与活动"
    case hearing = "听力"

    var symbol: String {
        switch self {
        case .mobility: return "figure.walk"
        case .hearing: return "ear.fill"
        }
    }

    var metrics: [HealthMetric] {
        switch self {
        case .mobility: return HealthMetric.gait + HealthMetric.activity
        case .hearing: return HealthMetric.hearing
        }
    }
}

@MainActor
struct MetricGroupView: View {
    @Environment(\.scenePhase) private var scenePhase
    let group: MetricGroup
    let model: HomeModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let manager = model.manager, model.reportRequest(active: scenePhase == .active) != nil {
                    if model.needsAccessGuide || group.metrics.allSatisfy({ model.snapshots[$0.id]?.hasReadableData == false }) {
                        HealthAccessPanel()
                    }
                    Text("最新采样与最近 30 天趋势")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(group.metrics) { metric in
                        let permitted = manager.canQuery(metric.sampleType)
                        VStack(spacing: 0) {
                            NavigationLink(value: DashboardRoute.groupMetric(metric.id)) {
                                MetricCard(metric: metric, snapshot: permitted ? model.snapshots[metric.id] : nil,
                                           needsAccess: !permitted, placeholder: permitted ? "正在读取…" : "等待授权")
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!permitted)
                            if permitted {
                                MetricTrendPanel(metric: metric, manager: manager, period: .month)
                                    .padding([.horizontal, .bottom], 14)
                            }
                        }
                        .background(HealthStyle.surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    }
                } else {
                    HealthAccessPanel()
                }
            }
            .padding()
        }
        .background(HealthStyle.canvas)
        .navigationTitle(group.rawValue)
        .refreshable { [model] in await model.refresh() }
    }
}
