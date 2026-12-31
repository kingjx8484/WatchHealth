import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class HealthReadStatusTests: XCTestCase {
    private let pulse = HKQuantityTypeIdentifier.heartRate.rawValue
    private let steps = HKQuantityTypeIdentifier.stepCount.rawValue
    private let summary = HKObjectType.activitySummaryType().identifier
    private let stand = HKCategoryTypeIdentifier.appleStandHour.rawValue
    private let day = DashboardDay(at: Date(timeIntervalSince1970: 1_720_008_000))

    private func readings(_ dashboard: Dashboard? = Dashboard()) -> TodayReadings {
        var data = TodayReadings()
        data.prepare(for: day, access: .requested)
        data.dashboard = dashboard
        return data
    }

    private func items(_ data: TodayReadings, pending: Set<String> = [], refreshing: Bool = false) -> [String: HealthReadStatus.Item] {
        let status = HealthReadStatus(access: .requested, pending: pending, readings: data, isRefreshing: refreshing)
        return Dictionary(uniqueKeysWithValues: status.groups.flatMap(\.items).map { ($0.id, $0) })
    }

    private func guide(_ access: HealthAccess, pending: Set<String> = [], resuming previous: ReadGuide? = nil) -> ReadGuide {
        let status = HealthReadStatus(access: access, pending: pending, readings: readings(), isRefreshing: false)
        return ReadGuide(status: status, resuming: previous)
    }

    func testReadGuideInsertedMiddleStepRequiresReviewOfTheRemainingSuffix() {
        let previous = guide(.requested, pending: [pulse, steps, HealthMetric.ecg.id])
            .choosing(true).choosing(true).choosing(true)
        let changed = guide(.requested, pending: [pulse, HealthMetric.sleep.id, steps, HealthMetric.ecg.id], resuming: previous)
        XCTAssertEqual(changed.index, 1)
        XCTAssertEqual(changed.current?.title, "睡眠")
        XCTAssertEqual(changed.selected.map(\.title), ["身体指标"])
        XCTAssertTrue(changed.requestIDs.isEmpty)
        let revised = changed.choosing(true).choosing(false)
        XCTAssertEqual(revised.current?.title, "心电")
        XCTAssertTrue(revised.requestIDs.isEmpty)
        XCTAssertEqual(revised.choosing(false).requestIDs, [pulse, HealthMetric.sleep.id])
    }

    func testReadGuideBackAfterPendingGroupShrinksCannotRestoreSettledItems() {
        let initial = guide(.requested, pending: [pulse, steps, stand, summary, HealthMetric.ecg.id])
            .choosing(true).choosing(true).choosing(false)
        let remaining: Set<String> = [stand, HealthMetric.ecg.id]
        let reduced = guide(.requested, pending: remaining, resuming: initial)
        XCTAssertEqual(reduced.requestIDs, [stand])
        let editing = reduced.goingBack().goingBack()
        XCTAssertEqual(editing.current?.items.map(\.id), [stand])
        XCTAssertTrue(editing.selected.isEmpty)
        let revised = editing.choosing(false).choosing(true)
        XCTAssertEqual(revised.requestIDs, [HealthMetric.ecg.id])
        let live = ReadAuthorization(access: .requested, pending: remaining.union([summary, steps]))
        let requested = HealthKitManager.requestTypes(for: revised.requestIDs, status: live)
        XCTAssertEqual(Set(requested.map(\.identifier)), [HealthMetric.ecg.id])
    }

    func testReadGuideUnansweredStepDisappearsWithoutAutoSelectingItsSuccessor() {
        let partial = guide(.requested, pending: [pulse, HealthMetric.sleep.id, steps, stand]).choosing(false)
        XCTAssertEqual(partial.current?.title, "睡眠")
        let updated = guide(.requested, pending: [pulse, steps, stand], resuming: partial)
        XCTAssertEqual(updated.phase, .choosing)
        XCTAssertEqual(updated.current?.title, "活动")
        XCTAssertTrue(updated.requestIDs.isEmpty)
        XCTAssertEqual(updated.choosing(false).phase, .skipped)
        XCTAssertEqual(updated.choosing(true).requestIDs, [steps, stand])
        let skipped = guide(.requested, pending: [pulse], resuming: partial)
        XCTAssertEqual(skipped.phase, .skipped)
        XCTAssertTrue(skipped.requestIDs.isEmpty)
    }

    func testReadGuideInterruptionPreservesChoicesOnlyForTheOpenSheet() {
        let saved = guide(.needsRequest).choosing(false).choosing(true)
        let checking = guide(.checking, resuming: saved)
        XCTAssertEqual(checking.phase, .noSteps)
        XCTAssertTrue(checking.requestIDs.isEmpty)
        let resumed = guide(.needsRequest, resuming: saved)
        XCTAssertEqual(resumed.index, 2)
        XCTAssertEqual(resumed.current?.title, "活动")
        XCTAssertEqual(resumed.selected.map(\.title), ["睡眠"])
        XCTAssertEqual(resumed.goingBack().current?.title, "睡眠")
        XCTAssertTrue(resumed.requestIDs.isEmpty)
        let reopened = guide(.needsRequest)
        XCTAssertEqual(reopened.index, 0)
        XCTAssertTrue(reopened.selected.isEmpty)
    }

    func testReadGuideEveryRecheckedSubsetKeepsChoicesByCategoryNotPosition() {
        let identifiers = [pulse, HealthMetric.sleep.id, steps, HealthMetric.ecg.id]
        let initial = guide(.requested, pending: Set(identifiers))
        for selection in 0..<16 {
            var saved = initial
            for position in identifiers.indices { saved = saved.choosing((selection & (1 << position)) != 0) }
            for mask in 0..<16 {
                let pending = Set(identifiers.indices.filter { (mask & (1 << $0)) != 0 }.map { identifiers[$0] })
                let resumed = guide(.requested, pending: pending, resuming: saved)
                let expected = saved.requestIDs.intersection(pending)
                XCTAssertEqual(resumed.requestIDs, expected)
                XCTAssertNil(resumed.current)
                if pending.isEmpty { XCTAssertEqual(resumed.phase, .noSteps) }
                else { XCTAssertEqual(resumed.phase, expected.isEmpty ? .skipped : .confirm) }
            }
        }
    }

    func testReadGuideNewItemInPreviouslySelectedGroupNeedsFreshChoice() {
        let saved = guide(.requested, pending: [pulse, steps, stand]).choosing(false).choosing(true)
        XCTAssertEqual(saved.requestIDs, [steps, stand])
        let reduced = guide(.requested, pending: [steps], resuming: saved)
        XCTAssertEqual(reduced.requestIDs, [steps])
        let expanded = guide(.requested, pending: [pulse, steps, summary], resuming: saved)
        XCTAssertEqual(expanded.index, 1)
        XCTAssertEqual(expanded.current?.title, "活动")
        XCTAssertTrue(expanded.requestIDs.isEmpty)
        XCTAssertEqual(expanded.choosing(false).phase, .skipped)
        XCTAssertEqual(expanded.choosing(true).requestIDs, [steps, summary])
    }

    func testReadGuideOnlySettledRequestStatusClosesTheGuideRegardlessOfReadResults() {
        for access in [HealthAccess.checking, .needsRequest, .failed, .unavailable] {
            let state = AuthorizationState(access: access, readableCount: 0, isRefreshing: false)
            XCTAssertFalse(state.finishedRequests)
        }
        for count in [0, 1] {
            let complete = AuthorizationState(access: .requested, readableCount: count, isRefreshing: false, hasReadFailures: true)
            XCTAssertTrue(complete.finishedRequests)
            XCTAssertFalse(complete.requestsAuthorization)
            XCTAssertTrue(complete.showsManagement)
            XCTAssertTrue(complete.showsReadRetry)
            let partial = AuthorizationState(access: .requested, readableCount: count, isRefreshing: false, hasPendingTypes: true)
            XCTAssertFalse(partial.finishedRequests)
            XCTAssertTrue(partial.requestsAuthorization)
        }
    }

    func testReadGuideStaleSubmissionCannotRestartAnAlreadySettledOrSuspendedSession() {
        let selection: Set<String> = [pulse, HealthMetric.sleep.id]
        for access in [HealthAccess.requested, .checking, .failed, .unavailable] {
            let state = AuthorizationState(access: access, readableCount: 0, isRefreshing: false)
            XCTAssertTrue(state.remainingSelection(selection, pending: selection).isEmpty)
        }
        let partial = AuthorizationState(access: .requested, readableCount: 1, isRefreshing: false, hasPendingTypes: true)
        XCTAssertTrue(partial.remainingSelection(selection, pending: [steps]).isEmpty)
        XCTAssertTrue(partial.remainingSelection([], pending: selection).isEmpty)
        let first = AuthorizationState(access: .needsRequest, readableCount: 0, isRefreshing: false)
        XCTAssertEqual(first.remainingSelection(selection, pending: selection), selection)
    }

    func testReadGuideDismissalAndFinalSystemCheckCanOnlyNarrowSelection() {
        let reviewed = guide(.requested, pending: [pulse, steps, stand]).choosing(true).choosing(true)
        let partial = AuthorizationState(access: .requested, readableCount: 1, isRefreshing: false, hasPendingTypes: true)
        let queued = partial.remainingSelection(reviewed.requestIDs, pending: [steps, stand, summary])
        XCTAssertEqual(queued, [steps, stand])
        let live = ReadAuthorization(statuses: [steps: .unnecessary, stand: .shouldRequest,
                                                pulse: .shouldRequest, summary: .shouldRequest])
        let types = HealthKitManager.requestTypes(for: queued, status: live)
        XCTAssertEqual(types.map(\.identifier), [stand])
        XCTAssertTrue(live.canQuery(steps))
    }

    func testReadGuideMatchesDiagnosticOrderAndExistingReadScopeExactlyOnce() {
        let first = guide(.needsRequest)
        XCTAssertEqual(first.phase, .choosing)
        XCTAssertEqual(first.steps.map(\.title), ["身体指标", "睡眠", "活动", "心电"])
        XCTAssertEqual(Set(first.steps.map { $0.category.purpose }).count, 4)
        XCTAssertTrue(first.steps.allSatisfy { !$0.category.purpose.isEmpty && !$0.items.isEmpty })
        let identifiers = first.steps.flatMap { $0.items.map(\.id) }
        XCTAssertEqual(Set(identifiers), Set(HealthKitManager.dashboardReadTypes.map(\.identifier)))
        XCTAssertEqual(identifiers.count, Set(identifiers).count)
        XCTAssertTrue(first.requestIDs.isEmpty)
    }

    func testReadGuideEveryCategoryCombinationRequiresFinalConfirmation() {
        let first = guide(.needsRequest)
        for mask in 0..<16 {
            var flow = first
            var expected: Set<String> = []
            for (position, group) in first.steps.enumerated() {
                XCTAssertEqual(flow.index, position)
                XCTAssertEqual(flow.current?.title, group.title)
                XCTAssertTrue(flow.requestIDs.isEmpty)
                let included = (mask & (1 << position)) != 0
                if included { expected.formUnion(group.items.map(\.id)) }
                flow = flow.choosing(included)
            }
            XCTAssertNil(flow.current)
            XCTAssertEqual(flow.phase, expected.isEmpty ? .skipped : .confirm)
            XCTAssertEqual(flow.requestIDs, expected)
            XCTAssertEqual(flow.choosing(true).requestIDs, expected)
        }
    }

    func testReadGuideSkippingAllPromptsNothingAndReentryStartsUndecided() {
        let pending: Set<String> = [pulse, HealthMetric.sleep.id]
        let skipped = guide(.requested, pending: pending).choosing(false).choosing(false)
        XCTAssertEqual(skipped.phase, .skipped)
        XCTAssertTrue(skipped.requestIDs.isEmpty)
        let reopened = guide(.requested, pending: pending)
        XCTAssertEqual(reopened.index, 0)
        XCTAssertEqual(reopened.current?.items.map(\.id), [pulse])
        XCTAssertTrue(reopened.selected.isEmpty)
    }

    func testReadGuideBackCanWithdrawAnEntireSelection() {
        let start = guide(.requested, pending: [steps, summary, stand, HealthMetric.ecg.id])
        XCTAssertEqual(start.goingBack().index, 0)
        let review = start.choosing(true).choosing(true)
        XCTAssertEqual(review.requestIDs, [steps, summary, stand, HealthMetric.ecg.id])
        let back = review.goingBack()
        XCTAssertEqual(back.current?.title, "心电")
        XCTAssertTrue(back.requestIDs.isEmpty)
        XCTAssertEqual(back.choosing(false).requestIDs, [steps, summary, stand])
        XCTAssertEqual(review.selected.count, 2)
    }

    func testReadGuidePartialCategoryKeepsOnlyPendingItemsOnReentry() {
        let old = guide(.requested, pending: [steps, summary, stand, HealthMetric.sleep.id])
        XCTAssertEqual(old.choosing(true).choosing(false).requestIDs, [HealthMetric.sleep.id])
        let checked = ReadAuthorization(statuses: [steps: .unnecessary, summary: .shouldRequest,
                                                    stand: .shouldRequest, HealthMetric.sleep.id: .unnecessary])
        let reopened = guide(checked.access, pending: checked.pending)
        XCTAssertEqual(reopened.steps.map(\.title), ["活动"])
        XCTAssertEqual(reopened.current?.items.map(\.id), [summary, stand])
        XCTAssertEqual(reopened.choosing(true).requestIDs, [summary, stand])
        XCTAssertTrue(checked.canQuery(steps))
        XCTAssertFalse(checked.canQuery(stand))
    }

    func testReadGuideDoesNotReaskAfterAllItemsWereAskedEvenWithoutRecords() {
        let checked = ReadAuthorization(statuses: [pulse: .unnecessary, steps: .unnecessary])
        let complete = guide(checked.access, pending: checked.pending)
        XCTAssertEqual(complete.phase, .noSteps)
        XCTAssertTrue(complete.choosing(true).requestIDs.isEmpty)
        let card = AuthorizationState(access: checked.access, readings: readings(), isRefreshing: false, hasPendingTypes: false)
        XCTAssertFalse(card.requestsAuthorization)
        XCTAssertTrue(card.showsManagement)
        XCTAssertFalse(card.connected)
    }

    func testReadGuidePreservesZeroFailureAndManagementWithOtherPendingTypes() {
        var data = readings()
        data.snapshots[steps] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .steps)))
        data.snapshots[pulse] = MetricSnapshot(latest: .failed, today: .empty)
        let status = HealthReadStatus(access: .requested, pending: [stand], readings: data, isRefreshing: false)
        let rows = status.groups.flatMap(\.items)
        XCTAssertEqual(rows.first { $0.id == steps }?.state, .recorded)
        XCTAssertEqual(rows.first { $0.id == pulse }?.state, .failed)
        XCTAssertEqual(ReadGuide(status: status).choosing(true).requestIDs, [stand])
        let card = AuthorizationState(access: .requested, readings: data, isRefreshing: false, hasPendingTypes: true)
        XCTAssertTrue(card.showsReadRetry && card.showsManagement && card.requestsAuthorization)
    }

    func testReadGuideUnknownOrUnavailableCannotRequestStalePendingItems() {
        for access in [HealthAccess.checking, .failed, .unavailable] {
            let flow = guide(access, pending: [pulse])
            XCTAssertEqual(flow.phase, .noSteps)
            let stale = ReadAuthorization(access: access, pending: [pulse])
            XCTAssertTrue(HealthKitManager.requestTypes(for: [pulse], status: stale).isEmpty)
        }
        let unknown = ReadAuthorization(statuses: [pulse: .shouldRequest, steps: .unknown])
        XCTAssertTrue(HealthKitManager.requestTypes(for: [pulse], status: unknown).isEmpty)
    }

    func testReadGuideBetweenReportingDaysKeepsOnlyPendingItemsAndNoStaleReadings() {
        var old = readings(Dashboard(activity: ActivityReadings(hours: 8)))
        old.snapshots[pulse] = MetricSnapshot(latest: .failed, today: .value(.quantity(62, .perMinute)))
        let tomorrow = DashboardDay(at: day.start.addingTimeInterval(100000))
        let current = old.visible(for: tomorrow, access: .requested)
        let status = HealthReadStatus(access: .requested, pending: [steps], readings: current, isRefreshing: false)
        XCTAssertNil(current.day)
        XCTAssertEqual(status.groups.flatMap(\.items).map(\.id), [steps])
        XCTAssertEqual(status.groups.first?.items.first?.state, .pending)
        XCTAssertEqual(ReadGuide(status: status).choosing(true).requestIDs, [steps])
        XCTAssertTrue(ReadGuide(status: HealthReadStatus(access: .requested, pending: [], readings: current,
                                                        isRefreshing: false)).steps.isEmpty)
    }

    func testReadGuideRecheckIntersectsSelectionNewPendingAndAllowlist() {
        let selected: Set<String> = [pulse, steps, "不在读取范围内"]
        let live = ReadAuthorization(statuses: [pulse: .unnecessary, steps: .shouldRequest, stand: .shouldRequest,
                                                "不在读取范围内": .shouldRequest])
        let request = HealthKitManager.requestTypes(for: selected, status: live)
        XCTAssertEqual(request.map(\.identifier), [steps])
        XCTAssertTrue(HealthKitManager.requestTypes(for: [], status: live).isEmpty)
        XCTAssertTrue(HealthKitManager.requestTypes(for: selected, status: ReadAuthorization(access: .requested)).isEmpty)
    }

    func testReadGuideFirstRequestDoesNotExpandSkippedGroups() {
        let all = Set(HealthKitManager.dashboardReadTypes.map(\.identifier))
        let checked = ReadAuthorization(access: .needsRequest, pending: all)
        let flow = guide(.needsRequest).choosing(false).choosing(true).choosing(false).choosing(false)
        let request = HealthKitManager.requestTypes(for: flow.requestIDs, status: checked)
        XCTAssertEqual(request.map(\.identifier), [HealthMetric.sleep.id])
    }

    func testReadGuideQueueReplacesRatherThanUnionsExplicitSelections() {
        var queue = RefreshQueue()
        queue.enqueue(requesting: [pulse, steps])
        queue.enqueue(requesting: [stand])
        queue.enqueue(requesting: [])
        XCTAssertEqual(queue.take(), Set([stand]))
        XCTAssertNil(queue.take())
    }

    func testEmptyReadCoversEveryReadTypeOnceInStableOrder() {
        let status = HealthReadStatus(access: .requested, pending: [], readings: readings(), isRefreshing: false)
        XCTAssertEqual(status.groups.map(\.title), ["身体指标", "睡眠", "活动", "心电"])
        let rows = status.groups.flatMap(\.items)
        let expected = HealthKitManager.dashboardReadTypes.map(\.identifier)
        XCTAssertEqual(rows.count, expected.count)
        XCTAssertEqual(Set(rows.map(\.id)), Set(expected))
        XCTAssertTrue(rows.allSatisfy { $0.state == .empty })
        let changed = HealthReadStatus(access: .requested, pending: [steps],
                                       readings: readings(Dashboard(failedHistory: [pulse])), isRefreshing: false)
        XCTAssertEqual(changed.groups.flatMap(\.items).map(\.id), rows.map(\.id))
    }

    func testRealZeroIsOneReadableTypeAlongsidePendingEmptyAndFailed() {
        var data = readings()
        data.snapshots[steps] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .steps)))
        data.snapshots[pulse] = MetricSnapshot(latest: .failed, today: .empty)
        data.snapshots[HealthMetric.ecg.id] = MetricSnapshot(latest: .empty, today: .empty)
        let rows = items(data, pending: [HealthMetric.sleep.id])
        XCTAssertEqual(rows[steps]?.state, .recorded)
        XCTAssertEqual(rows[pulse]?.state, .failed)
        XCTAssertEqual(rows[pulse]?.failures, ["最新记录"])
        XCTAssertEqual(rows[HealthMetric.sleep.id]?.state, .pending)
        XCTAssertEqual(rows[HealthMetric.ecg.id]?.state, .empty)
        XCTAssertEqual(rows.values.filter { $0.state == .recorded }.count, 1)
    }

    func testPartialFailureKeepsLatestAndNamesEveryFailedQuery() {
        var data = readings(Dashboard(failedHistory: [pulse], failedRecovery: [pulse, HealthMetric.sleep.id]))
        let latest = MetricSample(id: UUID(), value: .quantity(65, .perMinute), endDate: day.start, sourceName: "模拟")
        data.snapshots[pulse] = MetricSnapshot(latest: .value(latest), today: .failed)
        let rows = items(data)
        XCTAssertEqual(rows[pulse]?.state, .partial)
        XCTAssertEqual(rows[pulse]?.failures, ["今日汇总", "历史趋势", "夜间恢复"])
        XCTAssertEqual(rows[HealthMetric.sleep.id]?.state, .failed)
        XCTAssertEqual(rows[HealthMetric.sleep.id]?.failures, ["夜间恢复"])
    }

    func testPendingTypesHideOldPartialResultsAndStandFallbackWithoutHidingOtherZeroes() {
        var data = readings(Dashboard(activity: ActivityReadings(hours: 0), failedHistory: [pulse]))
        data.snapshots[pulse] = MetricSnapshot(latest: .failed, today: .value(.quantity(64, .perMinute)))
        data.snapshots[steps] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .steps)))
        let previous = items(data)
        XCTAssertEqual(previous[pulse]?.state, .partial)
        XCTAssertEqual(previous[pulse]?.failures, ["最新记录", "历史趋势"])
        XCTAssertEqual(previous[summary]?.state, .recorded)
        XCTAssertEqual(previous[stand]?.state, .notNeeded)
        let pending = items(data, pending: [pulse, summary, stand], refreshing: true)
        for identifier in [pulse, summary, stand] {
            XCTAssertEqual(pending[identifier]?.state, .pending)
            XCTAssertEqual(pending[identifier]?.failures, [])
        }
        XCTAssertEqual(pending[steps]?.state, .recorded)
    }

    func testRefreshAfterLostAccessDoesNotReusePreviousValuesOrErrors() {
        var data = readings(Dashboard(failedHistory: [pulse]))
        data.snapshots[steps] = MetricSnapshot(latest: .empty, today: .value(.quantity(10, .steps)))
        XCTAssertEqual(items(data)[steps]?.state, .recorded)
        XCTAssertEqual(items(data)[pulse]?.state, .failed)
        data.prepare(for: day, access: .requested)
        XCTAssertEqual(items(data, refreshing: true)[steps]?.state, .reading)
        data.dashboard = Dashboard()
        data.snapshots[steps] = MetricSnapshot(latest: .empty, today: .empty)
        let refreshed = items(data)
        XCTAssertEqual(refreshed[steps]?.state, .empty)
        XCTAssertEqual(refreshed[pulse]?.state, .empty)
        XCTAssertFalse(data.hasReadFailures)
    }

    func testRefreshSeparatesCompletedSnapshotsPendingAndUnfinishedQueries() {
        var data = readings(nil)
        data.snapshots[steps] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .steps)))
        let rows = items(data, pending: [pulse], refreshing: true)
        XCTAssertEqual(rows[steps]?.state, .recorded)
        XCTAssertEqual(rows[pulse]?.state, .pending)
        XCTAssertEqual(rows[HealthMetric.ecg.id]?.state, .reading)
        XCTAssertEqual(rows[summary]?.state, .reading)
        XCTAssertEqual(rows[stand]?.state, .reading)
    }

    func testHistoryFailureDoesNotDecideAnUnfinishedMetricRead() {
        var data = readings(Dashboard(failedHistory: [pulse]))
        let unfinished = items(data, refreshing: true)[pulse]
        XCTAssertEqual(unfinished?.state, .reading)
        XCTAssertEqual(unfinished?.failures, ["历史趋势"])
        data.snapshots[pulse] = MetricSnapshot(latest: .empty, today: .value(.quantity(65, .perMinute)))
        XCTAssertEqual(items(data, refreshing: true)[pulse]?.state, .partial)
        data.snapshots[pulse] = MetricSnapshot(latest: .empty, today: .empty)
        XCTAssertEqual(items(data)[pulse]?.state, .failed)
        XCTAssertEqual(items(data, pending: [pulse])[pulse]?.state, .pending)
    }

    func testFirstRequestAndUnavailableStatesDoNotExposeOldReadings() {
        let data = readings(Dashboard(activity: ActivityReadings(hours: 2), failedHistory: [pulse]))
        let first = HealthReadStatus(access: .needsRequest, pending: [], readings: data, isRefreshing: false)
        XCTAssertFalse(first.groups.isEmpty)
        XCTAssertTrue(first.groups.flatMap(\.items).allSatisfy { $0.state == .pending && $0.failures.isEmpty })
        for access in [HealthAccess.checking, .failed, .unavailable] {
            let status = HealthReadStatus(access: access, pending: [steps], readings: data, isRefreshing: false)
            XCTAssertTrue(status.groups.isEmpty)
            XCTAssertFalse(status.message.isEmpty)
            if access == .failed { XCTAssertTrue(status.message.contains("重试")) }
            if access == .unavailable { XCTAssertTrue(status.message.contains("不支持")) }
        }
    }

    func testDiagnosticsAndBadgeDropPreviousDayAndTimeZoneWhileWaitingForRefresh() throws {
        let now = Date(timeIntervalSince1970: 1_720_008_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let today = DashboardDay(at: now, calendar: calendar)
        var data = TodayReadings()
        data.prepare(for: today, access: .requested)
        data.dashboard = Dashboard(activity: ActivityReadings(minutes: 0), failedHistory: [pulse])
        let current = data.visible(for: today, access: .requested)
        XCTAssertEqual(items(current)[summary]?.state, .recorded)
        XCTAssertEqual(items(current)[pulse]?.state, .failed)
        let tomorrow = DashboardDay(at: now.addingTimeInterval(86400), calendar: calendar)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        for shifted in [tomorrow, DashboardDay(at: now, calendar: calendar)] {
            let visible = data.visible(for: shifted, access: .requested)
            let status = HealthReadStatus(access: .requested, pending: [], readings: visible, isRefreshing: false)
            XCTAssertTrue(status.groups.isEmpty)
            XCTAssertEqual(status.message, "正在更新今天的记录…")
            let badge = AuthorizationState(access: .requested, readings: visible, isRefreshing: false, hasPendingTypes: false)
            XCTAssertEqual(badge.status, "读取中")
            XCTAssertFalse(badge.connected)
            XCTAssertFalse(badge.hasReadFailures)
        }
    }

    func testStandFallbackDistinguishesSummaryFromIndividualSamples() {
        let rings = items(readings(Dashboard(activity: ActivityReadings(hours: 0))))
        XCTAssertEqual(rings[summary]?.state, .recorded)
        XCTAssertEqual(rings[stand]?.state, .notNeeded)
        let fallback = ActivityReadings(hours: 0, standFromSamples: true, summaryFailed: true)
        let samples = items(readings(Dashboard(activity: fallback)))
        XCTAssertEqual(samples[summary]?.state, .failed)
        XCTAssertEqual(samples[stand]?.state, .recorded)
        let failed = items(readings(Dashboard(activity: ActivityReadings(standFailed: true))), pending: [summary])
        XCTAssertEqual(failed[summary]?.state, .pending)
        XCTAssertEqual(failed[stand]?.state, .failed)
    }
}
