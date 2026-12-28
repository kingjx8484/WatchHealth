import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

@MainActor
private final class TestDeliveryStore: DeliveryStore {
    enum Failure: Error { case unavailable }
    var pendingReadIDs: Set<String> = []
    var failures: Set<String> = []
    var starts = 0
    var stops = 0
    var registrations: [String] = []
    var removals: [String] = []
    var duringRegistration: (@MainActor (String) -> Void)?

    func startObserver(_ query: HKObserverQuery) { starts += 1 }
    func stopObserver(_ query: HKObserverQuery) { stops += 1 }

    func setDelivery(_ enabled: Bool, for metric: HealthMetric) async throws {
        if enabled {
            registrations.append(metric.id)
            let action = duringRegistration
            duringRegistration = nil
            action?(metric.id)
        } else {
            removals.append(metric.id)
        }
        if failures.contains(metric.id) { throw Failure.unavailable }
    }
}

final class RefreshTests: XCTestCase {
    @MainActor
    func testOverlappingPassiveChecksShareWorkButNeverCacheACompletedStatus() async {
        let checks = PassiveAccessCheck()
        let launch = checks.start { ReadAuthorization(access: .requested, pending: ["合成指标"]) }
        let foreground = checks.start { ReadAuthorization(access: .failed) }
        let first = await launch.value
        let shared = await foreground.value
        XCTAssertEqual(first.access, .requested)
        XCTAssertEqual(shared.access, .requested)
        XCTAssertEqual(shared.pending, ["合成指标"])
        let next = await checks.start { ReadAuthorization(access: .needsRequest) }.value
        XCTAssertEqual(next.access, .needsRequest)
        XCTAssertTrue(next.pending.isEmpty)
    }

    @MainActor
    func testCancelledPassiveCheckCannotSupplyAccessToANewSession() async {
        let checks = PassiveAccessCheck()
        let old = checks.start { ReadAuthorization(access: .requested) }
        checks.cancel()
        let current = checks.start { ReadAuthorization(access: .needsRequest) }
        let discarded = await old.value
        let fresh = await current.value
        XCTAssertTrue(old.isCancelled)
        XCTAssertEqual(discarded.access, .failed)
        XCTAssertEqual(fresh.access, .needsRequest)
    }

    func testReadBatchesPreserveOrderAtExactAndPartialBoundaries() {
        XCTAssertTrue(HealthReadBatches.split([Int]()).isEmpty)
        XCTAssertEqual(HealthReadBatches.split(Array(1...6)), [[1, 2, 3], [4, 5, 6]])
        XCTAssertEqual(HealthReadBatches.split(Array(1...7)), [[1, 2, 3], [4, 5, 6], [7]])
    }

    @MainActor
    func testAlreadyCancelledAuthorizationPassDoesNotStartATypeQuery() async {
        let check = Task<ReadAuthorization, Never> { @MainActor in
            let types = HealthMetric.all.prefix(4).map { $0.sampleType as HKObjectType }
            return await ReadAuthorization.checking(types) { _ in
                XCTFail("已取消的批次不应查询权限")
                return .unnecessary
            }
        }
        check.cancel()
        let result = await check.value
        XCTAssertEqual(result.access, .failed)
        XCTAssertTrue(result.pending.isEmpty)
        XCTAssertFalse(result.canQuery(HealthMetric.sleep.id))
    }

    func testAuthorizationChecksKeepPendingTypesAcrossBatches() async {
        let types = HealthMetric.all.prefix(7).map { $0.sampleType as HKObjectType }
        let pending = Set([types[1].identifier, types[6].identifier])
        let checked = await ReadAuthorization.checking(types) { type in
            pending.contains(type.identifier) ? .shouldRequest : .unnecessary
        }
        XCTAssertEqual(checked.access, .requested)
        XCTAssertEqual(checked.pending, pending)
        for type in types { XCTAssertEqual(checked.canQuery(type.identifier), !pending.contains(type.identifier)) }
    }

    func testEmptyAndAllPendingAuthorizationBatchesBlockReadsForDifferentReasons() async {
        let empty = await ReadAuthorization.checking([]) { _ in
            XCTFail("空批次不应发起权限检查")
            return .unnecessary
        }
        XCTAssertEqual(empty.access, .failed)
        XCTAssertTrue(empty.pending.isEmpty)
        let metrics = Array(HealthMetric.all.prefix(7))
        let types = metrics.map { $0.sampleType as HKObjectType }
        let waiting = await ReadAuthorization.checking(types) { _ in .shouldRequest }
        XCTAssertEqual(waiting.access, .needsRequest)
        XCTAssertEqual(waiting.pending, Set(metrics.map(\.id)))
        for status in [empty, waiting] {
            let plan = ForegroundSnapshots(metrics: metrics, authorization: status)
            XCTAssertTrue(plan.batches.isEmpty)
            XCTAssertEqual(plan.blocked, metrics.map(\.id))
        }
    }

