import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class RefreshTests: XCTestCase {
    func testNewPermissionDoesNotBlockPreviouslyRequestedTypes() {
        let sleep = HealthMetric.sleep.id
        let pulse = HKQuantityTypeIdentifier.heartRate.rawValue
        let first = ReadAuthorization(statuses: [sleep: .shouldRequest, pulse: .shouldRequest])
        XCTAssertEqual(first.access, .needsRequest)
        let upgrade = ReadAuthorization(statuses: [sleep: .unnecessary, pulse: .shouldRequest])
        XCTAssertEqual(upgrade.access, .requested)
        XCTAssertEqual(upgrade.pending, [pulse])
        let guide = AuthorizationState(access: upgrade.access, readableCount: 1, isRefreshing: false,
                                       hasPendingTypes: !upgrade.pending.isEmpty)
        XCTAssertTrue(guide.connected)
        XCTAssertTrue(guide.needsGuide)
        XCTAssertTrue(guide.canRequest)
        let asked = ReadAuthorization(statuses: [sleep: .unnecessary, pulse: .unnecessary])
        XCTAssertEqual(asked.access, .requested)
        XCTAssertTrue(asked.pending.isEmpty)
        for count in [0, 1] {
            let state = AuthorizationState(access: asked.access, readableCount: count, isRefreshing: false)
            XCTAssertEqual(state.connected, count > 0)
            XCTAssertEqual(state.needsGuide, count == 0)
        }
        XCTAssertEqual(ReadAuthorization(statuses: [sleep: .unknown]).access, .failed)
    }

    func testObserverSurvivesForegroundConsumptionAndAnEmptyRepeat() {
        var signals = SyncSignals()
        let sleep = HealthMetric.sleep.id
        signals.enqueue(sleep, fromObserver: false, busy: false)
        XCTAssertFalse(signals.hasObserver(sleep))
        signals.enqueue(sleep, fromObserver: true, busy: true)
        signals.enqueue(sleep, fromObserver: true, busy: true)
        XCTAssertTrue(signals.takeRepeat(sleep))
        XCTAssertTrue(signals.hasObserver(sleep))
        XCTAssertFalse(signals.takeRepeat(sleep))
        XCTAssertTrue(signals.finish(sleep))
        XCTAssertFalse(signals.finish(sleep))
        signals.enqueue(sleep, fromObserver: true, busy: false)
        XCTAssertTrue(signals.finish(sleep))
        signals.enqueue(sleep, fromObserver: false, busy: false)
        XCTAssertFalse(signals.finish(sleep))
    }

    func testVitalNotificationsKeepSleepPagingAndAnalysisUntilSleepChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let today = Date(timeIntervalSince1970: 0)
        let loaded = DashboardDay(at: today, calendar: calendar)
        var selection = SleepSelection(firstSleepStart: today.addingTimeInterval(-2 * 86400))
        var versions = ReportVersions()
        versions.refresh()
        func request(_ scope: ReportVersions.Scope) -> ReportRequest? {
            ReportRequest(at: today, calendar: calendar, loadedDay: loaded, access: .requested,
                          active: true, revision: versions[scope])
        }
        let boundary = try XCTUnwrap(request(.sleep))
        let analysis = try XCTUnwrap(request(.analysis))
        let vitals = try XCTUnwrap(request(.vitals))
        for identifier in [HKQuantityTypeIdentifier.heartRate, .oxygenSaturation] {
            XCTAssertTrue(selection.canMove(.previous, at: today, calendar: calendar))
            selection.move(.previous, at: today, calendar: calendar)
            for _ in 0..<3 { versions.invalidate(identifier.rawValue) }
            XCTAssertEqual(request(.sleep), boundary)
            XCTAssertEqual(request(.analysis), analysis)
            XCTAssertNotEqual(request(.vitals), vitals)
        }
        let pinned = today.addingTimeInterval(-2 * 86400)
        XCTAssertEqual(selection.day(at: today, calendar: calendar), pinned)
        XCTAssertFalse(selection.canMove(.previous, at: today, calendar: calendar))
        versions.invalidate(HealthMetric.sleep.id)
        XCTAssertNotEqual(request(.sleep), boundary)
        XCTAssertNotEqual(request(.analysis), analysis)
        selection.updateHistory(firstSleepStart: today.addingTimeInterval(-60 * 86400), at: today, calendar: calendar)
        XCTAssertEqual(selection.day(at: today, calendar: calendar), pinned)
        XCTAssertTrue(selection.canMove(.previous, at: today, calendar: calendar))
    }

    @MainActor
    func testCancellingOnlyWaiterDoesNotAbandonPreparedBatch() async {
        let coordinator = RefreshCoordinator()
        let paused = XCTestExpectation(description: "刷新完成第一项")
        let proceed = XCTestExpectation(description: "取消等待者后继续刷新")
        let finished = XCTestExpectation(description: "刷新等待任务结束")
        var completed: [Int] = []
        let waiter = Task { @MainActor in
            await coordinator.submit(requestAccess: false) { _ in
                for index in 1...3 {
                    if index == 2 {
                        paused.fulfill()
                        let result = await XCTWaiter.fulfillment(of: [proceed], timeout: 5)
                        XCTAssertEqual(result, .completed)
                    }
                    guard !Task.isCancelled else { return }
                    completed.append(index)
                }
            }
            finished.fulfill()
        }
        let result = await XCTWaiter.fulfillment(of: [paused], timeout: 5)
        guard result == .completed else {
            waiter.cancel()
            proceed.fulfill()
            return XCTFail("刷新未在第一项后暂停：\(result)")
        }
        XCTAssertEqual(completed, [1])
        waiter.cancel()
        XCTAssertTrue(coordinator.isRunning)
        proceed.fulfill()
        let completion = await XCTWaiter.fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(completion, .completed)
        XCTAssertEqual(completed, [1, 2, 3])
        XCTAssertFalse(coordinator.isRunning)
    }

    func testFailedRegistrationSurvivesRelaunchButNeverReopensAfterOptOut() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DeliveryRetry.save(.enable, in: defaults)
        let relaunched = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(DeliveryRetry.load(enabled: true, from: relaunched), .enable)
        XCTAssertNil(DeliveryRetry.load(enabled: false, from: relaunched))
        DeliveryRetry.save(.disable, in: relaunched)
        XCTAssertNil(DeliveryRetry.load(enabled: true, from: relaunched))
        XCTAssertEqual(DeliveryRetry.load(enabled: false, from: relaunched), .disable)
        DeliveryRetry.save(nil, in: relaunched)
        XCTAssertNil(DeliveryRetry.load(enabled: false, from: relaunched))
        XCTAssertNil(DeliveryRetry.load(enabled: true, from: relaunched))
    }

    func testDeliveryRequiresBothObserverAndRegistrationOnlyForAskedTypes() {
        let pulse = HKQuantityTypeIdentifier.heartRate.rawValue
        let oxygen = HKQuantityTypeIdentifier.oxygenSaturation.rawValue
        let sleep = HealthMetric.sleep.id
        let all: Set<String> = [pulse, oxygen, sleep]
        let normal = DeliveryTargets(pendingReadIDs: [HKQuantityTypeIdentifier.stepCount.rawValue])
        XCTAssertEqual(Set(normal.eligible.map(\.id)), all)
        XCTAssertTrue(normal.eligible.allSatisfy { HealthKitManager.dashboardReadTypes.contains($0.sampleType) })
        XCTAssertFalse(normal.isComplete(observed: all, enabled: [pulse, sleep]))
        XCTAssertFalse(normal.isComplete(observed: [pulse, sleep], enabled: all))
        XCTAssertTrue(normal.isComplete(observed: all, enabled: all))
        let partial = DeliveryTargets(pendingReadIDs: [oxygen])
        XCTAssertTrue(partial.isComplete(observed: [pulse, sleep], enabled: [pulse, sleep]))
        XCTAssertFalse(partial.isComplete(observed: all, enabled: [pulse, oxygen]))
        XCTAssertTrue(partial.status.contains("待授权"))
        let waiting = DeliveryTargets(pendingReadIDs: all)
        XCTAssertTrue(waiting.eligible.isEmpty)
        XCTAssertTrue(waiting.isComplete(observed: [], enabled: []))
        XCTAssertTrue(waiting.status.contains("尚未启用"))
    }

    func testDeliveryEligibilityTracksRecheckedPermissionsWithoutLosingQueuedSignal() {
        let sleep = HealthMetric.sleep.id
        let pulse = HKQuantityTypeIdentifier.heartRate.rawValue
        var signals = SyncSignals()
        signals.enqueue(sleep, fromObserver: true, busy: true)
        let waiting = ReadAuthorization(statuses: [sleep: .shouldRequest, pulse: .unnecessary])
        let partial = DeliveryTargets(pendingReadIDs: waiting.pending)
        XCTAssertFalse(partial.eligible.contains { $0.id == sleep })
        XCTAssertTrue(partial.eligible.contains { $0.id == pulse })
        XCTAssertTrue(signals.takeRepeat(sleep))
        let checked = ReadAuthorization(statuses: [sleep: .unnecessary, pulse: .unnecessary])
        let restored = DeliveryTargets(pendingReadIDs: checked.pending)
        XCTAssertTrue(restored.eligible.contains { $0.id == sleep })
        XCTAssertTrue(signals.finish(sleep))
        XCTAssertFalse(signals.finish(sleep))
    }
}
