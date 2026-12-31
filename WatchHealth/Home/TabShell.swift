import Foundation
import SwiftUI

enum DashboardRoute: Hashable {
    case sleep
    case metric(String)
    case groupMetric(String)
    case recording(UUID)
    case group(MetricGroup)
    case export

    init(metric: HealthMetric) {
        if case .sleep = metric.source {
            self = .sleep
        } else {
            self = .metric(metric.id)
        }
    }

    func isPending(in pendingReadIDs: Set<String>) -> Bool {
        switch self {
        case .sleep: return pendingReadIDs.contains(HealthMetric.sleep.id)
        case .recording: return pendingReadIDs.contains(HealthMetric.ecg.id)
        case .metric(let id), .groupMetric(let id): return pendingReadIDs.contains(id)
        case .group, .export: return false
        }
    }

    var metricDestination: (metric: HealthMetric, period: TrendPeriod)? {
        let target: (id: String, period: TrendPeriod)
        switch self {
        case .metric(let id): target = (id, .week)
        case .groupMetric(let id): target = (id, .month)
        default: return nil
        }
        guard let metric = HealthMetric.all.first(where: { $0.id == target.id }),
              metric.id != HealthMetric.sleep.id else { return nil }
        return (metric, target.period)
    }
}

struct DetailFilters: Equatable {
    var period: TrendPeriod
    var showWeek = false
    var export = ExportOptions()
}

struct TabNavigation {
    var selection: AppTab = .today
    private var paths: [AppTab: [DashboardRoute]] = [:]
    private var filters: [AppTab: [DashboardRoute: DetailFilters]] = [:]

    subscript(tab: AppTab) -> [DashboardRoute] {
        get { paths[tab] ?? [] }
        set { paths[tab] = newValue }
    }

    subscript(tab: AppTab, route: DashboardRoute) -> DetailFilters {
        get { filters[tab]?[route] ?? DetailFilters(period: route.metricDestination?.period ?? .week) }
        set { filters[tab, default: [:]][route] = newValue }
    }
}

@MainActor
struct TabShell: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.timeZone) private var timeZone
    @Environment(HomeModel.self) private var model
    @State private var navigation = TabNavigation()

    var body: some View {
        TabView(selection: $navigation.selection) {
            ForEach(AppTab.allCases) { tab in
                stack(for: tab)
                    .tint(tab.tint)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(tab)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { FloatingTabBar(selection: $navigation.selection) }
        .sheet(item: Binding(get: { model.exports.sharing }, set: { item in
            if item == nil { model.exports.finishSharing() }
        })) { file in
            ExportShareSheet(file: file) { model.exports.finishSharing(id: file.id) }
        }
        .modifier(ReadGuidePresenter(isPresented: Binding(get: { model.showsReadGuide },
                                                          set: { model.showsReadGuide = $0 })))
        .overlay(alignment: .top) { GoalCelebrationBadge() }
        .sensoryFeedback(.success, trigger: model.celebrations.feedback)
        .overlay {
            if scenePhase != .active { HealthStyle.canvas.ignoresSafeArea() }
        }
        .onChange(of: scenePhase, initial: true) { previous, phase in
            model.celebrations.active = phase == .active
            if phase != .active, previous != phase { model.suspendReadings() }
        }
        .onChange(of: timeZone) {
            if scenePhase == .active { Task { await model.refreshIfDayChanged() } }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await model.refresh() }
        }
        .task(id: model.reportRequest(active: scenePhase == .active)) {
            if scenePhase == .active, model.access == .requested { await model.loadDashboard() }
        }
    }

    private func stack(for tab: AppTab) -> some View {
        let path = Binding<[DashboardRoute]>(get: { navigation[tab] }, set: { navigation[tab] = $0 })
        return NavigationStack(path: path) {
            Group {
                switch tab {
                case .today: HomeView()
                case .sleep: SleepPage()
                case .analysis: AnalysisPage()
                case .settings: SettingsPage()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: DashboardRoute.self) { route in
                destination(route, in: tab).toolbar(.visible, for: .navigationBar)
            }
        }
    }

    @ViewBuilder
    private func destination(_ route: DashboardRoute, in tab: AppTab) -> some View {
        let filters = Binding(get: { navigation[tab, route] }, set: { navigation[tab, route] = $0 })
        switch route {
        case .sleep:
            liveDetail(route) { SleepDetailView(metric: .sleep, manager: $0, showWeek: filters.showWeek) }
        case .recording(let identifier):
            liveDetail(route) { ECGDetailView(identifier: identifier, manager: $0) }
        case .metric, .groupMetric:
            liveDetail(route) { manager in
                if let target = route.metricDestination {
                    MetricDetailView(metric: target.metric, manager: manager, period: filters.period)
                } else {
                    Text("找不到这项指标，请返回重试。")
                }
            }
        case .group(let group):
            MetricGroupView(group: group, model: model)
        case .export:
            liveDetail(route) { ExportView(manager: $0, options: filters.export) }
        }
    }

    @ViewBuilder
    private func liveDetail<Content: View>(_ route: DashboardRoute, @ViewBuilder content: (HealthKitManager) -> Content) -> some View {
        if let manager = model.manager, !route.isPending(in: manager.pendingReadIDs),
           model.reportRequest(active: scenePhase == .active) != nil {
            content(manager).id(model.generation)
        } else {
            ScrollView { HealthAccessPanel().padding() }.background(HealthStyle.canvas)
        }
    }
}

@MainActor
struct GoalCelebrationBadge: View {
    @Environment(HomeModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let goals = model.celebrations.badge
        if phase == .active, let first = goals.first {
            HStack(spacing: 10) {
                if !DashboardLayout(typeSize: typeSize).stacked {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(HealthStyle.teal).accessibilityHidden(true)
                }
                Text(goals.count == 1 ? "\(first.title)达标" : "多项目标达成")
                    .foregroundStyle(HealthStyle.ink).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.title2.bold()).padding(.horizontal, 18).padding(.vertical, 14)
            .background(HealthStyle.surface, in: RoundedRectangle(cornerRadius: 22))
            .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
            .padding(.horizontal, 16).padding(.top, 8)
            .allowsHitTesting(false)
        }
    }
}

@MainActor
struct HealthAccessPanel: View {
    @Environment(HomeModel.self) private var model
    var onReadStatus: (() -> Void)? = nil

    var body: some View {
        let state = model.authorization
        AuthorizationCard(state: state, onReadStatus: onReadStatus) { requestAccess in
            if requestAccess { model.showsReadGuide = true }
            else { Task { await model.refresh() } }
        }
    }
}

struct PageLinkCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let route: DashboardRoute
    let title: String
    let symbol: String
    let color: Color
    let detail: String

    var body: some View {
        NavigationLink(value: route) {
            HealthCard {
                let stacked = typeSize.isAccessibilitySize
                let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
                layout {
                    HStack {
                        IconBadge(symbol: symbol, color: color, size: 44)
                        if stacked { Spacer(); chevron }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.title3.bold()).foregroundStyle(HealthStyle.ink)
                        Text(detail).font(.subheadline).foregroundStyle(HealthStyle.muted)
                    }
                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    if !stacked { Spacer(minLength: 0); chevron }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(HealthStyle.muted).accessibilityHidden(true)
    }
}