    func testAuthorizationCheckErrorCannotAuthorizeSuccessfulSiblings() async {
        let types = HealthMetric.all.prefix(4).map { $0.sampleType as HKObjectType }
        let failed = types[3].identifier
        let checked = await ReadAuthorization.checking(types) { type in
            if type.identifier == failed { throw CocoaError(.fileReadUnknown) }
            return .unnecessary
        }
        XCTAssertEqual(checked.access, .failed)
        XCTAssertFalse(types.contains { checked.canQuery($0.identifier) })
    }

    func testForegroundBatchesExcludePendingMetricsAndKeepTheLastPartialBatch() {
        let metrics = Array(HealthMetric.all.prefix(6))
        let pending = Set([metrics[0].id, metrics[4].id])
        let plan = ForegroundSnapshots(metrics: metrics, authorization: ReadAuthorization(access: .requested, pending: pending))
        XCTAssertEqual(plan.batches.map(\.count), [3, 1])
        XCTAssertEqual(plan.batches.flatMap { $0.map(\.id) }, [metrics[1].id, metrics[2].id, metrics[3].id, metrics[5].id])
        XCTAssertEqual(Set(plan.blocked), pending)
    }

    func testForegroundBatchesCoverEveryEligibleMetricOnceAndNoneWhenBlocked() {
        let metrics = HealthMetric.all
        let plan = ForegroundSnapshots(metrics: metrics, authorization: ReadAuthorization(access: .requested))
        XCTAssertTrue(plan.batches.allSatisfy { (1...3).contains($0.count) })
        XCTAssertEqual(plan.batches.flatMap { $0.map(\.id) }, metrics.map(\.id))
        XCTAssertTrue(plan.blocked.isEmpty)
        let blocked = ForegroundSnapshots(metrics: metrics, authorization: ReadAuthorization(access: .failed))
        XCTAssertTrue(blocked.batches.isEmpty)
        XCTAssertEqual(blocked.blocked, metrics.map(\.id))
    }

    func testOnlyForegroundReusesSuccessfulObserverSnapshotWithinPreparedDay() {
        let sample = MetricSample(id: UUID(), value: .quantity(0, .steps), endDate: Date(timeIntervalSince1970: 0),
                                  sourceName: "测试设备")
        let success = MetricSnapshot(latest: .value(sample), today: .empty)
        XCTAssertFalse(SyncPass.foreground.readsSnapshot(visible: true, existing: success))
        XCTAssertTrue(SyncPass.observer.readsSnapshot(visible: true, existing: success))
        XCTAssertFalse(SyncPass.maintenance.readsSnapshot(visible: true, existing: success))
        XCTAssertFalse(SyncPass.foreground.readsSnapshot(visible: false))
        for snapshot in [MetricSnapshot(latest: .value(sample), today: .failed),
                         MetricSnapshot(latest: .failed, today: .value(.quantity(0, .steps))),
                         MetricSnapshot(latest: .empty, today: .empty)] {
            XCTAssertTrue(SyncPass.foreground.readsSnapshot(visible: true, existing: snapshot))
        }
        var readings = TodayReadings()
        let day = DashboardDay(at: sample.endDate)
        readings.prepare(for: day, access: .requested)
        readings.snapshots["测试"] = success
        readings.prepare(for: day, access: .requested)
        XCTAssertTrue(SyncPass.foreground.readsSnapshot(visible: true, existing: readings.snapshots["测试"]))
    }

    @MainActor
    func testChangedTargetsDuringRegistrationReplaceStalePlan() async {
        let store = TestDeliveryStore()
        let delivery = BackgroundDelivery()
        store.pendingReadIDs = [HealthMetric.sleep.id]
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        store.duringRegistration = { identifier in
            store.pendingReadIDs = [identifier]
            delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        }
        let success = await delivery.enable(using: store)
        XCTAssertTrue(success)
        XCTAssertEqual(store.stops, 1)
        XCTAssertEqual(store.starts, 3)
        XCTAssertEqual(Set(store.registrations), Set(DeliveryTargets.all.map(\.id)))
        store.registrations.removeAll()
        let repeated = await delivery.enable(using: store)
        XCTAssertTrue(repeated)
        XCTAssertTrue(store.registrations.isEmpty)
    }

