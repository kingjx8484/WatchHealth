import Foundation
import SwiftUI

@MainActor
struct HomeView: View {
    @Environment(HomeModel.self) private var model
    @AppStorage("WatchHealth.baselineDismissed") private var baselineDismissed = false

    var body: some View {
        let cards = TodayCards(readings: model.readings, day: DashboardDay(at: Date()), access: model.access,
                               refreshing: model.isRefreshing, counts: model.log.counts,
                               goals: model.goals.values)
        DashboardPage(tab: .today) {
            RecoveryHeader(date: model.log.date, cards: cards)
        } content: {
            if model.needsAccessGuide {
                HealthAccessPanel()
            }
            if let message = model.syncMessage {
                Label(message, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(HealthStyle.muted)
            }
            if cards.showsBaseline(dismissed: baselineDismissed) {
                BaselineCard(days: cards.report.baselineDays, message: cards.baselineMessage) { baselineDismissed = true }
            }
            DailyStateCard(state: cards.state, message: cards.stateMessage)
            HabitsCard(habits: cards.habits, note: cards.habitNote)
            ActivityCard(rings: cards.rings, note: cards.activityNote)
            BreathingCard(log: model.log)
            WaterCard(log: model.log, goals: model.goals.values)
            MetricGrid(cards: cards)
        }
        .foregroundStyle(HealthStyle.ink)
        .refreshable { await model.refresh() }
        .task { await model.refreshIfDayChanged() }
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
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            Text(note).font(.caption).foregroundStyle(HealthStyle.muted)
        }
        .padding(.horizontal, 3)
    }

    private func grid(_ metrics: [HealthMetric], bodyCards: Bool) -> some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(metrics) { metric in
                let pending = model.manager?.pendingReadIDs.contains(metric.id) == true
                NavigationLink(value: DashboardRoute(metric: metric)) {
                    let snapshot = pending ? nil : cards.readings.snapshots[metric.id]
                    let placeholder = pending ? "等待授权" : cards.metricPlaceholder(for: metric)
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
