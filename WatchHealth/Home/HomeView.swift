import Foundation
import SwiftUI

@MainActor
struct HomeView: View {
    @Environment(HomeModel.self) private var model

    var body: some View {
        let cards = TodayCards(readings: model.readings, day: DashboardDay(at: Date()), access: model.access,
                               refreshing: model.isRefreshing, counts: model.log.counts,
                               goals: model.goals.values, pendingReadIDs: model.manager?.pendingReadIDs ?? [])
        let layout = TodayLayout(cards: cards, hasPendingTypes: !cards.pendingReadIDs.isEmpty,
                                 syncMessage: model.syncMessage, deliveryRetryMessage: model.deliveryRetryMessage,
                                 preferences: model.todayCardPreferences)
        DashboardPage(tab: .today) {
            RecoveryHeader(date: model.log.date, cards: cards, showsSummary: layout.showsSummary)
        } content: {
            ForEach(layout.sections, id: \.self) { section in
                switch section {
                case .loading(let message): ProgressView(message)
                case .connection: connectionCard(message: layout.connectionMessage)
                case .accessGuide: HealthAccessPanel()
                case .retry(let message):
                    Label(message, systemImage: "exclamationmark.circle").font(.body).foregroundStyle(HealthStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                case .quickRecords: QuickRecordCard()
                case .state: DailyStateCard(state: cards.state, message: cards.stateMessage)
                case .baseline:
                    BaselineCard(days: cards.report.baselineDays, message: cards.baselineMessage) {
                        model.todayCardPreferences.setVisible(false, for: .baseline)
                    }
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

    private func connectionCard(message: String) -> some View {
        HealthCard {
            VStack(alignment: .leading, spacing: HealthDesignTokens.cardSpacing) {
                CardHeading(title: TodayLayout.connectionTitle, symbol: "heart.fill", color: HealthStyle.rose)
                Text(message).font(.body).foregroundStyle(HealthStyle.muted)
                ReadRequestWarning()
                Button {
                    model.showsReadGuide = true
                } label: {
                    Text(TodayLayout.connectionAction).font(.headline).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: HealthDesignTokens.controlHeight)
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

    var body: some View {
        VStack(alignment: .leading, spacing: HealthDesignTokens.sectionSpacing) {
            heading("身体指标", note: "最新采样 · 周趋势或参考刻度")
            grid(HealthMetric.bodyMetrics, bodyCards: true)
            heading("更多记录", note: "今日汇总自零点起算").padding(.top, HealthDesignTokens.cardSpacing)
            grid(HealthMetric.otherMetrics, bodyCards: false)
        }
        .buttonStyle(.plain)
    }

    private func heading(_ title: String, note: String) -> some View {
        CardRow {
            Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
        } trailing: {
            Text(note).font(.subheadline).foregroundStyle(HealthStyle.muted)
        }
        .padding(.horizontal, 3)
    }

    private func grid(_ metrics: [HealthMetric], bodyCards: Bool) -> some View {
        LazyVGrid(columns: DashboardLayout(typeSize: typeSize).metricColumns, spacing: HealthDesignTokens.cardSpacing) {
            ForEach(metrics) { metric in
                let pending = cards.pendingReadIDs.contains(metric.id)
                NavigationLink(value: DashboardRoute(metric: metric)) {
                    let snapshot = pending ? nil : cards.readings.snapshots[metric.id]
                    let placeholder = cards.metricPlaceholder(for: metric)
                    if bodyCards {
                        BodyMetricCard(metric: metric, snapshot: snapshot, history: pending ? nil : cards.readings.dashboard?.history[metric.id],
                                       placeholder: placeholder, canOpen: cards.access == .requested && !pending)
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