    @MainActor
    func testStoppedObserversCannotBeRevivedByLateRegistrationSuccess() async {
        let store = TestDeliveryStore()
        let delivery = BackgroundDelivery()
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        store.duringRegistration = { _ in delivery.stopObservers(using: store) }
        let success = await delivery.enable(using: store)
        XCTAssertFalse(success)
        XCTAssertEqual(store.registrations.count, 1)
        XCTAssertEqual(store.stops, 3)
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        let restored = await delivery.enable(using: store)
        XCTAssertTrue(restored)
        XCTAssertEqual(store.registrations.count, 4)
    }

    @MainActor
    func testObserverInstallationAndRegistrationRetryOnlyFailedAndNewlyEligibleTypes() async {
        let store = TestDeliveryStore()
        let delivery = BackgroundDelivery()
        let sleep = HealthMetric.sleep.id
        let pulse = HKQuantityTypeIdentifier.heartRate.rawValue
        let oxygen = HKQuantityTypeIdentifier.oxygenSaturation.rawValue
        store.pendingReadIDs = [sleep]
        store.failures = [pulse]
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        let partial = await delivery.enable(using: store)
        XCTAssertFalse(partial)
        XCTAssertEqual(store.starts, 2)
        XCTAssertEqual(Set(store.registrations), [pulse, oxygen])
        store.failures = []
        store.registrations = []
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        let retried = await delivery.enable(using: store)
        XCTAssertTrue(retried)
        XCTAssertEqual(store.registrations, [pulse])
        XCTAssertEqual(store.starts, 2)
        store.pendingReadIDs = [oxygen]
        store.registrations = []
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        let changed = await delivery.enable(using: store)
        XCTAssertTrue(changed)
        XCTAssertEqual(store.stops, 1)
        XCTAssertEqual(store.starts, 3)
        XCTAssertEqual(store.registrations, [sleep])
        delivery.stopObservers(using: store)
        XCTAssertEqual(store.stops, 3)
        let stopped = await delivery.enable(using: store)
        XCTAssertFalse(stopped)
    }

    @MainActor
    func testOptOutStopsObserversEvenIfSystemDisableNeedsRetry() async {
        let store = TestDeliveryStore()
        let delivery = BackgroundDelivery()
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        let enabled = await delivery.enable(using: store)
        XCTAssertTrue(enabled)
        store.failures = [HealthMetric.sleep.id]
        let disabled = await delivery.disable(using: store)
        XCTAssertFalse(disabled)
        XCTAssertEqual(store.stops, 3)
        XCTAssertEqual(Set(store.removals), Set(DeliveryTargets.all.map(\.id)))
        store.failures = []
        store.removals = []
        let retried = await delivery.disable(using: store)
        XCTAssertTrue(retried)
        XCTAssertEqual(store.removals.count, 3)
        XCTAssertEqual(store.stops, 3)
        XCTAssertEqual(store.starts, 3)
    }

    func testColdLaunchWaitsForStatusAndInstallsOnlyRecheckedTypes() {
        func plan(_ status: ReadAuthorization) -> ObserverRestoration {
            ObserverRestoration(status: status, enabled: true, startedIn: 0, current: 0)
        }
        XCTAssertEqual(plan(ReadAuthorization(access: .checking)), .retry)
        XCTAssertEqual(plan(ReadAuthorization(access: .failed)), .retry)
        XCTAssertEqual(plan(ReadAuthorization(access: .unavailable)), .stop)
        XCTAssertEqual(plan(ReadAuthorization(access: .needsRequest)), .stop)
        let pending = HealthMetric.sleep.id
        let checked = ReadAuthorization(access: .requested, pending: [pending])
        XCTAssertEqual(plan(checked), .install)
        let targets = DeliveryTargets(pendingReadIDs: checked.pending)
        XCTAssertEqual(targets.eligible.count, 2)
        XCTAssertFalse(targets.eligible.contains { $0.id == pending })
        XCTAssertTrue(targets.eligible.allSatisfy { checked.canQuery($0.id) })
        XCTAssertEqual(plan(ReadAuthorization(access: .requested)), .install)
    }

    func testLateLaunchPermissionCheckCannotOverrideRefreshOrOptOut() {
        for access in [HealthAccess.requested, .failed, .needsRequest] {
            let status = ReadAuthorization(access: access)
            XCTAssertEqual(ObserverRestoration(status: status, enabled: false, startedIn: 1, current: 1), .ignore)
            XCTAssertEqual(ObserverRestoration(status: status, enabled: true, startedIn: 1, current: 2), .ignore)
        }
    }

