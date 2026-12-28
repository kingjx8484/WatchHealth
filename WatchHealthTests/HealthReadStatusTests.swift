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
