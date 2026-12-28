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
final class HomeModel {
    let manager = HealthKitManager()
    let log = DailyLog()
    let goals = GoalPreferences()
    private(set) var readings = TodayReadings()
    private(set) var dashboardRevision = 0
    private let cache = SampleCache()
    private let delivery = BackgroundDelivery()
    private static let observerKey = "WatchHealth.observersRequested"
    private static let disableKey = "WatchHealth.pendingDeliveryDisable"
    private(set) var backgroundEnabled = UserDefaults.standard.bool(forKey: HomeModel.observerKey)
    private(set) var updatingDelivery = false
    private static let retryKey = "WatchHealth.pendingSyncs"
    @ObservationIgnored private var pending: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var queued: Set<String> = []
    @ObservationIgnored private var observerWork: Set<String> = []
    @ObservationIgnored private var refreshQueue = RefreshQueue()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    private var failedSyncs = Set(UserDefaults.standard.stringArray(forKey: HomeModel.retryKey) ?? []) {
        didSet {
            if failedSyncs != oldValue {
                UserDefaults.standard.set(Array(failedSyncs), forKey: Self.retryKey)
            }
        }
    }
    private var deliveryUnavailable = UserDefaults.standard.bool(forKey: HomeModel.disableKey)
    private(set) var generation = 0
    private var revisions: [String: Int] = [:]
    private(set) var access: HealthAccess = .checking
    var snapshots: [String: MetricSnapshot] { readings.snapshots }
    private(set) var isRefreshing = false

    var syncMessage: String? {
        if !failedSyncs.isEmpty { return "部分指标未能同步，请解锁设备后下拉重试。" }
        if deliveryUnavailable { return backgroundMessage }
        return nil
    }

    var backgroundMessage: String {
        if updatingDelivery { return "正在更新后台设置…" }
        if !backgroundEnabled {
            return deliveryUnavailable ? "已停止监听，系统投递尚未完全关闭，下拉可重试。" : "后台同步已关闭，仍可在前台刷新。"
        }
        if deliveryUnavailable { return "部分后台更新未能启用，解锁后下拉重试。" }
        if access != .requested { return "等待确认健康数据读取权限。" }
        if !failedSyncs.isEmpty { return "有未完成的同步，解锁或回到前台后重试。" }
        return "已启用心率、睡眠和血氧投递，更新时间由系统决定。"
    }

    var authorization: AuthorizationState {
        AuthorizationState(access: access, readableCount: readings.readableCount, isRefreshing: isRefreshing)
    }

    var needsAccessGuide: Bool { authorization.needsGuide }

