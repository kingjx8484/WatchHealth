import Foundation
import HealthKit
import Observation

struct RefreshQueue {
    enum Intent { case refresh, requestAccess }
    private(set) var pending: Intent?

    mutating func enqueue(requestAccess: Bool) {
        if pending != .requestAccess { pending = requestAccess ? .requestAccess : .refresh }
    }

    mutating func take() -> Intent? {
        defer { pending = nil }
        return pending
    }
}

@MainActor
@Observable
final class RefreshCoordinator {
    @ObservationIgnored private var queue = RefreshQueue()
    private var worker: Task<Void, Never>?
    var isRunning: Bool { worker != nil }
    var hasPending: Bool { queue.pending != nil }

    func submit(requestAccess: Bool, refresh: @escaping @MainActor @Sendable (Bool) async -> Void) async {
        queue.enqueue(requestAccess: requestAccess)
        if let worker {
            await worker.value
            return
        }
        let task = Task<Void, Never> { @MainActor [self] in
            while !Task.isCancelled, let intent = queue.take() {
                await refresh(intent == .requestAccess)
            }
            if !Task.isCancelled { worker = nil }
        }
        worker = task
        await task.value
    }

    func cancel() {
        queue = RefreshQueue()
        worker?.cancel()
        worker = nil
    }
}

struct SyncSignals {
    private var queued: Set<String> = []
    private var observed: Set<String> = []

    mutating func enqueue(_ id: String, fromObserver: Bool, busy: Bool) {
        if fromObserver { observed.insert(id) }
        if busy { queued.insert(id) }
    }

    func hasObserver(_ id: String) -> Bool { observed.contains(id) }
    mutating func takeRepeat(_ id: String) -> Bool { queued.remove(id) != nil }

    mutating func finish(_ id: String) -> Bool {
        queued.remove(id)
        return observed.remove(id) != nil
    }
}

struct ReportVersions {
    enum Scope { case dashboard, sleep, vitals, analysis }
    private var versions: [Scope: Int] = [:]
    subscript(_ scope: Scope) -> Int { versions[scope, default: 0] }

    mutating func refresh() {
        for scope in [Scope.dashboard, .sleep, .vitals, .analysis] { versions[scope, default: 0] += 1 }
    }

    mutating func invalidate(_ id: String) {
        if id == HealthMetric.sleep.id {
            refresh()
            return
        }
        versions[.dashboard, default: 0] += 1
        let identifier = HKQuantityTypeIdentifier(rawValue: id)
        let vitals: [HKQuantityTypeIdentifier] = [.heartRate, .heartRateVariabilitySDNN, .respiratoryRate,
                                                 .oxygenSaturation, .appleSleepingWristTemperature]
        let analysis: [HKQuantityTypeIdentifier] = [.heartRateVariabilitySDNN, .restingHeartRate, .timeInDaylight, .appleExerciseTime]
        if vitals.contains(identifier) { versions[.vitals, default: 0] += 1 }
        if analysis.contains(identifier) { versions[.analysis, default: 0] += 1 }
    }
}

@MainActor
@Observable
final class HomeModel {
    private(set) var manager: HealthKitManager? = HealthKitManager()
    let log = DailyLog()
    let goals = GoalPreferences()
    let exports = ExportSession()
    private(set) var readings = TodayReadings()
    private var reports = ReportVersions()
    private let cache = SampleCache()
    private let delivery = BackgroundDelivery()
    private static let observerKey = "WatchHealth.observersRequested"
    private(set) var backgroundEnabled = UserDefaults.standard.bool(forKey: HomeModel.observerKey)
    private(set) var updatingDelivery = false
    private static let retryKey = "WatchHealth.pendingSyncs"
    @ObservationIgnored private var maintenance: Task<Void, Never>?
    @ObservationIgnored private var pending: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var signals = SyncSignals()
    private let refreshes = RefreshCoordinator()
    private var failedSyncs = Set(UserDefaults.standard.stringArray(forKey: HomeModel.retryKey) ?? []) {
        didSet {
            if failedSyncs != oldValue {
                UserDefaults.standard.set(Array(failedSyncs), forKey: Self.retryKey)
            }
        }
    }
    private var pendingDelivery = DeliveryRetry.load(enabled: UserDefaults.standard.bool(forKey: HomeModel.observerKey)) {
        didSet { DeliveryRetry.save(pendingDelivery) }
    }
    private var deliveryUnavailable: Bool { pendingDelivery != nil }
    private(set) var generation = 0
    private var revisions: [String: Int] = [:]
    private(set) var access: HealthAccess = .checking
    var snapshots: [String: MetricSnapshot] { readings.snapshots }
    var isRefreshing: Bool { refreshes.isRunning }
    private var hasSyncFailures: Bool { !failedSyncs.isSubset(of: manager?.pendingReadIDs ?? []) }

