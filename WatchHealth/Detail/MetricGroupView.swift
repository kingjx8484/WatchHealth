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
    let group: MetricGroup
    let model: HomeModel
    @State private var revision = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let manager = model.manager, model.access == .requested {
                    Text("最新采样与最近 30 天趋势")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(group.metrics) { metric in
                        VStack(spacing: 0) {
                            NavigationLink {
                                MetricDetailView(metric: metric, manager: manager, initialPeriod: .month)
                            } label: {
                                MetricCard(metric: metric, snapshot: model.snapshots[metric.id], needsAccess: false)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            MetricTrendPanel(metric: metric, manager: manager, period: .month)
                                .id(revision)
                                .padding([.horizontal, .bottom], 14)
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    }
                } else {
                    Text("请返回首页检查健康数据读取权限。").foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(group.rawValue)
        .refreshable { await refresh() }
    }

    private func refresh() async {
        await model.refresh()
        revision += 1
    }
}