    func setBackgroundEnabled(_ enabled: Bool) async {
        guard !updatingDelivery, let manager, !enabled || access == .requested else { return }
        updatingDelivery = true
        defer { updatingDelivery = false }
        backgroundEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.observerKey)
        UserDefaults.standard.set(!enabled, forKey: Self.disableKey)
        if enabled {
            restoreObservers()
            deliveryUnavailable = !(await delivery.enable(using: manager))
        } else {
            deliveryUnavailable = !(await delivery.disable(using: manager))
            UserDefaults.standard.set(deliveryUnavailable, forKey: Self.disableKey)
        }
    }

    func restoreObservers() {
        guard let manager, backgroundEnabled else { return }
        delivery.install(using: manager, onFailure: { [weak self] metric in
            self?.deliveryUnavailable = true
            self?.failedSyncs.insert(metric.id)
        }) { [weak self] metric in
            await self?.synchronize(metric, using: manager, fromObserver: true)
        }
    }

    func retryPendingSyncs() async {
        guard let manager else { return }
        guard backgroundEnabled else {
            if deliveryUnavailable { await setBackgroundEnabled(false) }
            return
        }
        guard deliveryUnavailable || !failedSyncs.isEmpty else { return }
        restoreObservers()
        if deliveryUnavailable { await setBackgroundEnabled(true) }
        for metric in HealthMetric.all where failedSyncs.contains(metric.id) {
            guard backgroundEnabled else { return }
            await synchronize(metric, using: manager, fromObserver: true)
        }
    }

    func revision(for metric: HealthMetric) -> String {
        "\(metric.id):\(generation):\(revisions[metric.id, default: 0])"
    }

    func reportRequest(active: Bool, at now: Date = Date(), calendar: Calendar = .current) -> ReportRequest? {
        ReportRequest(at: now, calendar: calendar, loadedDay: readings.day, access: access,
                      active: active, revision: dashboardRevision)
    }

    func loadDashboard() async {
        let now = Date()
        guard canPublish(generation, at: now), let manager, !Task.isCancelled else { return }
        let revision = dashboardRevision
        let startedIn = generation
        let dashboard = await manager.dashboard(at: now)
        guard !Task.isCancelled, revision == dashboardRevision, canPublish(startedIn) else { return }
        readings.dashboard = dashboard
    }

    func refreshIfDayChanged() async {
        let now = Date()
        guard !log.isCurrent(at: now) || readings.needsDayRefresh(for: DashboardDay(at: now)) else { return }
        await refresh()
    }

    func suspendReadings() {
        invalidateReadings()
        cancelRefresh()
    }

    private func cancelRefresh() {
        refreshQueue = RefreshQueue()
        refreshTask?.cancel()
        refreshTask = nil
        cancelForegroundSyncs()
        isRefreshing = false
    }

    private func cancelForegroundSyncs() {
        for (identifier, work) in pending where !observerWork.contains(identifier) { work.cancel() }
    }

    private func invalidateReadings() {
        generation += 1
        readings = TodayReadings()
        access = .checking
    }

    func refresh(requestAccess: Bool = false) async {
        guard !Task.isCancelled else { return }
        invalidateReadings()
        log.load(at: Date())
        guard let manager else {
            access = .unavailable
            return
        }
        refreshQueue.enqueue(requestAccess: requestAccess)
        if let refreshTask {
            cancelForegroundSyncs()
            await waitForRefresh(refreshTask, version: generation)
            return
        }
        isRefreshing = true
        let work = Task<Void, Never> { @MainActor [self] in
            while !Task.isCancelled, let intent = refreshQueue.take() {
                await refreshAll(using: manager, requestAccess: intent == .requestAccess)
            }
            guard !Task.isCancelled else { return }
            isRefreshing = false
            refreshTask = nil
        }
        refreshTask = work
        await waitForRefresh(work, version: generation)
    }

    private func waitForRefresh(_ work: Task<Void, Never>, version: Int) async {
        await withTaskCancellationHandler {
            await work.value
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == version, self.isRefreshing else { return }
                self.cancelRefresh()
                if self.access == .checking { self.access = .failed }
            }
        }
    }

    private func canPublish(_ version: Int, at now: Date = Date()) -> Bool {
        readings.accepts(version, current: generation, access: access, today: DashboardDay(at: now))
    }

    private func refreshAll(using manager: HealthKitManager, requestAccess: Bool) async {
        let startedIn = generation
        if !backgroundEnabled && deliveryUnavailable {
            await setBackgroundEnabled(false)
            guard startedIn == generation, !Task.isCancelled else { return }
        }
        let status = await manager.accessStatus(requestAccess: requestAccess)
        guard startedIn == generation, !Task.isCancelled else { return }
        access = status
        let now = Date()
        readings.prepare(for: DashboardDay(at: now), access: access)
        guard access == .requested, refreshQueue.pending == nil else { return }

        log.load(at: now)
        dashboardRevision += 1
        if backgroundEnabled || UserDefaults.standard.object(forKey: Self.observerKey) == nil {
            await setBackgroundEnabled(true)
        }
        for metric in HealthMetric.all {
            guard startedIn == generation, !Task.isCancelled, refreshQueue.pending == nil else { return }
            await synchronize(metric, using: manager, fromObserver: false)
        }
    }

    private func synchronize(_ metric: HealthMetric, using manager: HealthKitManager, fromObserver: Bool) async {
        while let cancelled = pending[metric.id], cancelled.isCancelled {
            await cancelled.value
        }
        guard !Task.isCancelled else { return }
        if fromObserver { observerWork.insert(metric.id) }
        if let work = pending[metric.id] {
            queued.insert(metric.id)
            await work.value
            return
        }
        let work = Task<Void, Never> { @MainActor [self] in
            var notifyDetails = fromObserver
            repeat {
                guard !Task.isCancelled else { break }
                await syncOnce(metric, using: manager, notifyDetails: notifyDetails)
                notifyDetails = true
            } while queued.remove(metric.id) != nil
            queued.remove(metric.id)
            observerWork.remove(metric.id)
            pending[metric.id] = nil
        }
        pending[metric.id] = work
        await work.value
    }

    private func syncOnce(_ metric: HealthMetric, using manager: HealthKitManager, notifyDetails: Bool) async {
        let startedIn = generation
        let now = Date()
        var snapshot: MetricSnapshot?
        if canPublish(startedIn, at: now) { snapshot = await manager.snapshot(for: metric, at: now) }
        guard !Task.isCancelled else { return }
        var invalidated = false
        if let snapshot, canPublish(startedIn) {
            invalidated = readings.replace(snapshot, for: metric.id)
            if invalidated { invalidateReports(for: metric) }
        }
        let changed: Bool
        do {
            if let snapshot, case .empty = snapshot.latest {
                try await cache.discard(metric)
                changed = true
            } else {
                changed = try await cache.synchronize(metric, using: manager)
            }
            if let snapshot, case .failed = snapshot.latest {
                failedSyncs.insert(metric.id)
            } else {
                failedSyncs.remove(metric.id)
            }
        } catch is CancellationError {
            if !Task.isCancelled { failedSyncs.insert(metric.id) }
            return
        } catch {
            guard !Task.isCancelled else { return }
            changed = true
            failedSyncs.insert(metric.id)
        }
        guard !Task.isCancelled, canPublish(startedIn) else { return }
        if notifyDetails && changed && !invalidated { invalidateReports(for: metric) }
    }

    private func invalidateReports(for metric: HealthMetric) {
        revisions[metric.id, default: 0] += 1
        dashboardRevision += 1
    }
}
