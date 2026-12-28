import Foundation
import SwiftUI

@MainActor
struct HomeView: View {
    @Environment(HomeModel.self) private var model
    @AppStorage("WatchHealth.baselineDismissed") private var baselineDismissed = false

    var body: some View {
        let cards = TodayCards(readings: model.readings, day: DashboardDay(at: Date()), access: model.access,
                               refreshing: model.isRefreshing, counts: model.log.counts,
                               goals: model.goals.values, pendingReadIDs: model.manager?.pendingReadIDs ?? [])
        let layout = TodayLayout(cards: cards, hasPendingTypes: !cards.pendingReadIDs.isEmpty,
                                 baselineDismissed: baselineDismissed, syncMessage: model.syncMessage)
        DashboardPage(tab: .today) {
            RecoveryHeader(date: model.log.date, cards: cards, showsSummary: layout.showsSummary)
        } content: {
            ForEach(layout.sections, id: \.self) { section in
                switch section {
                case .loading(let message): ProgressView(message)
                case .connection: connectionCard
                case .accessGuide: HealthAccessPanel()
                case .retry(let message):
                    Label(message, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(HealthStyle.muted)
                case .quickRecords: QuickRecordCard(log: model.log, goals: model.goals.values)
                case .state: DailyStateCard(state: cards.state, message: cards.stateMessage)
                case .baseline:
                    BaselineCard(days: cards.report.baselineDays, message: cards.baselineMessage) { baselineDismissed = true }
                case .habits: HabitsCard(habits: cards.habits, note: cards.habitNote)
                case .activity: ActivityCard(rings: cards.rings, note: cards.activityNote)
                case .metrics: MetricGrid(cards: cards)
                }
            }
        }
        .foregroundStyle(HealthStyle.ink)
        .refreshable { await model.refresh() }
        .task { await model.refreshIfDayChanged() }
    }

    private var connectionCard: some View {
        HealthCard {
            VStack(alignment: .leading, spacing: 12) {
                CardHeading(title: TodayLayout.connectionTitle, symbol: "heart.fill", color: HealthStyle.rose)
                Text(TodayLayout.connectionMessage).font(.subheadline).foregroundStyle(HealthStyle.muted)
                Button {
                    Task { await model.refresh(requestAccess: true) }
                } label: {
                    Text(TodayLayout.connectionAction).font(.subheadline.bold()).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .tint(AppTab.today.start)
                .disabled(!model.authorization.canRequest)
            }
        }
    }
}

@MainActor
private struct MetricGrid: View {
    @Environment(HomeModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let cards: TodayCards

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: typeSize >= .xxLarge ? 1 : 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("身体指标", note: "最新采样 · 周趋势或参考刻度")
            grid(HealthMetric.bodyMetrics, bodyCards: true)
            heading("更多记录", note: "今日汇总自零点起算").padding(.top, 10)
            grid(HealthMetric.otherMetrics, bodyCards: false)
        }
        .buttonStyle(.plain)
    }

    private func heading(_ title: String, note: String) -> some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if typeSize < .xxLarge { Spacer() }
            Text(note).font(.caption).foregroundStyle(HealthStyle.muted)
        }
        .padding(.horizontal, 3)
    }

    private func grid(_ metrics: [HealthMetric], bodyCards: Bool) -> some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(metrics) { metric in
                let pending = cards.pendingReadIDs.contains(metric.id)
                NavigationLink(value: DashboardRoute(metric: metric)) {
                    let snapshot = pending ? nil : cards.readings.snapshots[metric.id]
                    let placeholder = cards.metricPlaceholder(for: metric)
                    if bodyCards {
                        BodyMetricCard(metric: metric, snapshot: snapshot, history: pending ? nil : cards.readings.dashboard?.history[metric.id],
                                       placeholder: placeholder, canOpen: cards.access == .requested && !pending,
                                       historyMessage: pending ? nil : cards.historyMessage(for: metric))
                    } else {
                        MetricCard(metric: metric, snapshot: snapshot, needsAccess: cards.access != .requested || pending,
                                   placeholder: placeholder)
                    }
                }
                .disabled(model.manager == nil || model.access != .requested || pending)
            }
        }
    }
}
