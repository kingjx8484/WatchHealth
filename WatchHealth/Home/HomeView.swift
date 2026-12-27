import SwiftUI

@MainActor
struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(HomeModel.self) private var model

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: 152), spacing: 12, alignment: .top)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AuthorizationCard(
                        access: model.access,
                        readableCount: model.readableCount,
                        isRefreshing: model.isRefreshing
                    ) {
                        Task { await model.refresh(requestAccess: model.access == .needsRequest) }
                    }

                    if let manager = model.manager, model.access == .requested || model.access == .needsRequest {
                        if model.access == .requested {
                            if let message = model.syncMessage {
                                Text(message).font(.footnote).foregroundStyle(.secondary)
                            } else if model.isRefreshing && !model.snapshots.isEmpty {
                                Text("正在同步，部分指标暂时显示本机缓存。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            shortcuts(manager: manager)
                        }
                        HStack(alignment: .firstTextBaseline) {
                            Text("最新记录").font(.headline)
                            Spacer()
                            Text("今日汇总从零点起算").font(.caption).foregroundStyle(.secondary)
                        }
                        metricGrid(manager: manager)
                    }
                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("健康概览")
            .toolbar {
                if let manager = model.manager, model.access == .requested {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            ExportView(manager: manager)
                        } label: {
                            Label("导出数据", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .refreshable { await model.refresh() }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    Task { await model.refresh() }
                }
            }
        }
    }

    private func metricGrid(manager: HealthKitManager) -> some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(HealthMetric.all) { metric in
                NavigationLink {
                    if case .sleep = metric.source {
                        SleepDetailView(metric: metric, manager: manager)
                    } else {
                        MetricDetailView(metric: metric, manager: manager)
                    }
                } label: {
                    MetricCard(
                        metric: metric,
                        snapshot: model.access == .requested ? model.snapshots[metric.id] : nil,
                        needsAccess: model.access == .needsRequest
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.access != .requested)
            }
        }
    }

    private func shortcuts(manager: HealthKitManager) -> some View {
        let size: GridItem.Size = dynamicTypeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 90)
        return LazyVGrid(columns: [GridItem(size, spacing: 10)], spacing: 10) {
            NavigationLink {
                MetricDetailView(metric: .ecg, manager: manager)
            } label: {
                shortcut(HealthMetric.ecg.title, symbol: HealthMetric.ecg.symbol)
            }
            ForEach(MetricGroup.allCases, id: \.self) { group in
                NavigationLink {
                    MetricGroupView(group: group, model: model)
                } label: {
                    shortcut(group.rawValue, symbol: group.symbol)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func shortcut(_ title: String, symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.teal).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity, minHeight: 76)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
    }
}
