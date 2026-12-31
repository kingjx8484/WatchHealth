import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class TodayCardsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_720_008_000)
    private var day: DashboardDay { DashboardDay(at: now) }

    private func readings(_ dashboard: Dashboard? = Dashboard()) -> TodayReadings {
        var result = TodayReadings()
        result.prepare(for: day, access: .requested)
        result.dashboard = dashboard
        return result
    }

    private func quantity(_ value: Double, _ unit: MetricUnit) -> MetricSnapshot {
        MetricSnapshot(latest: .empty, today: .value(.quantity(value, unit)))
    }

    private func cards(_ data: TodayReadings, access: HealthAccess = .requested,
                       refreshing: Bool = false, counts: CheckIns = CheckIns()) -> TodayCards {
        TodayCards(readings: data, day: day, access: access, refreshing: refreshing, counts: counts)
    }

    func testPendingSleepExplainsSummaryWithoutHidingReadableSteps() {
        var data = readings()
        data.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = quantity(500, .steps)
        let view = TodayCards(readings: data, day: day, access: .requested, refreshing: false, counts: CheckIns(),
                              pendingReadIDs: [HealthMetric.sleep.id])
        XCTAssertEqual(view.habits.steps.value, 500)
        XCTAssertEqual(view.recoveryMessage, "睡眠记录待授权。")
        XCTAssertEqual(view.stateMessage, view.recoveryMessage)
        XCTAssertEqual(view.sleepCaption, view.recoveryMessage)
        XCTAssertEqual(view.metricPlaceholder(for: .sleep), "等待授权")
        XCTAssertTrue(view.habitNote?.contains("待授权") == true)
        XCTAssertFalse(view.showsBuilding)
    }

    func testPendingActivitySummaryOnlyBlocksHabitsWhenExerciseFallbackIsMissing() {
        var data = readings()
        let exercise = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        let pending: Set<String> = [HKObjectType.activitySummaryType().identifier]
        func view() -> TodayCards {
            TodayCards(readings: data, day: day, access: .requested, refreshing: false, counts: CheckIns(), pendingReadIDs: pending)
        }
        data.snapshots[exercise] = MetricSnapshot(latest: .empty, today: .empty)
        XCTAssertTrue(view().habitNote?.contains("待授权") == true)
        XCTAssertNil(view().habits.exercise.value)
        data.snapshots[exercise] = MetricSnapshot(latest: .empty, today: .failed)
        for note in [view().habitNote, view().activityNote] {
            XCTAssertTrue(note?.contains("待授权") == true)
            XCTAssertTrue(note?.contains("读取失败") == true)
        }
        data.snapshots[exercise] = quantity(0, .minutes)
        XCTAssertEqual(view().habits.exercise.value, 0)
        XCTAssertFalse(view().habitNote?.contains("待授权") == true)
        XCTAssertTrue(view().activityNote?.contains("待授权") == true)
    }

    func testRestingPermissionOnlyBlocksStateNotRecovery() {
        var data = populated()
        let identifier = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        data.snapshots[identifier] = MetricSnapshot(latest: .empty, today: .empty)
        let view = TodayCards(readings: data, day: day, access: .requested, refreshing: false, counts: CheckIns(),
                              pendingReadIDs: [identifier])
        XCTAssertNil(view.state)
        XCTAssertEqual(view.stateMessage, "静息心率待授权。")
        XCTAssertNotNil(view.report.score)
        XCTAssertEqual(view.recoveryMessage, cards(data).recoveryMessage)
        XCTAssertFalse(cards(data).stateMessage.contains("待授权"))
    }

    func testUnrelatedPendingTypeDoesNotReplaceFailureOrEmptySleepMessage() {
        for dashboard in [Dashboard(), Dashboard(failedRecovery: [HealthMetric.sleep.id])] {
            let data = readings(dashboard)
            let view = TodayCards(readings: data, day: day, access: .requested, refreshing: false, counts: CheckIns(),
                                  pendingReadIDs: [HKQuantityTypeIdentifier.bodyMass.rawValue])
            XCTAssertEqual(view.recoveryMessage, cards(data).recoveryMessage)
            XCTAssertEqual(view.recoveryMessage.contains("失败"), !dashboard.failedRecovery.isEmpty)
            XCTAssertFalse(view.baselineMessage.contains("待授权"))
        }
    }

    private func populated() -> TodayReadings {
        let current = NightReading(hrv: 55, heartRate: 58, seconds: 28800, restorativeShare: 0.4)
        let older = Array(repeating: NightReading(hrv: 50, heartRate: 60), count: 14)
        let report = RecoveryReport(newestFirst: [current] + older)
        let prior = MetricTrend.Point(day: day.start.addingTimeInterval(-1), value: 60, minimum: nil, maximum: nil, series: 0)
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        let history = MetricHistory(points: [prior], at: now, calendar: .current, positiveOnly: true)
        let activity = ActivityReadings(calories: 200, minutes: 35, hours: 4)
        var data = readings(Dashboard(recovery: report, history: [resting: history], activity: activity))
        data.snapshots[resting] = quantity(60, .perMinute)
        data.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = quantity(9000, .steps)
        data.snapshots[HKQuantityTypeIdentifier.timeInDaylight.rawValue] = quantity(30, .minutes)
        return data
    }

    func testQuickRecordsFollowSummaryAndOnlyRetryPrecedesThemOnSyncFailure() {
        var data = populated()
        data.dashboard?.recovery = RecoveryReport()
        let view = cards(data)
        let normal = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil)
        XCTAssertTrue(normal.showsSummary)
        XCTAssertEqual(normal.sections, [.quickRecords, .state, .baseline, .habits, .activity, .metrics])
        let failed = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: "下拉重试")
        XCTAssertEqual(failed.sections, [.retry("下拉重试")] + normal.sections)
        let dismissed = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil,
                                    preferences: TodayCardPreferences(hidden: [.baseline]))
        XCTAssertEqual(dismissed.sections, [.quickRecords, .state, .habits, .activity, .metrics])
    }

    func testTodayCardMovesRespectBothEndsAndUpdateTheRenderedOrder() {
        var preferences = TodayCardPreferences()
        preferences.move(.quickRecords, up: true)
        preferences.move(.metrics, up: false)
        XCTAssertEqual(preferences.order, [.quickRecords, .state, .baseline, .habits, .activity, .metrics])
        preferences.move(.state, up: true)
        preferences.move(.activity, up: false)
        let layout = TodayLayout(cards: cards(populated()), hasPendingTypes: false, syncMessage: nil, preferences: preferences)
        XCTAssertEqual(layout.sections, [.state, .quickRecords, .habits, .metrics, .activity])
    }

    func testShowingHiddenTodayCardRestoresItsPositionButNotACompletedBaseline() {
        var preferences = TodayCardPreferences(order: [.activity, .metrics, .baseline])
        preferences.setVisible(false, for: .metrics)
        let view = cards(populated())
        let hidden = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil, preferences: preferences)
        XCTAssertEqual(hidden.sections, [.activity, .quickRecords, .state, .habits])
        preferences.setVisible(true, for: .metrics)
        let shown = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil, preferences: preferences)
        XCTAssertEqual(shown.sections, [.activity, .metrics, .quickRecords, .state, .habits])
    }

    func testEveryVisibilityCombinationPreservesCustomOrderWhileBaselineIsBuilding() {
        var data = populated()
        data.dashboard?.recovery = RecoveryReport()
        let view = cards(data)
        let pairs: [(TodayCard, TodayLayout.Section)] = [
            (.activity, .activity), (.habits, .habits), (.baseline, .baseline),
            (.metrics, .metrics), (.quickRecords, .quickRecords), (.state, .state)
        ]
        let order = pairs.map { $0.0 }
        var preferences = TodayCardPreferences(order: order)
        for mask in 0..<(1 << pairs.count) {
            var expected: [TodayLayout.Section] = []
            for (index, pair) in pairs.enumerated() {
                let visible = (mask & (1 << index)) != 0
                preferences.setVisible(visible, for: pair.0)
                if visible { expected.append(pair.1) }
            }
            let layout = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil, preferences: preferences)
            XCTAssertEqual(layout.sections, expected, "显示组合：\(mask)")
            XCTAssertEqual(preferences.order, order)
            XCTAssertTrue(layout.showsSummary)
        }
    }

    func testMovingHiddenMetricsPersistsAndRestoresTheAccessGuideAtTheNewPosition() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var preferences = TodayCardPreferences(order: [.habits, .metrics, .activity], hidden: [.metrics, .state])
        preferences.move(.metrics, up: false)
        preferences.save(to: defaults)
        var restored = TodayCardPreferences.load(from: defaults)
        XCTAssertEqual(restored.order, [.habits, .activity, .metrics, .quickRecords, .state, .baseline])
        let view = cards(populated())
        let hidden = TodayLayout(cards: view, hasPendingTypes: true, syncMessage: nil, preferences: restored)
        XCTAssertEqual(hidden.sections, [.accessGuide, .habits, .activity, .quickRecords])
        restored.setVisible(true, for: .metrics)
        restored.setVisible(true, for: .metrics)
        XCTAssertEqual(restored.hidden, [.state])
        let shown = TodayLayout(cards: view, hasPendingTypes: true, syncMessage: nil, preferences: restored)
        XCTAssertEqual(shown.sections, [.habits, .activity, .accessGuide, .metrics, .quickRecords])
    }

    func testRestoreTodayCardsResetsOrderAndShowsDismissedBaselineWhileBuilding() {
        var preferences = TodayCardPreferences(order: [.metrics, .activity], hidden: Set(TodayCard.allCases))
        var data = populated()
        data.dashboard?.recovery = RecoveryReport()
        let view = cards(data)
        let hidden = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil, preferences: preferences)
        XCTAssertTrue(hidden.showsSummary)
        XCTAssertTrue(hidden.sections.isEmpty)
        preferences.restoreDefaults()
        let restored = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil, preferences: preferences)
        XCTAssertEqual(restored.sections, [.quickRecords, .state, .baseline, .habits, .activity, .metrics])
    }

    func testTodayCardStoragePreservesLegacyDismissalUntilExplicitRestore() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(TodayCardPreferences.load(from: defaults), TodayCardPreferences())
        defaults.set(true, forKey: "WatchHealth.baselineDismissed")
        var preferences = TodayCardPreferences.load(from: defaults)
        XCTAssertEqual(preferences, TodayCardPreferences(hidden: [.baseline]))
        preferences.move(.state, up: true)
        preferences.setVisible(false, for: .activity)
        preferences.save(to: defaults)
        XCTAssertEqual(TodayCardPreferences.load(from: defaults), preferences)
        preferences.restoreDefaults()
        preferences.save(to: defaults)
        XCTAssertEqual(TodayCardPreferences.load(from: defaults), TodayCardPreferences())
    }

    func testStoredTodayCardsDropUnknownAndDuplicateIDsAndAppendMissingCards() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["order": ["activity", "connection", "activity", "obsolete", "habits"],
                      "hidden": ["accessGuide", "retry", "loading", "metrics", "metrics"]], forKey: "WatchHealth.todayCards")
        let preferences = TodayCardPreferences.load(from: defaults)
        XCTAssertEqual(preferences.order, [.activity, .habits, .quickRecords, .state, .baseline, .metrics])
        XCTAssertEqual(preferences.hidden, [.metrics])
        let layout = TodayLayout(cards: cards(populated()), hasPendingTypes: true, syncMessage: "下拉重试", preferences: preferences)
        XCTAssertEqual(layout.sections, [.retry("下拉重试"), .accessGuide, .activity, .habits, .quickRecords, .state])
    }

    func testIncompleteCardStorageFallsBackToLegacyDismissalButExplicitEmptyListsOverrideIt() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "WatchHealth.baselineDismissed")
        let incomplete: [[String: Any]] = [
            ["order": ["metrics"]], ["hidden": ["activity"]], ["order": ["state"], "hidden": [1]]
        ]
        for stored in incomplete {
            defaults.set(stored, forKey: "WatchHealth.todayCards")
            XCTAssertEqual(TodayCardPreferences.load(from: defaults), TodayCardPreferences(hidden: [.baseline]))
        }
        let empty: [String: [String]] = ["order": [], "hidden": []]
        defaults.set(empty, forKey: "WatchHealth.todayCards")
        XCTAssertEqual(TodayCardPreferences.load(from: defaults), TodayCardPreferences())
    }

    func testHidingAllTodayCardsCannotRemoveFirstRequestLoadingOrFailureGuidance() {
        let preferences = TodayCardPreferences(hidden: Set(TodayCard.allCases))
        func sections(_ access: HealthAccess, pending: Bool = false) -> [TodayLayout.Section] {
            let view = cards(readings(), access: access)
            let layout = TodayLayout(cards: view, hasPendingTypes: pending, syncMessage: "旧同步提示", preferences: preferences)
            XCTAssertFalse(layout.showsSummary)
            return layout.sections
        }
        XCTAssertEqual(sections(.checking), [.loading("正在检查读取权限…")])
        XCTAssertEqual(sections(.needsRequest), [.connection])
        XCTAssertEqual(sections(.requested, pending: true), [.accessGuide])
        for access in [HealthAccess.failed, .unavailable, .requested] {
            XCTAssertEqual(sections(access), [.accessGuide])
        }
    }

    func testPendingAccessAndSyncRetryStayAheadOfMovedOrHiddenMetrics() {
        var preferences = TodayCardPreferences(order: [.metrics])
        let view = cards(populated())
        let moved = TodayLayout(cards: view, hasPendingTypes: true, syncMessage: "下拉重试", preferences: preferences)
        XCTAssertEqual(moved.sections, [.retry("下拉重试"), .accessGuide, .metrics, .quickRecords, .state, .habits, .activity])
        for card in TodayCard.allCases { preferences.setVisible(false, for: card) }
        let hidden = TodayLayout(cards: view, hasPendingTypes: true, syncMessage: "下拉重试", preferences: preferences)
        XCTAssertTrue(hidden.showsSummary)
        XCTAssertEqual(hidden.sections, [.retry("下拉重试"), .accessGuide])
    }

    func testHiddenCardsCannotMaskPartialReadFailureOrDuplicatePendingGuide() {
        var data = populated()
        data.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .failed)
        let preferences = TodayCardPreferences(hidden: Set(TodayCard.allCases))
        let failed = TodayLayout(cards: cards(data), hasPendingTypes: false, syncMessage: nil, preferences: preferences)
        XCTAssertEqual(failed.sections, [.retry("部分健康记录读取失败，请解锁后下拉重试。")])
        let pending = TodayLayout(cards: cards(data), hasPendingTypes: true, syncMessage: nil, preferences: preferences)
        XCTAssertEqual(pending.sections, [.accessGuide])
    }

    func testHiddenHealthCardRetryWaitsForRefreshWithoutSuppressingSyncFailure() {
        var data = populated()
        data.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .failed)
        let hidden = TodayCardPreferences(hidden: [.metrics])
        let syncing = TodayLayout(cards: cards(data, refreshing: true), hasPendingTypes: false,
                                  syncMessage: "同步失败", preferences: hidden)
        let finished = TodayLayout(cards: cards(data), hasPendingTypes: false, syncMessage: "同步失败", preferences: hidden)
        XCTAssertEqual(syncing.sections, [.retry("同步失败"), .quickRecords, .state, .habits, .activity])
        XCTAssertEqual(finished.sections, [.retry("同步失败"), .retry("部分健康记录读取失败，请解锁后下拉重试。"),
                                           .quickRecords, .state, .habits, .activity])
        let onlyLocal = TodayLayout(cards: cards(data), hasPendingTypes: false, syncMessage: nil,
                                    preferences: TodayCardPreferences(hidden: [.quickRecords]))
        XCTAssertEqual(onlyLocal.sections, [.state, .habits, .activity, .metrics])
    }

    func testUnavailableLocalLogKeepsRetryInPlaceOfHiddenQuickRecords() {
        let preferences = TodayCardPreferences(hidden: Set(TodayCard.allCases))
        for access in [HealthAccess.needsRequest, .requested] {
            let view = TodayCards(readings: populated(), day: day, access: access, refreshing: false, counts: nil)
            let layout = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil, preferences: preferences)
            XCTAssertEqual(layout.sections, access == .requested ? [.quickRecords] : [.connection, .quickRecords])
        }
    }

    func testConnectionOnlyOffersQuickRecordsWhenVisibleAndAvailable() {
        let hidden = TodayCardPreferences(hidden: [.quickRecords])
        let unavailable = TodayCards(readings: readings(), day: day, access: .needsRequest, refreshing: false, counts: nil)
        let failed = TodayLayout(cards: unavailable, hasPendingTypes: false, syncMessage: nil)
        let suppressed = TodayLayout(cards: cards(readings(), access: .needsRequest), hasPendingTypes: false,
                                     syncMessage: nil, preferences: hidden)
        XCTAssertEqual(failed.sections, [.connection, .quickRecords])
        XCTAssertEqual(suppressed.sections, [.connection])
        XCTAssertEqual(failed.connectionMessage, "读取你允许的记录，用于展示恢复和活动。")
        XCTAssertEqual(suppressed.connectionMessage, failed.connectionMessage)
    }

    func testEmptyReportShowsOnlyCurrentDeliveryFailureEvenWithAllCardsHidden() {
        let message = "已停止监听，系统投递尚未完全关闭，下拉可重试。"
        let hidden = TodayCardPreferences(hidden: Set(TodayCard.allCases))
        func layout(_ view: TodayCards, _ retry: String?, _ preferences: TodayCardPreferences) -> TodayLayout {
            TodayLayout(cards: view, hasPendingTypes: false, syncMessage: "旧同步提示",
                        deliveryRetryMessage: retry, preferences: preferences)
        }
        let finished = cards(readings())
        XCTAssertEqual(layout(finished, message, TodayCardPreferences()).sections, [.retry(message), .accessGuide, .quickRecords])
        XCTAssertEqual(layout(finished, message, hidden).sections, [.retry(message), .accessGuide])
        XCTAssertEqual(layout(finished, nil, hidden).sections, [.accessGuide])
        for view in [cards(readings(), access: .checking), cards(readings(), access: .needsRequest),
                     cards(readings(nil)), cards(readings(), refreshing: true)] {
            XCTAssertFalse(layout(view, message, hidden).sections.contains(.retry(message)))
        }
        var zero = readings()
        zero.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = quantity(0, .steps)
        let visible = TodayLayout(cards: cards(zero), hasPendingTypes: false, syncMessage: nil,
                                  deliveryRetryMessage: message, preferences: hidden)
        XCTAssertTrue(visible.showsSummary)
        XCTAssertEqual(visible.sections, [.retry(message)])
    }

    func testHiddenCardsKeepDeliveryAndReadRetryIndependentDuringPartialAuthorization() throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var background = BackgroundPreference(from: defaults)
        background.setEnabled(true, in: defaults)
        let pending = HKQuantityTypeIdentifier.stepCount.rawValue
        let delivery = background.message(access: .requested, retry: .enable, hasSyncFailures: true,
                                          pendingReadIDs: [pending])
        XCTAssertTrue(delivery.contains("未能全部启用"))
        let hidden = TodayCardPreferences(hidden: Set(TodayCard.allCases))
        var data = readings(Dashboard(failedRecovery: [HealthMetric.sleep.id]))
        func layout(_ retry: String?) -> TodayLayout {
            TodayLayout(cards: cards(data), hasPendingTypes: true, syncMessage: "旧同步提示",
                        deliveryRetryMessage: retry, preferences: hidden)
        }
        func guide() -> AuthorizationState {
            AuthorizationState(access: .requested, readings: data, isRefreshing: false, hasPendingTypes: true)
        }
        XCTAssertEqual(layout(delivery).sections, [.retry(delivery), .accessGuide])
        XCTAssertTrue(guide().showsReadRetry && guide().requestsAuthorization)
        XCTAssertEqual(layout(nil).sections, [.accessGuide])
        XCTAssertTrue(guide().showsReadRetry)
        data.dashboard = Dashboard()
        XCTAssertFalse(guide().showsReadRetry)
        XCTAssertTrue(guide().showsManagement && guide().requestsAuthorization)
        XCTAssertEqual(layout(delivery).sections, [.retry(delivery), .accessGuide])
    }

    func testFirstRequestHasOneConnectionCardBeforeLocalActions() {
        for access in [HealthAccess.needsRequest, .requested] {
            let view = cards(readings(), access: access, counts: CheckIns(cups: 1, breaths: 2))
            let layout = TodayLayout(cards: view, hasPendingTypes: access == .requested, syncMessage: "旧同步提示")
            XCTAssertFalse(layout.showsSummary)
            XCTAssertEqual(layout.sections, access == .requested ? [.accessGuide, .quickRecords] : [.connection, .quickRecords])
            XCTAssertEqual(layout.connectionMessage, "读取你允许的记录，用于展示恢复和活动。喝水、慢呼吸可直接使用。")
        }
        XCTAssertEqual(TodayLayout.connectionTitle, "连接健康数据")
        XCTAssertEqual(TodayLayout.connectionAction, "选择读取项目")
    }

    func testCheckingAndWaitingForDashboardHaveOneLoadingPromptAndNoOldSummary() {
        let checking = TodayLayout(cards: cards(populated(), access: .checking, refreshing: true),
                                   hasPendingTypes: false, syncMessage: nil)
        XCTAssertFalse(checking.showsSummary)
        XCTAssertEqual(checking.sections, [.loading("正在检查读取权限…"), .quickRecords])
        for view in [cards(readings(nil)), cards(readings(), refreshing: true)] {
            let loading = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil)
            XCTAssertEqual(loading.sections, [.loading("正在读取健康记录…"), .quickRecords])
        }
    }

    func testUnavailableDeviceHasNoRequestAndEmptyReadDoesNotImplyDenial() {
        for access in [HealthAccess.unavailable, .requested, .failed] {
            let view = cards(readings(), access: access)
            let layout = TodayLayout(cards: view, hasPendingTypes: false, syncMessage: nil)
            XCTAssertFalse(layout.showsSummary)
            XCTAssertEqual(layout.sections, [.accessGuide, .quickRecords])
            let state = AuthorizationState(access: access, readings: view.readings, isRefreshing: false, hasPendingTypes: false)
            if access == .unavailable { XCTAssertFalse(state.canRequest) }
            if access == .requested {
                XCTAssertTrue(state.message.contains("未读到记录"))
                XCTAssertFalse(state.message.contains("拒绝"))
            }
        }
    }

    func testPartialAuthorizationKeepsReadableZeroAndPlacesGuideAfterActivity() {
        var data = readings(nil)
        data.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = quantity(0, .steps)
        let view = cards(data, refreshing: true)
        let layout = TodayLayout(cards: view, hasPendingTypes: true, syncMessage: nil,
                                 preferences: TodayCardPreferences(hidden: [.baseline]))
        XCTAssertTrue(layout.showsSummary)
        XCTAssertEqual(view.habits.steps.value, 0)
        XCTAssertEqual(layout.sections, [.quickRecords, .state, .habits, .activity, .accessGuide, .metrics])
    }

    func testSleepOrActivityReportBeforeSnapshotsDoesNotFallBackToConnectionCard() throws {
        let dashboard = try XCTUnwrap(populated().dashboard)
        for report in [Dashboard(recovery: dashboard.recovery), Dashboard(activity: ActivityReadings(hours: 0)),
                       Dashboard(history: dashboard.history)] {
            let layout = TodayLayout(cards: cards(readings(report), refreshing: true), hasPendingTypes: true,
                                     syncMessage: nil)
            XCTAssertTrue(layout.showsSummary)
            XCTAssertEqual(layout.sections.first, .quickRecords)
            XCTAssertFalse(layout.sections.contains(.connection))
        }
    }

    func testChangingSleepGoalUpdatesHabitButNotRecoveryScore() {
        let data = populated()
        var goals = DailyGoals()
        goals[.sleep] = 510
        let adjusted = TodayCards(readings: data, day: day, access: .requested, refreshing: false,
                                  counts: CheckIns(), goals: goals)
        XCTAssertEqual(adjusted.habits.sleep.goal, 8.5)
        XCTAssertFalse(adjusted.habits.sleep.achieved)
        XCTAssertEqual(adjusted.report.score, cards(data).report.score)
    }

    func testSleepComparisonUsesPrior28SlotsNotTheGoalOrCurrentNight() {
        let today = NightReading(seconds: 8 * 3600, restorativeShare: 0.25)
        let missing = Array(repeating: NightReading(), count: 26)
        let history = [NightReading(seconds: 6 * 3600)] + missing + [NightReading(seconds: 7 * 3600)]
        let report = RecoveryReport(newestFirst: [today] + history + [NightReading(seconds: 12 * 3600)])
        XCTAssertEqual(report.sleepBaselineSeconds, 23_400)
        XCTAssertEqual(report.sleepDifferenceMinutes, 90)
        let view = cards(readings(Dashboard(recovery: report)))
        XCTAssertEqual(view.sleepComparison, "较基线 +90分钟")
        XCTAssertEqual(view.sleepCaption, "深睡和快速眼动 25%")
        XCTAssertNil(cards(readings()).sleepComparison)
        let only = cards(readings(Dashboard(recovery: RecoveryReport(newestFirst: [today]))))
        XCTAssertEqual(only.sleepComparison, "时长基线建立中")
        let full = RecoveryReport(newestFirst: [today] + Array(repeating: NightReading(seconds: 9 * 3600), count: 28))
        XCTAssertEqual(full.sleepDifferenceMinutes, -60)
    }

    func testExerciseUsesOneReadingButRetainsSeparateGoals() {
        for old in [0.0, 10] {
            var data = readings(Dashboard(activity: ActivityReadings(minutes: 40, minuteGoal: 50)))
            data.snapshots[HKQuantityTypeIdentifier.appleExerciseTime.rawValue] = quantity(old, .minutes)
            let view = cards(data)
            XCTAssertEqual(view.habits.exercise.value, 40)
            XCTAssertEqual(view.habits.exercise.value, view.rings.exercise.value)
            XCTAssertTrue(view.habits.exercise.achieved)
            XCTAssertFalse(view.rings.exercise.achieved)
            data.dashboard?.activity.minutes = nil
            XCTAssertEqual(cards(data).habits.exercise.value, old)
            XCTAssertEqual(cards(data).rings.exercise.value, old)
        }
    }

    func testActivitySummaryAndStandSamplesCountSeparatelyFromSnapshots() {
        var data = readings(Dashboard(activity: ActivityReadings(hours: 0, standFromSamples: true)))
        data.snapshots[HKQuantityTypeIdentifier.heartRate.rawValue] = quantity(62, .perMinute)
        XCTAssertEqual(data.readableCount, 2)
        data.dashboard?.activity.minutes = 10
        XCTAssertEqual(data.readableCount, 3)
        data.dashboard?.activity.standFromSamples = false
        XCTAssertEqual(data.readableCount, 2)
        data.dashboard?.activity = ActivityReadings()
        XCTAssertEqual(data.readableCount, 1)
        data.snapshots[HKQuantityTypeIdentifier.appleExerciseTime.rawValue] = quantity(20, .minutes)
        data.dashboard?.activity = ActivityReadings(calories: 100, minutes: 20, hours: 1)
        XCTAssertEqual(data.readableCount, 3)
    }

    func testPartialArrivalAndFailedDailyTotalsDoNotLookEmpty() throws {
        var data = populated()
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        data.snapshots[resting] = nil
        XCTAssertTrue(cards(data, refreshing: true).stateMessage.contains("正在读取"))
        data.dashboard = Dashboard(activity: ActivityReadings(hours: 1))
        let loading = cards(data, refreshing: true)
        XCTAssertTrue(loading.activityNote?.contains("正在读取") == true)
        XCTAssertTrue(loading.habitNote?.contains("正在读取") == true)

        let identifier = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        let metric = try XCTUnwrap(HealthMetric.activity.first { $0.id == identifier })
        let latest = MetricSample(id: UUID(), value: .quantity(5, .minutes), endDate: now, sourceName: "手表")
        let snapshot = MetricSnapshot(latest: .value(latest), today: .failed)
        data.snapshots[identifier] = snapshot
        XCTAssertTrue(snapshot.hasReadableData)
        XCTAssertTrue(MetricFormatter.summary(snapshot.today, for: metric).contains("失败"))
        XCTAssertTrue(cards(data).habitNote?.contains("失败") == true)
        XCTAssertTrue(cards(data).activityNote?.contains("失败") == true)
        data.dashboard?.activity.minutes = 0
        XCTAssertEqual(cards(data).habits.exercise.value, 0)
        XCTAssertFalse(cards(data).habitNote?.contains("失败") == true)
        XCTAssertFalse(cards(data).activityNote?.contains("失败") == true)
        data.snapshots[HKQuantityTypeIdentifier.activeEnergyBurned.rawValue] = MetricSnapshot(latest: .empty, today: .failed)
        XCTAssertTrue(cards(data).activityNote?.contains("失败") == true)
        data.dashboard?.activity.usesMoveTime = true
        XCTAssertFalse(cards(data).activityNote?.contains("失败") == true)
    }

    func testDashboardDistinguishesLoadingFailureAndEmptyHistory() throws {
        let identifier = HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue
        let metric = try XCTUnwrap(HealthMetric.bodyMetrics.first { $0.id == identifier })
        XCTAssertEqual(cards(readings(nil)).historyMessage(for: metric), "正在读取趋势…")
        XCTAssertEqual(cards(readings()).historyMessage(for: metric), "近 7 天暂无记录")
        let night = NightReading(seconds: 25200, restorativeShare: 0.25)
        var data = readings(Dashboard(recovery: RecoveryReport(newestFirst: [night]),
                                      failedHistory: [identifier], failedRecovery: [identifier]))
        let view = cards(data)
        XCTAssertTrue(view.historyMessage(for: metric)?.contains("失败") == true)
        XCTAssertTrue(view.hrvCaption.contains("失败"))
        XCTAssertTrue(view.recoveryMessage.contains("可用项"))
        XCTAssertNotNil(view.report.score)
        data.dashboard = Dashboard(failedRecovery: [HealthMetric.sleep.id])
        XCTAssertTrue(cards(data).recoveryMessage.contains("失败"))
        data.dashboard = Dashboard(activity: ActivityReadings(summaryFailed: true))
        XCTAssertTrue(cards(data).habitNote?.contains("失败") == true)
        data.dashboard = Dashboard(activity: ActivityReadings(standFailed: true))
        XCTAssertFalse(cards(data).habitNote?.contains("失败") == true)
        XCTAssertTrue(cards(data).activityNote?.contains("失败") == true)
        data.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .failed)
        XCTAssertTrue(cards(data).habitNote?.contains("失败") == true)
        XCTAssertTrue(cards(data).activityNote?.contains("失败") == true)
        for type in [HKQuantityTypeIdentifier.vo2Max, .oxygenSaturation] {
            let scale = try XCTUnwrap(HealthMetric.bodyMetrics.first { $0.id == type.rawValue })
            XCTAssertNil(cards(readings()).historyMessage(for: scale))
        }
    }

    func testOxygenLatestAndTrendFailuresAreIndependentOfMissingBaseline() throws {
        let identifier = HKQuantityTypeIdentifier.oxygenSaturation.rawValue
        let metric = try XCTUnwrap(HealthMetric.bodyMetrics.first { $0.id == identifier })
        let sample = MetricSample(id: UUID(), value: .quantity(0.97, .percent), endDate: now, sourceName: "模拟设备")
        var data = readings(Dashboard(failedHistory: [identifier]))
        data.snapshots[identifier] = MetricSnapshot(latest: .value(sample), today: .empty)
        XCTAssertEqual(cards(data).historyMessage(for: metric), "趋势读取失败，请下拉重试")
        XCTAssertEqual(cards(data).readings.snapshots[identifier]?.latest.payload?.id, sample.id)
        data.dashboard = Dashboard()
        XCTAssertEqual(cards(data).historyMessage(for: metric), "最新值 · 暂无此前 28 天常态")
        let prior = MetricTrend.Point(day: day.start.addingTimeInterval(-1), value: 96, minimum: nil, maximum: nil, series: 0)
        data.dashboard?.history[identifier] = MetricHistory(points: [prior], at: now, calendar: .current)
        XCTAssertEqual(cards(data).historyMessage(for: metric), "最新值 · 此前 28 天常态")
        data.snapshots[identifier] = MetricSnapshot(latest: .failed, today: .empty)
        XCTAssertEqual(cards(data).metricPlaceholder(for: metric), "读取失败，请下拉重试")
        XCTAssertNil(cards(data).historyMessage(for: metric))
    }

    func testMiniChartSummarySkipsMissingDaysAndUsesLastDailyValue() throws {
        let metric = try XCTUnwrap(HealthMetric.bodyMetrics.first { $0.id == HKQuantityTypeIdentifier.heartRate.rawValue })
        let points = [MetricTrend.Point(day: day.start.addingTimeInterval(-86401), value: 72, minimum: nil, maximum: nil, series: 0),
                      MetricTrend.Point(day: day.start, value: 65, minimum: nil, maximum: nil, series: 1)]
        let history = MetricHistory(points: points, at: now, calendar: .current)
        XCTAssertEqual(history.weekSummary(for: metric), "近 7 天有 2 天记录，最近日均值 65 次/分，范围 65 至 72 次/分")
        XCTAssertNil(MetricHistory(points: [], at: now, calendar: .current).weekSummary(for: metric))
    }

    func testPositiveSleepDoesNotRoundToZeroHours() {
        XCTAssertEqual(MetricFormatter.progressValue(GoalProgress(2.0 / 60, goal: 7), digits: 1), "不足0.1")
        XCTAssertEqual(MetricFormatter.trendNumber(10.0 / 3600), "不足 0.01")
        XCTAssertEqual(MetricFormatter.trendNumber(7.5), "7.5")
        XCTAssertEqual(MetricFormatter.trendNumber(nil), "—")
        XCTAssertEqual(MetricFormatter.progressValue(GoalProgress(0, goal: 30)), "0")
        XCTAssertEqual(MetricFormatter.progressValue(GoalProgress(6.99, goal: 7), digits: 1), "不足7")
    }

    func testBlockedAccessHidesEvenPreviouslyLoadedHealthDataButKeepsCheckIns() {
        let data = populated()
        let counts = CheckIns(cups: 1, breaths: 1)
        for access in [HealthAccess.checking, .needsRequest, .unavailable, .failed] {
            let view = cards(data, access: access, counts: counts)
            XCTAssertNil(view.report.score)
            XCTAssertEqual(view.report.baselineDays, 0)
            XCTAssertNil(view.state)
            XCTAssertNil(view.rings.move.value)
            XCTAssertNil(view.habits.steps.value)
            XCTAssertEqual(view.habits.completed, 1)
            XCTAssertTrue(view.readings.snapshots.isEmpty)
            XCTAssertNil(view.readings.dashboard)
            XCTAssertNotNil(view.dashboardMessage)
            if access == .failed { XCTAssertEqual(view.dashboardMessage, "权限检查失败，请下拉重试") }
            XCTAssertNotNil(view.habitNote)
            XCTAssertNotNil(view.activityNote)
            for message in [view.recoveryMessage, view.stateMessage, view.hrvCaption, view.pulseCaption, view.sleepCaption] {
                XCTAssertFalse(message.isEmpty)
            }
        }
        let blocked = cards(data, access: .needsRequest)
        for metric in HealthMetric.all { XCTAssertEqual(blocked.metricPlaceholder(for: metric), "等待授权") }
        XCTAssertEqual(counts.water().value, 250)
        XCTAssertEqual(counts.breathingCaption, "慢呼吸 · 今天 1 次")
    }

    func testLoadingIsDifferentFromFinishedWithoutAnyRecords() {
        let loading = cards(readings(nil), refreshing: true)
        XCTAssertEqual(loading.dashboardMessage, "正在读取…")
        XCTAssertEqual(loading.metricPlaceholder(for: .sleep), "正在读取…")
        let empty = cards(readings())
        XCTAssertNil(empty.dashboardMessage)
        XCTAssertNil(empty.report.score)
        XCTAssertNil(empty.state)
        XCTAssertNil(empty.habits.sleep.value)
        XCTAssertNil(empty.rings.stand.fraction)
        XCTAssertEqual(empty.habits.breathing.value, 0)
        XCTAssertTrue(empty.recoveryMessage.contains("暂无"))
        XCTAssertTrue(empty.hrvCaption.contains("暂无"))
        XCTAssertTrue(empty.pulseCaption.contains("暂无"))
        XCTAssertTrue(empty.sleepCaption.contains("暂无"))
        XCTAssertTrue(empty.habitNote?.contains("暂无") == true)
        XCTAssertTrue(empty.activityNote?.contains("暂无") == true)
        for metric in HealthMetric.all { XCTAssertEqual(empty.metricPlaceholder(for: metric), "暂无可读记录") }
    }

    func testAuthorizationWaitsForDashboardAndSeparatesReadFailuresFromEmptyResults() {
        var data = readings(nil)
        func state(pending: Bool = false) -> AuthorizationState {
            AuthorizationState(access: .requested, readings: data, isRefreshing: false, hasPendingTypes: pending)
        }
        XCTAssertEqual(state().status, "读取中")
        XCTAssertFalse(state().needsGuide)
        XCTAssertEqual(state(pending: true).status, "部分待授权")
        XCTAssertTrue(state(pending: true).canRequest)
        data.dashboard = Dashboard()
        XCTAssertEqual(state().status, "暂无可读记录")
        XCTAssertTrue(state().needsGuide)
        data.dashboard?.activity.standFailed = true
        XCTAssertEqual(state().status, "读取失败")
        XCTAssertTrue(state().message.contains("重试"))
        data.dashboard = Dashboard(failedRecovery: [HealthMetric.sleep.id])
        XCTAssertEqual(state().status, "读取失败")
        data.dashboard = Dashboard()
        data.snapshots[HealthMetric.sleep.id] = MetricSnapshot(latest: .empty, today: .failed)
        XCTAssertEqual(state().status, "读取失败")
        data.snapshots[HKQuantityTypeIdentifier.heartRate.rawValue] = quantity(60, .perMinute)
        XCTAssertTrue(state().connected)
        XCTAssertEqual(state().readableCount, 1)
        XCTAssertTrue(state().message.contains("部分查询失败"))
    }

    func testPartialAccessKeepsManagementAndDistinguishesEmptyFailedAndRealZero() {
        let step = HKQuantityTypeIdentifier.stepCount.rawValue
        var data = readings()
        func state(_ access: HealthAccess = .requested) -> AuthorizationState {
            AuthorizationState(access: access, readings: data, isRefreshing: false, hasPendingTypes: true)
        }
        data.snapshots[step] = MetricSnapshot(latest: .empty, today: .empty)
        XCTAssertTrue(state().message.contains("未读到记录"))
        XCTAssertFalse(state().message.contains("仍可读取"))
        XCTAssertTrue(state().showsManagement && state().requestsAuthorization)
        data.snapshots[step] = MetricSnapshot(latest: .empty, today: .failed)
        XCTAssertTrue(state().message.contains("查询失败"))
        XCTAssertFalse(state().message.contains("未读到记录"))
        XCTAssertTrue(state().showsManagement && state().requestsAuthorization)
        data.snapshots[step] = quantity(0, .steps)
        XCTAssertTrue(state().message.contains("读到 1 种"))
        XCTAssertTrue(state().showsManagement && state().requestsAuthorization)
        XCTAssertFalse(state(.needsRequest).showsManagement)
        XCTAssertTrue(state(.needsRequest).requestsAuthorization)
        XCTAssertFalse(state(.unavailable).showsManagement || state(.unavailable).canRequest)
    }

    func testAuthorizationAcknowledgesSummaryWithoutInventingReadableTypeCounts() throws {
        let dashboard = try XCTUnwrap(populated().dashboard)
        for report in [Dashboard(recovery: dashboard.recovery), Dashboard(history: dashboard.history)] {
            var data = readings(report)
            func state(pending: Bool, access: HealthAccess = .requested) -> AuthorizationState {
                AuthorizationState(access: access, readings: data, isRefreshing: false, hasPendingTypes: pending)
            }
            XCTAssertEqual(data.readableCount, 0)
            XCTAssertTrue(data.hasReadableContent)
            for pending in [true, false] {
                let guide = state(pending: pending)
                XCTAssertTrue(guide.connected && guide.showsManagement)
                XCTAssertEqual(guide.requestsAuthorization, pending)
                XCTAssertTrue(guide.message.contains("读到健康摘要"))
                XCTAssertFalse(guide.message.contains("未读到记录") || guide.message.contains("0 种"))
            }
            data.snapshots[HealthMetric.sleep.id] = MetricSnapshot(latest: .failed, today: .empty)
            let partial = state(pending: true)
            XCTAssertTrue(partial.message.contains("读到健康摘要") && partial.message.contains("查询失败"))
            XCTAssertTrue(partial.showsReadRetry && partial.requestsAuthorization)
            XCTAssertFalse(state(pending: true, access: .unavailable).connected)
            data.prepare(for: day, access: .requested)
            XCTAssertFalse(state(pending: true).connected)
        }
    }

    func testSummaryOnlyGuideRecoversFromFailedSnapshotToRealZeroWithoutRequestingAccess() throws {
        let report = try XCTUnwrap(populated().dashboard)
        var data = readings(Dashboard(history: report.history))
        let step = HKQuantityTypeIdentifier.stepCount.rawValue
        func state() -> AuthorizationState {
            AuthorizationState(access: .requested, readings: data, isRefreshing: false, hasPendingTypes: false)
        }
        XCTAssertEqual(state().status, "已读到摘要")
        XCTAssertTrue(state().needsGuide && state().showsManagement)
        data.snapshots[step] = MetricSnapshot(latest: .empty, today: .failed)
        let failure = state()
        XCTAssertEqual(failure.status, "部分读取失败")
        XCTAssertTrue(failure.showsReadRetry)
        XCTAssertFalse(failure.requestsAuthorization || failure.message.contains("下拉"))
        data.snapshots[step] = quantity(0, .steps)
        let recovered = state()
        XCTAssertEqual(recovered.readableCount, 1)
        XCTAssertEqual(recovered.status, "已连接")
        XCTAssertFalse(recovered.showsReadRetry || recovered.needsGuide || recovered.hasSummaryOnly)
        XCTAssertTrue(recovered.message.contains("读到 1 种"))
        XCTAssertEqual(cards(data).habits.steps.value, 0)
    }

    func testReadRetryIsSeparateFromRequestAndDisappearsAfterSuccessfulRead() {
        var data = readings(Dashboard(failedRecovery: [HealthMetric.sleep.id]))
        func state(_ refreshing: Bool = false) -> AuthorizationState {
            AuthorizationState(access: .requested, readings: data, isRefreshing: refreshing, hasPendingTypes: true)
        }
        XCTAssertTrue(state().showsReadRetry)
        XCTAssertTrue(state().requestsAuthorization)
        XCTAssertFalse(state().message.contains("下拉"))
        XCTAssertFalse(state(true).showsReadRetry)
        data.dashboard = Dashboard()
        XCTAssertFalse(state().showsReadRetry)
        XCTAssertTrue(state().requestsAuthorization)
    }

    func testMixedPendingAndFailedReadDoesNotHideRetryBehindFirstConnection() {
        let data = readings(Dashboard(failedRecovery: [HealthMetric.sleep.id]))
        let state = AuthorizationState(access: .requested, readings: data, isRefreshing: false, hasPendingTypes: true)
        XCTAssertEqual(state.status, "部分读取失败")
        XCTAssertTrue(state.message.contains("待授权"))
        XCTAssertTrue(state.message.contains("重试"))
        XCTAssertTrue(state.requestsAuthorization)
        let layout = TodayLayout(cards: cards(data), hasPendingTypes: true, syncMessage: nil)
        XCTAssertEqual(layout.sections, [.accessGuide, .quickRecords])
    }

    func testAuthorizationDuringRefreshAndUnavailableDeviceCannotReusePreviousResults() {
        var data = populated()
        data.dashboard?.activity.standFailed = true
        let unavailable = AuthorizationState(access: .unavailable, readings: data, isRefreshing: false, hasPendingTypes: true)
        XCTAssertEqual(unavailable.readableCount, 0)
        XCTAssertFalse(unavailable.hasReadFailures)
        XCTAssertFalse(unavailable.canRequest)
        XCTAssertFalse(unavailable.hasPendingTypes)
        data.prepare(for: day, access: .requested)
        let refreshing = AuthorizationState(access: .requested, readings: data, isRefreshing: true, hasPendingTypes: false)
        XCTAssertEqual(refreshing.status, "读取中")
        XCTAssertFalse(refreshing.connected)
        data.dashboard = Dashboard()
        let empty = AuthorizationState(access: .requested, readings: data, isRefreshing: false, hasPendingTypes: false)
        XCTAssertEqual(empty.status, "暂无可读记录")
        XCTAssertFalse(empty.hasReadFailures)
    }

    func testOneNightDisplaysActualValuesWithoutInventingComparisons() {
        let night = NightReading(hrv: 42, seconds: 21600, restorativeShare: 0.2)
        let view = cards(readings(Dashboard(recovery: RecoveryReport(newestFirst: [night]))))
        XCTAssertEqual(view.report.score, 64)
        XCTAssertTrue(view.report.isBuilding)
        XCTAssertEqual(view.hrvCaption, "基线建立中")
        XCTAssertEqual(view.pulseCaption, "暂无睡眠心率")
        XCTAssertEqual(view.sleepCaption, "深睡和快速眼动 20%")
        XCTAssertEqual(view.habits.sleep.value, 6)
        XCTAssertNil(view.state)
        XCTAssertTrue(view.stateMessage.contains("基线"))
    }

    func testPartialActivityAndHabitDataDistinguishZeroFromMissing() {
        var data = readings(Dashboard(activity: ActivityReadings(minutes: 35)))
        data.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = quantity(0, .steps)
        data.snapshots[HKQuantityTypeIdentifier.activeEnergyBurned.rawValue] = quantity(100, .kilocalories)
        data.snapshots[HKQuantityTypeIdentifier.timeInDaylight.rawValue] = quantity(.nan, .minutes)
        data.snapshots[HKQuantityTypeIdentifier.appleExerciseTime.rawValue] = quantity(-1, .minutes)
        let view = cards(data)
        XCTAssertEqual(view.habits.steps.fraction, 0)
        XCTAssertNil(view.habits.daylight.fraction)
        XCTAssertEqual(view.habits.exercise.value, 35)
        XCTAssertEqual(view.habits.completed, 1)
        XCTAssertEqual(view.rings.move.value, 100)
        XCTAssertNil(view.rings.stand.value)
        XCTAssertNotNil(view.habitNote)
        XCTAssertNotNil(view.activityNote)
    }

    func testLatestFailureDoesNotHideReadableTodayTotal() throws {
        var data = readings()
        let steps = HKQuantityTypeIdentifier.stepCount.rawValue
        data.snapshots[steps] = MetricSnapshot(latest: .failed, today: .value(.quantity(4000, .steps)))
        data.snapshots[HealthMetric.ecg.id] = MetricSnapshot(latest: .empty, today: .value(.recordingCount(2)))
        let view = cards(data)
        XCTAssertEqual(view.habits.steps.fraction, 0.5)
        XCTAssertNil(data.today(.restingHeartRate))
        XCTAssertEqual(view.metricPlaceholder(for: .ecg), "暂无可读记录")
        let metric = try XCTUnwrap(HealthMetric.activity.first { $0.id == steps })
        XCTAssertTrue(view.metricPlaceholder(for: metric).contains("重试"))
    }

    func testBaselineMessagesAndDismissalAcrossAccessAndProgressStates() {
        XCTAssertEqual(cards(populated(), access: .needsRequest).baselineMessage, "等待授权")
        XCTAssertEqual(cards(readings()).baselineMessage, "暂无夜间心率变异性记录")
        let nights = [NightReading(), NightReading(hrv: 52)]
        let partial = cards(readings(Dashboard(recovery: RecoveryReport(newestFirst: nights))))
        XCTAssertEqual(partial.baselineMessage, "已有 1 天记录 / 14 天")
        XCTAssertTrue(partial.showsBaseline(dismissed: false))
        XCTAssertFalse(partial.showsBaseline(dismissed: true))
        XCTAssertFalse(cards(populated()).showsBaseline(dismissed: false))
    }

    func testStateNeedsCurrentRestingRateAndHistoricalReference() {
        var data = populated()
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        data.snapshots[resting] = nil
        XCTAssertNil(cards(data).state)
        XCTAssertTrue(cards(data).stateMessage.contains("今天暂无"))
        data.snapshots[resting] = quantity(60, .perMinute)
        data.dashboard?.history[resting] = nil
        XCTAssertNil(cards(data).state)
        XCTAssertTrue(cards(data).stateMessage.contains("记录不足"))
    }

    func testCompleteDayUsesRestingHistoryAndRemovesMissingDataNotes() {
        let view = cards(populated(), counts: CheckIns(breaths: 1))
        XCTAssertEqual(view.report.score, 89)
        XCTAssertEqual(view.report.baselineDays, 14)
        XCTAssertFalse(view.report.isBuilding)
        XCTAssertEqual(view.state, .great)
        XCTAssertEqual(view.habits.completed, 5)
        XCTAssertNil(view.habitNote)
        XCTAssertNil(view.activityNote)
        XCTAssertTrue(view.hrvCaption.contains("+10%"))
        XCTAssertTrue(view.pulseCaption.contains("2次/分"))
    }

    func testEvenSameDayRequestedStatusCannotRestoreLastSessionsReadings() {
        var data = populated()
        data.prepare(for: day, access: .requested)
        let refreshing = cards(data, refreshing: true)
        XCTAssertNil(refreshing.report.score)
        XCTAssertNil(refreshing.habits.steps.value)
        XCTAssertTrue(data.snapshots.isEmpty)
        XCTAssertFalse(data.accepts(1, current: 2, access: .requested, today: day))
        XCTAssertFalse(data.accepts(2, current: 2, access: .checking, today: day))
        XCTAssertTrue(data.accepts(2, current: 2, access: .requested, today: day))
        data.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .empty)
        XCTAssertFalse(data.snapshots.values.contains(where: \.hasReadableData))
        XCTAssertNil(cards(data).habits.steps.value)
        data.snapshots[HKQuantityTypeIdentifier.restingHeartRate.rawValue] = quantity(62, .perMinute)
        XCTAssertTrue(data.snapshots.values.contains(where: \.hasReadableData))
        XCTAssertNil(cards(data).habits.steps.value)
        data.prepare(for: day, access: .needsRequest)
        XCTAssertNil(data.day)
        XCTAssertNil(data.dashboard)
        XCTAssertTrue(data.snapshots.isEmpty)
    }

    func testLostLiveReadingClearsDerivedReportButKeepsOtherFreshMetrics() {
        for missing in [MetricSnapshot(latest: .empty, today: .empty), MetricSnapshot(latest: .failed, today: .failed)] {
            var data = populated()
            let steps = HKQuantityTypeIdentifier.stepCount.rawValue
            XCTAssertEqual(data.readableCount, 4)
            XCTAssertTrue(data.replace(missing, for: steps))
            XCTAssertNil(data.dashboard)
            XCTAssertNil(cards(data).report.score)
            XCTAssertNil(cards(data).habits.steps.value)
            XCTAssertEqual(data.readableCount, 2)
            XCTAssertEqual(data.today(.restingHeartRate), 60)
            XCTAssertFalse(data.replace(missing, for: steps))
        }
        XCTAssertEqual(readings().readableCount, 0)
        XCTAssertEqual(readings(Dashboard(activity: ActivityReadings(hours: 0))).readableCount, 1)
    }

    func testLosingOnlyLatestSampleInvalidatesReportButKeepsLiveSummary() {
        var data = populated()
        let steps = HKQuantityTypeIdentifier.stepCount.rawValue
        let sample = MetricSample(id: UUID(), value: .quantity(20, .steps), endDate: now, sourceName: "手表")
        data.snapshots[steps] = MetricSnapshot(latest: .value(sample), today: .value(.quantity(9000, .steps)))
        XCTAssertTrue(data.replace(quantity(50, .steps), for: steps))
        XCTAssertEqual(cards(data).habits.steps.value, 50)
        XCTAssertNil(cards(data).report.score)
    }

    func testDetailRejectsStaleGenerationRevisionPeriodAndRetryBeforeNextLoad() {
        let request = "心率:4:1:7:0"
        let response = DetailResponse<Int>(request: request, result: .value(65))
        XCTAssertTrue(response.visible(for: request)?.hasValue == true)
        for next in ["心率:5:1:7:0", "心率:4:2:7:0", "心率:4:1:30:0", "心率:4:1:7:1"] {
            XCTAssertNil(response.visible(for: next))
        }
    }

    func testDateChangeHidesOldReadingsBeforeRefreshAndClearsThemOnPrepare() {
        var data = populated()
        let other = DashboardDay(at: day.start.addingTimeInterval(-1))
        let pending = TodayCards(readings: data, day: other, access: .requested, refreshing: true, counts: CheckIns())
        XCTAssertNil(pending.report.score)
        XCTAssertNil(pending.habits.steps.value)
        XCTAssertNil(pending.rings.move.value)
        data.prepare(for: other, access: .requested)
        XCTAssertEqual(data.day, other)
        XCTAssertNil(data.dashboard)
        XCTAssertTrue(data.snapshots.isEmpty)
    }

    func testReturningToTodayRequestsRefreshOnlyForAnExpiredDayOrZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let local = DashboardDay(at: now, calendar: calendar)
        var data = TodayReadings()
        XCTAssertFalse(data.needsDayRefresh(for: local))
        data.prepare(for: local, access: .requested)
        let same = DashboardDay(at: local.start.addingTimeInterval(86399), calendar: calendar)
        XCTAssertFalse(data.needsDayRefresh(for: same))
        let next = DashboardDay(at: local.start.addingTimeInterval(86400), calendar: calendar)
        XCTAssertTrue(data.needsDayRefresh(for: next))
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        XCTAssertTrue(data.needsDayRefresh(for: DashboardDay(at: now, calendar: calendar)))
    }

    func testEachTabRetainsItsPathAndPoppingTodayLeavesTheReportIntact() {
        let data = populated()
        var navigation = TabNavigation()
        XCTAssertEqual(navigation.selection, .today)
        XCTAssertEqual(AppTab.allCases.count, 4)
        let routes: [AppTab: DashboardRoute] = [
            .today: .metric(HKQuantityTypeIdentifier.heartRate.rawValue), .sleep: .sleep,
            .analysis: .group(.mobility), .settings: .export
        ]
        for tab in AppTab.allCases {
            navigation.selection = tab
            XCTAssertTrue(navigation[tab].isEmpty)
            if let route = routes[tab] { navigation[tab].append(route) }
        }
        for tab in AppTab.allCases.reversed() {
            navigation.selection = tab
            XCTAssertEqual(navigation[tab].last, routes[tab])
        }
        navigation[.today] = []
        XCTAssertTrue(navigation[.today].isEmpty)
        XCTAssertEqual(navigation[.sleep], [.sleep])
        XCTAssertEqual(navigation[.analysis], [.group(.mobility)])
        XCTAssertEqual(navigation[.settings], [.export])
        XCTAssertEqual(cards(data).report.score, 89)
        XCTAssertEqual(cards(data).habits.steps.value, 9000)
    }

    func testSwitchingBetweenNestedDetailsPreservesEachTabsBackStack() {
        var navigation = TabNavigation()
        let recording = DashboardRoute.recording(UUID())
        let steps = DashboardRoute.groupMetric(HKQuantityTypeIdentifier.stepCount.rawValue)
        navigation[.today] = [DashboardRoute(metric: .ecg), recording]
        navigation.selection = .analysis
        navigation[.analysis] = [.group(.mobility), steps]
        navigation.selection = .settings
        navigation[.settings] = [.export]
        navigation.selection = .analysis
        XCTAssertEqual(navigation[.analysis].popLast(), steps)
        XCTAssertEqual(navigation[.analysis], [.group(.mobility)])
        navigation.selection = .today
        XCTAssertEqual(navigation[.today], [.metric(HealthMetric.ecg.id), recording])
        XCTAssertEqual(navigation[.settings], [.export])
        XCTAssertTrue(navigation[.sleep].isEmpty)
    }
}
