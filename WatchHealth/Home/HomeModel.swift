import Foundation
import Observation

@MainActor
@Observable
final class HomeModel {
    let manager = HealthKitManager()
    private let cache = SampleCache()
    private let delivery = BackgroundDelivery()
    private let observerKey = "WatchHealth.observersRequested"
    @ObservationIgnored private var pending: [String: Task<Void, Never>] = [:]
    private var failedSyncs: Set<String> = []
    private var deliveryUnavailable = false
    private(set) var revisions: [String: Int] = [:]
    private(set) var access: HealthAccess = .checking
    private(set) var snapshots: [String: MetricSnapshot] = [:]
    private(set) var isRefreshing = false

    var syncMessage: String? {
        if !failedSyncs.isEmpty { return "部分指标未能同步，请解锁设备后下拉重试。" }
        if deliveryUnavailable { return "部分后台更新未能启用，仍可下拉刷新。" }
        return nil
    }

    func restoreObservers() {
        guard let manager, UserDefaults.standard.bool(forKey: observerKey) else { return }
        delivery.install(using: manager, onFailure: { [weak self] in
            self?.deliveryUnavailable = true
        }) { [weak self] metric in
            await self?.synchronize(metric, using: manager, fromObserver: true)
        }
    }

    var readableCount: Int {
        snapshots.values.reduce(into: 0) { count, snapshot in
            if case .value = snapshot.latest { count += 1 }
        }
    }

    func refresh(requestAccess: Bool = false) async {
        guard !isRefreshing else { return }
        guard let manager else {
            access = .unavailable
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }
        access = await manager.accessStatus(requestAccess: requestAccess)
        guard access == .requested else {
            snapshots.removeAll()
            return
        }

        UserDefaults.standard.set(true, forKey: observerKey)
        restoreObservers()
        let now = Date()
        for metric in HealthMetric.all where snapshots[metric.id] == nil {
            guard !Task.isCancelled else { return }
            if let preview = await cache.preview(for: metric, at: now), snapshots[metric.id] == nil {
                snapshots[metric.id] = preview
            }
        }
        deliveryUnavailable = !(await delivery.enable(using: manager))
        for metric in HealthMetric.all {
            guard !Task.isCancelled else { return }
            await synchronize(metric, using: manager, fromObserver: false)
        }
    }

    private func synchronize(_ metric: HealthMetric, using manager: HealthKitManager, fromObserver: Bool) async {
        let previous = pending[metric.id]
        let work = Task<Void, Never> { @MainActor [self] in
            await previous?.value
            do {
                let cached = try await cache.synchronize(metric, using: manager)
                snapshots[metric.id] = await manager.snapshot(for: metric, at: Date(), cached: cached)
                failedSyncs.remove(metric.id)
            } catch {
                failedSyncs.insert(metric.id)
                if !fromObserver && snapshots[metric.id] == nil {
                    snapshots[metric.id] = await manager.snapshot(for: metric, at: Date())
                }
            }
            if fromObserver { revisions[metric.id, default: 0] += 1 }
        }
        pending[metric.id] = work
        await work.value
        if pending[metric.id] == work { pending[metric.id] = nil }
    }
}
