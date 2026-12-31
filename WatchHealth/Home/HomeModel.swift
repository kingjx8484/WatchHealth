import Foundation
import HealthKit
import Observation

struct RefreshQueue {
    private(set) var pending: Set<String>?

    mutating func enqueue(requesting identifiers: Set<String>) {
        if pending == nil || !identifiers.isEmpty { pending = identifiers }
    }

    mutating func take() -> Set<String>? {
        defer { pending = nil }
        return pending
    }
}

struct ForegroundSnapshots {
    let batches: [[HealthMetric]]
    let blocked: [String]

    init(metrics: [HealthMetric], authorization: ReadAuthorization) {
        let eligible = metrics.filter { authorization.canQuery($0.id) }
        blocked = metrics.compactMap { authorization.canQuery($0.id) ? nil : $0.id }
        batches = HealthReadBatches.split(eligible)
    }
}

@MainActor
final class PassiveAccessCheck {
    private var pending: Task<ReadAuthorization, Never>?

    func start(_ check: @escaping @Sendable () async -> ReadAuthorization) -> Task<ReadAuthorization, Never> {
        if let pending, !pending.isCancelled { return pending }
        let task = Task<ReadAuthorization, Never> { @MainActor [weak self] in
            guard !Task.isCancelled else { return ReadAuthorization(access: .failed) }
            let status = await check()
            guard !Task.isCancelled else { return ReadAuthorization(access: .failed) }
            self?.pending = nil
            return status
        }
        pending = task
        return task
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

@MainActor
@Observable
final class RefreshCoordinator {
    @ObservationIgnored private var queue = RefreshQueue()
    private var worker: Task<Void, Never>?
    var isRunning: Bool { worker != nil }
    var hasPending: Bool { queue.pending != nil }

    func submit(requesting identifiers: Set<String> = [], refresh: @escaping @MainActor @Sendable (Set<String>) async -> Void) async {
        queue.enqueue(requesting: identifiers)
        if let worker {
            await worker.value
            return
        }
        let task = Task<Void, Never> { @MainActor [self] in
            while !Task.isCancelled, let requested = queue.take() {
                await refresh(requested)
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
    let waterReminders: WaterReminders
    let celebrations = GoalCelebrations()
    var todayCardPreferences = TodayCardPreferences.load() {
        didSet { todayCardPreferences.save() }
    }
    let exports = ExportSession()
    private(set) var readings = TodayReadings()
    private var reports = ReportVersions()
    private let cache = SampleCache()
    private let delivery = BackgroundDelivery()
    private let watchSender = WatchSnapshotSender()
    private static let observerDelay = Duration.milliseconds(300)
    @ObservationIgnored private var watchGate = WatchSnapshotGate()
    @ObservationIgnored private var watchDependencies: Task<Void, Never>?
    @ObservationIgnored private var foregroundMetricsReady = false
    private var background = BackgroundPreference()
    var backgroundEnabled: Bool { background.enabled }
    private(set) var updatingDelivery = false
    private static let retryKey = "WatchHealth.pendingSyncs"
    @ObservationIgnored private var maintenance: Task<Void, Never>?
    @ObservationIgnored private var pending: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var signals = SyncSignals()
    private let refreshes = RefreshCoordinator()
    private let passiveAccess = PassiveAccessCheck()
    private var failedSyncs = Set(UserDefaults.standard.stringArray(forKey: HomeModel.retryKey) ?? []) {
        didSet {
            if failedSyncs != oldValue {
                UserDefaults.standard.set(Array(failedSyncs), forKey: Self.retryKey)
            }
        }
    }
    private var pendingDelivery = DeliveryRetry.load(enabled: BackgroundPreference().enabled) {
        didSet { DeliveryRetry.save(pendingDelivery) }
    }
    private var deliveryUnavailable: Bool { pendingDelivery != nil }
    private(set) var generation = 0
    private var revisions: [String: Int] = [:]
    private(set) var access: HealthAccess = .checking
    var showsReadGuide = false
    private(set) var readRequestFailed = false
    var currentReadings: TodayReadings { readings.visible(for: DashboardDay(at: Date()), access: access) }
    var snapshots: [String: MetricSnapshot] { readings.snapshots }
    var isRefreshing: Bool { refreshes.isRunning }
    private var hasSyncFailures: Bool { !failedSyncs.isSubset(of: manager?.pendingReadIDs ?? []) }

    init() {
        waterReminders = WaterReminders(log: log, goals: goals)
        log.onUnavailable = { [weak self] in self?.refreshWaterState() }
        log.onCommit = { [weak self] day, before, after in
            guard let self else { return }
            self.celebrations.committed(day: day, before: before, after: after, goals: self.goals.values)
            if before.cups != after.cups { self.refreshWaterState() }
        }
    }

    var syncMessage: String? {
        if hasSyncFailures { return "部分指标未能同步，请解锁设备后下拉重试。" }
        return nil
    }

    var deliveryRetryMessage: String? {
        deliveryUnavailable && !updatingDelivery ? backgroundMessage : nil
    }

    var backgroundMessage: String {
        if updatingDelivery { return "正在更新后台设置…" }
        return background.message(access: access, retry: pendingDelivery, hasSyncFailures: hasSyncFailures,
                                  pendingReadIDs: manager?.pendingReadIDs ?? [])
    }

    var authorization: AuthorizationState {
        AuthorizationState(access: access, readings: currentReadings, isRefreshing: isRefreshing,
                           hasPendingTypes: manager?.pendingReadIDs.isEmpty == false)
    }

    var needsAccessGuide: Bool { authorization.needsGuide }

    var readStatus: HealthReadStatus {
        HealthReadStatus(access: access, pending: manager?.pendingReadIDs ?? [], readings: currentReadings,
                         isRefreshing: isRefreshing)
    }

    func setBackgroundEnabled(_ enabled: Bool) async {
        guard !updatingDelivery, let manager, !enabled || access == .requested else { return }
        background.setEnabled(enabled)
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

    private func applyAuthorization(_ status: ReadAuthorization, to source: HealthKitManager) -> HealthKitManager {
        exports.revalidate(status)
        var updated = source
        updated.readAuthorization = status
        manager = updated
        return updated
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
            let status = await passiveAccess.start { [manager] in await manager.accessStatus() }.value
            guard !Task.isCancelled, !isRefreshing, access != .requested else { return }
            let plan = ObserverRestoration(status: status, enabled: backgroundEnabled, startedIn: startedIn, current: generation)
            guard plan != .ignore else { return }
            manager = applyAuthorization(status, to: manager)
            guard plan == .install else {
                delivery.stopObservers(using: manager)
                pendingDelivery = plan == .retry ? .enable : nil
                return
            }
            if pendingDelivery != .enable || updatingDelivery { installObservers(using: manager) }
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
        guard canPublish(generation), let manager, !Task.isCancelled else { return }
        let revision = reports[.dashboard]
        let startedIn = generation
        if foregroundMetricsReady {
            do { try await Task.sleep(for: Self.observerDelay) } catch { return }
            guard !Task.isCancelled, revision == reports[.dashboard], canPublish(startedIn) else { return }
        }
        let dashboard = await manager.dashboard(at: Date())
        guard !Task.isCancelled, revision == reports[.dashboard], canPublish(startedIn) else { return }
        readings.dashboard = dashboard
        if watchGate.finishDashboard(revision: revision) { publishCompletedReport() }
    }

    private func publishCompletedReport() {
        let now = Date()
        let cards = TodayCards(readings: readings, day: DashboardDay(at: now), access: access, refreshing: false,
                               counts: nil, goals: goals.values, pendingReadIDs: manager?.pendingReadIDs ?? [])
        celebrations.report(cards, at: now)
        publishSnapshot()
    }

    private func publishSnapshot() {
        let now = Date()
        let snapshot: WatchSnapshot
        if access == .requested {
            guard let report = WatchSnapshot(readings: readings, access: access, at: now, goals: goals.values,
                                             pending: manager?.pendingReadIDs ?? []) else { return }
            snapshot = report
        } else {
            snapshot = .clear(for: access, at: now)
        }
        WidgetSnapshotStore.publish(snapshot)
        watchSender.send(snapshot)
    }

    func confirmGoal(_ change: GoalChange) {
        guard change.canConfirm(in: goals.values) else { return }
        goals.confirm(change)
        if change.setting == .sleep, watchGate.isReady(revision: reports[.dashboard]) { publishSnapshot() }
    }

    func prepareWatch() {
        watchSender.prepare(log: log, goals: goals)
    }

    func publishWater() {
        watchSender.publishWater()
        refreshWaterState()
    }

    private func refreshWaterState() {
        celebrations.reconcileWater(waterReminders.today)
        waterReminders.refresh()
    }

    func changeDrink(_ milliliters: Int?) {
        let now = Date()
        log.record(at: now) { counts in
            if let milliliters { counts.drink(milliliters, at: now) }
            else { counts.undoDrink() }
        }
        watchSender.publishWater()
    }

    private func scheduleWatchDependencies() {
        watchDependencies?.cancel()
        watchSender.invalidate()
        guard foregroundMetricsReady, let manager else { return }
        let startedIn = generation
        let revision = reports[.dashboard]
        watchDependencies = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.observerDelay) } catch { return }
            guard let self else { return }
            let identifiers = [HKQuantityTypeIdentifier.stepCount.rawValue, HKQuantityTypeIdentifier.restingHeartRate.rawValue,
                               HKQuantityTypeIdentifier.activeEnergyBurned.rawValue, HKQuantityTypeIdentifier.appleExerciseTime.rawValue]
            for metric in HealthMetric.all where identifiers.contains(metric.id) && manager.canQuery(metric.sampleType) {
                guard !Task.isCancelled, self.canPublish(startedIn), revision == self.reports[.dashboard] else { return }
                await self.loadSnapshot(metric, using: manager)
            }
            guard !Task.isCancelled, self.canPublish(startedIn), revision == self.reports[.dashboard] else { return }
            if self.watchGate.finishMetrics(currentRevision: revision) { self.publishCompletedReport() }
        }
    }

    func refreshIfDayChanged() async {
        let now = Date()
        guard !log.isCurrent(at: now) || readings.needsDayRefresh(for: DashboardDay(at: now)) else { return }
        await refresh()
    }

    func suspendReadings() {
        passiveAccess.cancel()
        invalidateReadings(preservingWatchOrder: false)
        refreshes.cancel()
    }

    private func invalidateReadings(preservingWatchOrder: Bool) {
        maintenance?.cancel()
        maintenance = nil
        for (identifier, work) in pending where !signals.hasObserver(identifier) { work.cancel() }
        exports.discardPrepared()
        generation += 1
        watchDependencies?.cancel()
        watchDependencies = nil
        watchSender.invalidate(resetRefresh: true, preservingOrder: preservingWatchOrder)
        foregroundMetricsReady = false
        watchGate = WatchSnapshotGate()
        readings = TodayReadings()
        access = .checking
    }

    func refresh(requesting identifiers: Set<String> = []) async {
        guard !Task.isCancelled else { return }
        var selected = identifiers
        if !identifiers.isEmpty {
            selected = authorization.remainingSelection(identifiers, pending: manager?.pendingReadIDs ?? [])
            guard !selected.isEmpty else { return }
            passiveAccess.cancel()
        }
        invalidateReadings(preservingWatchOrder: true)
        let today = log.load(at: Date())
        celebrations.beginDay(today)
        publishWater()
        guard let manager else {
            exports.finishSharing()
            access = .unavailable
            publishSnapshot()
            return
        }
        await refreshes.submit(requesting: selected) { [self] requested in
            await refreshAll(using: manager, requesting: requested)
        }
    }

    private func canPublish(_ version: Int, at now: Date = Date()) -> Bool {
        readings.accepts(version, current: generation, access: access, today: DashboardDay(at: now))
    }

    private func refreshAll(using source: HealthKitManager, requesting identifiers: Set<String>) async {
        let startedIn = generation
        if !backgroundEnabled && deliveryUnavailable {
            await updateDelivery(.disable, using: source)
            guard startedIn == generation, !Task.isCancelled else { return }
        }
        let status: ReadAuthorization
        var requestFailed = false
        if identifiers.isEmpty {
            status = await passiveAccess.start { await source.accessStatus() }.value
        } else {
            do {
                status = try await source.requestReadAccess(identifiers)
            } catch {
                guard startedIn == generation, !Task.isCancelled else { return }
                requestFailed = true
                status = await source.accessStatus()
            }
        }
        guard startedIn == generation, !Task.isCancelled else { return }
        readRequestFailed = requestFailed
        let manager = applyAuthorization(status, to: source)
        access = status.access
        let now = Date()
        readings.prepare(for: DashboardDay(at: now), access: access)
        guard access == .requested else {
            publishSnapshot()
            if backgroundEnabled {
                delivery.stopObservers(using: manager)
                pendingDelivery = access == .failed ? .enable : nil
            }
            return
        }
        guard !refreshes.hasPending else { return }

        if !log.isCurrent(at: now) { log.load(at: now) }
        reports.refresh()
        let foregroundRevision = reports[.dashboard]
        if background.shouldEnable(for: access) {
            if updatingDelivery {
                installObservers(using: manager)
            } else {
                await updateDelivery(.enable, using: manager)
            }
        }
        guard canPublish(startedIn), !Task.isCancelled, !refreshes.hasPending else { return }
        let plan = ForegroundSnapshots(metrics: HealthMetric.all, authorization: manager.readAuthorization)
        for identifier in plan.blocked {
            readings.snapshots[identifier] = MetricSnapshot(latest: .empty, today: .empty)
        }
        for batch in plan.batches {
            guard canPublish(startedIn), !Task.isCancelled, !refreshes.hasPending else { return }
            await withTaskGroup(of: Void.self) { group in
                for metric in batch {
                    group.addTask { [self] in
                        await self.synchronize(metric, pass: .foreground)
                    }
                }
            }
        }
        guard canPublish(startedIn), !Task.isCancelled, !refreshes.hasPending else { return }
        foregroundMetricsReady = true
        if foregroundRevision != reports[.dashboard] {
            scheduleWatchDependencies()
        } else if watchGate.finishMetrics(currentRevision: foregroundRevision) {
            publishCompletedReport()
        }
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
        if pass.readsSnapshot(visible: canPublish(generation), existing: readings.snapshots[metric.id]) {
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
        scheduleWatchDependencies()
    }
}