    var syncMessage: String? {
        if hasSyncFailures { return "部分指标未能同步，请解锁设备后下拉重试。" }
        if deliveryUnavailable && !updatingDelivery { return backgroundMessage }
        return nil
    }

    var backgroundMessage: String {
        if updatingDelivery { return "正在更新后台设置…" }
        if !backgroundEnabled {
            return deliveryUnavailable ? "已停止监听，系统投递尚未完全关闭，下拉可重试。" : "后台同步已关闭，仍可在前台刷新。"
        }
        if deliveryUnavailable { return "部分后台更新未能启用，解锁后下拉重试。" }
        if access != .requested { return "等待确认健康数据读取权限。" }
        if hasSyncFailures { return "有未完成的同步，解锁或回到前台后重试。" }
        return DeliveryTargets(pendingReadIDs: manager?.pendingReadIDs ?? []).status
    }

    var authorization: AuthorizationState {
        AuthorizationState(access: access, readings: readings, isRefreshing: isRefreshing,
                           hasPendingTypes: access == .requested && manager?.pendingReadIDs.isEmpty == false)
    }

    var needsAccessGuide: Bool { authorization.needsGuide }

    func setBackgroundEnabled(_ enabled: Bool) async {
        guard !updatingDelivery, let manager, !enabled || access == .requested else { return }
        backgroundEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.observerKey)
        await updateDelivery(enabled ? .enable : .disable, using: manager)
    }

    private func updateDelivery(_ action: DeliveryRetry, using manager: HealthKitManager) async {
        guard !updatingDelivery, backgroundEnabled == (action == .enable) else { return }
        updatingDelivery = true
        defer { updatingDelivery = false }
        pendingDelivery = action
        if action == .enable {
            installObservers(using: manager)
            if await delivery.enable(using: manager) { pendingDelivery = nil }
        } else {
            if await delivery.disable(using: manager) { pendingDelivery = nil }
        }
    }

    private func installObservers(using manager: HealthKitManager) {
        delivery.install(using: manager, onFailure: { [weak self] metric in
            self?.pendingDelivery = .enable
            self?.failedSyncs.insert(metric.id)
        }) { [weak self] metric in
            guard let self else { return }
            await self.synchronize(metric, pass: .observer)
        }
    }

    func retryPendingSyncs() async {
        guard var manager else { return }
        guard backgroundEnabled else {
            if pendingDelivery == .disable { await updateDelivery(.disable, using: manager) }
            return
        }
        if access != .requested {
            guard !isRefreshing else { return }
            let startedIn = generation
            let status = await manager.accessStatus()
            guard !Task.isCancelled, !isRefreshing, access != .requested else { return }
            let plan = ObserverRestoration(status: status, enabled: backgroundEnabled, startedIn: startedIn, current: generation)
            switch plan {
            case .ignore: return
            case .stop, .retry:
                exports.revalidate(status)
                delivery.stopObservers(using: manager)
                pendingDelivery = plan == .retry ? .enable : nil
                return
            case .install(let pendingIDs):
                exports.revalidate(status)
                manager.pendingReadIDs = pendingIDs
                self.manager = manager
                if pendingDelivery != .enable || updatingDelivery { installObservers(using: manager) }
            }
        }
        if pendingDelivery == .enable { await updateDelivery(.enable, using: manager) }
        for metric in HealthMetric.all where failedSyncs.contains(metric.id) {
            guard backgroundEnabled else { return }
            await synchronize(metric, pass: .observer)
        }
    }

    func revision(for metric: HealthMetric) -> String {
        "\(metric.id):\(generation):\(revisions[metric.id, default: 0])"
    }

    func reportRequest(active: Bool, at now: Date = Date(), calendar: Calendar = .current,
                       scope: ReportVersions.Scope = .dashboard) -> ReportRequest? {
        ReportRequest(at: now, calendar: calendar, loadedDay: readings.day, access: access,
                      active: active, revision: reports[scope])
    }

    func loadDashboard() async {
        let now = Date()
        guard canPublish(generation, at: now), let manager, !Task.isCancelled else { return }
        let revision = reports[.dashboard]
        let startedIn = generation
        let dashboard = await manager.dashboard(at: now)
        guard !Task.isCancelled, revision == reports[.dashboard], canPublish(startedIn) else { return }
        readings.dashboard = dashboard
    }

    func refreshIfDayChanged() async {
        let now = Date()
        guard !log.isCurrent(at: now) || readings.needsDayRefresh(for: DashboardDay(at: now)) else { return }
        await refresh()
    }

    func suspendReadings() {
        invalidateReadings()
        refreshes.cancel()
    }

    private func invalidateReadings() {
        maintenance?.cancel()
        maintenance = nil
        for (identifier, work) in pending where !signals.hasObserver(identifier) { work.cancel() }
        exports.discardPrepared()
        generation += 1
        readings = TodayReadings()
        access = .checking
    }

    func refresh(requestAccess: Bool = false) async {
        guard !Task.isCancelled else { return }
        invalidateReadings()
        log.load(at: Date())
        guard let manager else {
            exports.finishSharing()
            access = .unavailable
            return
        }
        await refreshes.submit(requestAccess: requestAccess) { [self] request in
            await refreshAll(using: manager, requestAccess: request)
        }
    }

    private func canPublish(_ version: Int, at now: Date = Date()) -> Bool {
        readings.accepts(version, current: generation, access: access, today: DashboardDay(at: now))
    }

    private func refreshAll(using source: HealthKitManager, requestAccess: Bool) async {
        let startedIn = generation
        if !backgroundEnabled && deliveryUnavailable {
            await setBackgroundEnabled(false)
            guard startedIn == generation, !Task.isCancelled else { return }
        }
        let status = await source.accessStatus(requestAccess: requestAccess)
        guard startedIn == generation, !Task.isCancelled else { return }
        exports.revalidate(status)
        var manager = source
        manager.pendingReadIDs = status.pending
        self.manager = manager
        access = status.access
        let now = Date()
        readings.prepare(for: DashboardDay(at: now), access: access)
        guard access == .requested else {
            if backgroundEnabled {
                delivery.stopObservers(using: manager)
                pendingDelivery = access == .failed ? .enable : nil
            }
            return
        }
        guard !refreshes.hasPending else { return }

        log.load(at: now)
        reports.refresh()
        if backgroundEnabled && updatingDelivery {
            installObservers(using: manager)
        } else if backgroundEnabled || UserDefaults.standard.object(forKey: Self.observerKey) == nil {
            await setBackgroundEnabled(true)
        }
        for metric in HealthMetric.all {
            guard startedIn == generation, !Task.isCancelled, !refreshes.hasPending else { return }
            guard manager.canQuery(metric.sampleType) else {
                readings.snapshots[metric.id] = MetricSnapshot(latest: .empty, today: .empty)
                continue
            }
            await synchronize(metric, pass: .foreground)
        }
        guard canPublish(startedIn), !Task.isCancelled, !refreshes.hasPending else { return }
        maintenance = Task(priority: .utility) { @MainActor [self] in
            for metric in HealthMetric.all {
                guard canPublish(startedIn), !Task.isCancelled else { return }
                await synchronize(metric, pass: .maintenance)
            }
        }
    }

    private func loadSnapshot(_ metric: HealthMetric, using manager: HealthKitManager) async {
        let startedIn = generation
        let revision = revision(for: metric)
        let now = Date()
        guard canPublish(startedIn, at: now) else { return }
        let snapshot = await manager.snapshot(for: metric, at: now)
        guard !Task.isCancelled, canPublish(startedIn), revision == self.revision(for: metric) else { return }
        if !snapshot.latest.hasValue { exports.invalidate(metricID: metric.id) }
        if readings.replace(snapshot, for: metric.id) { invalidateReports(for: metric) }
    }

    private func synchronize(_ metric: HealthMetric, pass: SyncPass) async {
        guard !Task.isCancelled, let source = manager, source.canQuery(metric.sampleType) else { return }
        if pass.readsSnapshot(visible: canPublish(generation)) {
            if pass == .observer { invalidateReports(for: metric) }
            await loadSnapshot(metric, using: source)
        }
        guard pass.waitsForCache else { return }
        while let cancelled = pending[metric.id], cancelled.isCancelled {
            await cancelled.value
        }
        guard !Task.isCancelled, manager?.canQuery(metric.sampleType) == true else { return }
        signals.enqueue(metric.id, fromObserver: pass == .observer, busy: pending[metric.id] != nil)
        if let work = pending[metric.id] {
            await work.value
            return
        }
        let work = Task<Void, Never> { @MainActor [self] in
            repeat {
                guard !Task.isCancelled, let current = self.manager,
                      let action = CacheAction(permitted: current.canQuery(metric.sampleType), observed: signals.hasObserver(metric.id),
                                               snapshot: readings.snapshots[metric.id]) else { break }
                await maintainCache(metric, using: current, action: action)
            } while signals.takeRepeat(metric.id)
            _ = signals.finish(metric.id)
            pending[metric.id] = nil
        }
        pending[metric.id] = work
        await work.value
    }

    private func maintainCache(_ metric: HealthMetric, using manager: HealthKitManager, action: CacheAction) async {
        do {
            switch action {
            case .discard:
                try await cache.discard(metric)
            case .synchronize:
                _ = try await cache.synchronize(metric, using: manager)
            }
            failedSyncs.remove(metric.id)
        } catch is CancellationError {
            if !Task.isCancelled { failedSyncs.insert(metric.id) }
            return
        } catch {
            guard !Task.isCancelled else { return }
            failedSyncs.insert(metric.id)
        }
    }

    private func invalidateReports(for metric: HealthMetric) {
        revisions[metric.id, default: 0] += 1
        reports.invalidate(metric.id)
    }
}