    func testNewPermissionDoesNotBlockPreviouslyRequestedTypes() {
        let sleep = HealthMetric.sleep.id
        let pulse = HKQuantityTypeIdentifier.heartRate.rawValue
        let first = ReadAuthorization(statuses: [sleep: .shouldRequest, pulse: .shouldRequest])
        XCTAssertEqual(first.access, .needsRequest)
        XCTAssertEqual(first.pending, [sleep, pulse])
        XCTAssertFalse(first.canQuery(sleep))
        let upgrade = ReadAuthorization(statuses: [sleep: .unnecessary, pulse: .shouldRequest])
        XCTAssertEqual(upgrade.access, .requested)
        XCTAssertEqual(upgrade.pending, [pulse])
        XCTAssertTrue(upgrade.canQuery(sleep))
        XCTAssertFalse(upgrade.canQuery(pulse))
        let guide = AuthorizationState(access: upgrade.access, readableCount: 1, isRefreshing: false,
                                       hasPendingTypes: !upgrade.pending.isEmpty)
        XCTAssertTrue(guide.connected)
        XCTAssertTrue(guide.needsGuide)
        XCTAssertTrue(guide.canRequest)
        XCTAssertTrue(guide.requestsAuthorization)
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

    func testUnknownAlongsideAlreadyAskedTypeFailsCheckWithoutOfferingAuthorization() {
        let status = ReadAuthorization(statuses: ["sleep": .unnecessary, "pulse": .unknown])
        XCTAssertEqual(status.access, .failed)
        XCTAssertTrue(status.pending.isEmpty)
        XCTAssertFalse(status.canQuery("sleep"))
        XCTAssertFalse(status.canQuery("pulse"))
        let state = AuthorizationState(access: status.access, readings: TodayReadings(), isRefreshing: false,
                                       hasPendingTypes: !status.pending.isEmpty)
        XCTAssertEqual(state.status, "检查失败")
        XCTAssertTrue(state.message.contains("重试"))
        XCTAssertTrue(state.canRequest)
        XCTAssertFalse(state.requestsAuthorization)
    }

    func testUnknownAlongsideRequestableTypeDoesNotBecomePartialAccess() {
        let status = ReadAuthorization(statuses: ["sleep": .shouldRequest, "pulse": .unknown])
        XCTAssertEqual(status.access, .failed)
        XCTAssertEqual(status.pending, ["sleep"])
        XCTAssertFalse(status.canQuery("pulse"))
        XCTAssertEqual(ObserverRestoration(status: status, enabled: true, startedIn: 1, current: 1), .retry)
        let state = AuthorizationState(access: status.access, readings: TodayReadings(), isRefreshing: false,
                                       hasPendingTypes: !status.pending.isEmpty)
        XCTAssertFalse(state.hasPendingTypes)
        XCTAssertEqual(state.status, "检查失败")
        XCTAssertTrue(state.canRequest)
        XCTAssertFalse(state.requestsAuthorization)
    }

    func testEmptyAndThreeWayAuthorizationChecksRejectPreviousReadings() {
        let empty = ReadAuthorization(statuses: [:])
        let mixed = ReadAuthorization(statuses: ["sleep": .unnecessary, "pulse": .unknown, "steps": .shouldRequest])
        XCTAssertTrue(empty.pending.isEmpty)
        XCTAssertEqual(mixed.pending, ["steps"])
        var previous = TodayReadings()
        previous.prepare(for: DashboardDay(at: Date(timeIntervalSince1970: 43200)), access: .requested)
        previous.dashboard = Dashboard(activity: ActivityReadings(minutes: 20))
        XCTAssertEqual(previous.readableCount, 1)
        for check in [empty, mixed] {
            XCTAssertEqual(check.access, .failed)
            XCTAssertFalse(check.canQuery("sleep"))
            XCTAssertEqual(ObserverRestoration(status: check, enabled: true, startedIn: 2, current: 2), .retry)
            let state = AuthorizationState(access: check.access, readings: previous, isRefreshing: false,
                                           hasPendingTypes: !check.pending.isEmpty)
            XCTAssertEqual(state.readableCount, 0)
            XCTAssertEqual(state.status, "检查失败")
            XCTAssertTrue(state.canRequest)
            XCTAssertFalse(state.requestsAuthorization)
        }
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

    func testFreshInstallationDoesNotEnableBackgroundOnFirstReadableRefresh() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = BackgroundPreference(from: defaults)
        XCTAssertFalse(preference.enabled)
        XCTAssertFalse(preference.shouldEnable(for: .requested))
        XCTAssertNil(defaults.object(forKey: "WatchHealth.observersRequested"))
    }

    func testExplicitBackgroundChoicePersistsAcrossRefreshAndRelaunch() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var preference = BackgroundPreference(from: defaults)
        preference.setEnabled(true, in: defaults)
        let restored = BackgroundPreference(from: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertTrue(restored.shouldEnable(for: .requested))
        XCTAssertFalse(restored.shouldEnable(for: .failed))
        XCTAssertFalse(restored.shouldEnable(for: .needsRequest))
        preference.setEnabled(false, in: defaults)
        XCTAssertFalse(preference.shouldEnable(for: .requested))
        let restarted = BackgroundPreference(from: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertFalse(restarted.shouldEnable(for: .requested))
    }

    func testBackgroundMessageDoesNotReportDeliveryBeforeRegistrationOrAfterOptOut() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var preference = BackgroundPreference(from: defaults)
        func message(_ access: HealthAccess, retry: DeliveryRetry? = nil, pending: Set<String> = []) -> String {
            preference.message(access: access, retry: retry, hasSyncFailures: false, pendingReadIDs: pending)
        }
        XCTAssertTrue(message(.requested).contains("已关闭"))
        preference.setEnabled(true, in: defaults)
        XCTAssertTrue(message(.checking).contains("等待确认"))
        XCTAssertTrue(message(.failed, retry: .enable).contains("权限检查失败"))
        XCTAssertTrue(message(.requested, retry: .enable).contains("重试"))
        XCTAssertTrue(message(.requested, pending: [HealthMetric.sleep.id]).contains("部分指标待授权"))
        XCTAssertTrue(message(.requested).contains("已启用"))
        preference.setEnabled(false, in: defaults)
        XCTAssertTrue(message(.requested, retry: .disable).contains("尚未完全关闭"))
        XCTAssertTrue(message(.requested).contains("已关闭"))
    }

    @MainActor
    func testRegistrationRetryNeverChangesBackgroundChoice() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var preference = BackgroundPreference(from: defaults)
        preference.setEnabled(true, in: defaults)
        let store = TestDeliveryStore()
        let delivery = BackgroundDelivery()
        store.failures = [HealthMetric.sleep.id]
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        let enabled = await delivery.enable(using: store)
        XCTAssertFalse(enabled)
        DeliveryRetry.save(enabled ? nil : .enable, in: defaults)
        let retry = BackgroundPreference(from: defaults)
        XCTAssertTrue(retry.shouldEnable(for: .requested))
        XCTAssertEqual(DeliveryRetry.load(enabled: retry.enabled, from: defaults), .enable)
        store.failures = []
        store.registrations = []
        let retried = await delivery.enable(using: store)
        XCTAssertTrue(retried)
        XCTAssertEqual(store.registrations, [HealthMetric.sleep.id])
        DeliveryRetry.save(retried ? nil : .enable, in: defaults)
        XCTAssertNil(DeliveryRetry.load(enabled: retry.enabled, from: defaults))
        XCTAssertTrue(BackgroundPreference(from: defaults).enabled)
        preference.setEnabled(false, in: defaults)
        store.failures = [HealthMetric.sleep.id]
        let disabled = await delivery.disable(using: store)
        XCTAssertFalse(disabled)
        XCTAssertEqual(store.stops, store.starts)
        DeliveryRetry.save(disabled ? nil : .disable, in: defaults)
        XCTAssertFalse(BackgroundPreference(from: defaults).shouldEnable(for: .requested))
        XCTAssertEqual(DeliveryRetry.load(enabled: preference.enabled, from: defaults), .disable)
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

    @MainActor
    func testDeliveryReinstallsAfterAllTargetsBecomePendingAndOneReturns() async {
        let store = TestDeliveryStore()
        let delivery = BackgroundDelivery()
        let sleep = HealthMetric.sleep.id
        let all = Set(DeliveryTargets.all.map(\.id))
        store.pendingReadIDs = all
        delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
        let waiting = await delivery.enable(using: store)
        XCTAssertTrue(waiting)
        XCTAssertEqual(store.starts, 0)
        XCTAssertTrue(store.registrations.isEmpty)
        for attempt in 1...2 {
            store.pendingReadIDs.remove(sleep)
            delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
            let enabled = await delivery.enable(using: store)
            XCTAssertTrue(enabled)
            XCTAssertEqual(store.starts, attempt)
            XCTAssertEqual(store.registrations, Array(repeating: sleep, count: attempt))
            store.pendingReadIDs = all
            delivery.install(using: store, onFailure: { _ in }, onUpdate: { _ in })
            XCTAssertEqual(store.stops, attempt)
        }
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
