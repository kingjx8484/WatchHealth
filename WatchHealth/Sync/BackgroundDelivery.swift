import Foundation
import HealthKit

struct BackgroundPreference {
    private static let key = "WatchHealth.observersRequested"
    private(set) var enabled: Bool

    init(from defaults: UserDefaults = .standard) {
        enabled = defaults.bool(forKey: Self.key)
    }

    mutating func setEnabled(_ value: Bool, in defaults: UserDefaults = .standard) {
        enabled = value
        defaults.set(value, forKey: Self.key)
    }

    func shouldEnable(for access: HealthAccess) -> Bool {
        enabled && access == .requested
    }

    func message(access: HealthAccess, retry: DeliveryRetry?, hasSyncFailures: Bool, pendingReadIDs: Set<String>) -> String {
        if !enabled {
            return retry == .disable ? "已停止监听，系统投递尚未完全关闭，下拉可重试。" : "后台同步已关闭，仍可在前台刷新。"
        }
        if access == .unavailable { return "此设备不支持健康数据后台同步。" }
        if access == .failed { return "权限检查失败，请解锁后下拉重试。" }
        if access != .requested { return "等待确认健康数据读取权限。" }
        if retry == .enable { return "后台更新未能全部启用，解锁后下拉重试。" }
        if hasSyncFailures { return "有未完成的同步，解锁或回到前台后重试。" }
        return DeliveryTargets(pendingReadIDs: pendingReadIDs).status
    }
}

enum DeliveryRetry: String {
    case enable = "WatchHealth.pendingDeliveryEnable"
    case disable = "WatchHealth.pendingDeliveryDisable"

    static func load(enabled: Bool, from defaults: UserDefaults = .standard) -> Self? {
        let action: Self = enabled ? .enable : .disable
        return defaults.bool(forKey: action.rawValue) ? action : nil
    }

    static func save(_ action: Self?, in defaults: UserDefaults = .standard) {
        defaults.set(action == .enable, forKey: Self.enable.rawValue)
        defaults.set(action == .disable, forKey: Self.disable.rawValue)
    }
}

enum ObserverRestoration: Equatable {
    case ignore, stop, retry, install

    init(status: ReadAuthorization, enabled: Bool, startedIn: Int, current: Int) {
        guard enabled, startedIn == current else {
            self = .ignore
            return
        }
        switch status.access {
        case .requested: self = .install
        case .needsRequest, .unavailable: self = .stop
        case .checking, .failed: self = .retry
        }
    }
}

struct DeliveryTargets: Equatable {
    static let all: [HealthMetric] = {
        let ids: Set<String> = [
            HKQuantityTypeIdentifier.heartRate.rawValue,
            HKCategoryTypeIdentifier.sleepAnalysis.rawValue,
            HKQuantityTypeIdentifier.oxygenSaturation.rawValue
        ]
        return HealthMetric.all.filter { ids.contains($0.id) }
    }()
    private let pending: Set<String>
    var eligible: [HealthMetric] { Self.all.filter { !pending.contains($0.id) } }

    init(pendingReadIDs: Set<String>) {
        pending = pendingReadIDs.intersection(Self.all.map(\.id))
    }

    func isComplete(observed: Set<String>, enabled: Set<String>) -> Bool {
        eligible.allSatisfy { observed.contains($0.id) && enabled.contains($0.id) }
    }

    var status: String {
        if eligible.isEmpty { return "心率、睡眠和血氧待授权，尚未启用后台投递。" }
        if eligible.count < Self.all.count { return "部分指标待授权，仅为已询问的指标启用后台投递。" }
        return "已启用心率、睡眠和血氧投递，更新时间由系统决定。"
    }
}

@MainActor
protocol DeliveryStore: Sendable {
    var pendingReadIDs: Set<String> { get }
    func startObserver(_ query: HKObserverQuery)
    func stopObserver(_ query: HKObserverQuery)
    func setDelivery(_ enabled: Bool, for metric: HealthMetric) async throws
}

extension HealthKitManager: DeliveryStore {
    func startObserver(_ query: HKObserverQuery) { store.execute(query) }
    func stopObserver(_ query: HKObserverQuery) { store.stop(query) }

    func setDelivery(_ enabled: Bool, for metric: HealthMetric) async throws {
        if enabled {
            try await store.enableBackgroundDelivery(for: metric.sampleType, frequency: .immediate)
        } else {
            try await store.disableBackgroundDelivery(for: metric.sampleType)
        }
    }
}

@MainActor
final class BackgroundDelivery {
    private var observers: [String: HKObserverQuery] = [:]
    private var enabled: Set<String> = []
    private var installedTargets: DeliveryTargets?

    func install(
        using manager: any DeliveryStore,
        onFailure: @escaping @MainActor @Sendable (HealthMetric) -> Void,
        onUpdate: @escaping @MainActor @Sendable (HealthMetric) async -> Void
    ) {
        let targets = DeliveryTargets(pendingReadIDs: manager.pendingReadIDs)
        installedTargets = targets
        for identifier in manager.pendingReadIDs {
            if let query = observers.removeValue(forKey: identifier) { manager.stopObserver(query) }
            enabled.remove(identifier)
        }
        for metric in targets.eligible where observers[metric.id] == nil {
            let query = HKObserverQuery(sampleType: metric.sampleType, predicate: nil) { @Sendable [weak self] query, complete, error in
                Task { @MainActor [weak self] in
                    defer { complete() }
                    guard let self, self.observers[metric.id] === query else { return }
                    if error != nil {
                        manager.stopObserver(query)
                        self.observers[metric.id] = nil
                        self.enabled.remove(metric.id)
                        onFailure(metric)
                        return
                    }
                    await onUpdate(metric)
                }
            }
            observers[metric.id] = query
            manager.startObserver(query)
        }
    }

    func enable(using manager: any DeliveryStore) async -> Bool {
        while let targets = installedTargets {
            for metric in targets.eligible where !enabled.contains(metric.id) {
                guard targets == installedTargets else { break }
                guard let observer = observers[metric.id] else { continue }
                do {
                    try await manager.setDelivery(true, for: metric)
                    guard observers[metric.id] === observer else { continue }
                    enabled.insert(metric.id)
                } catch {
                    continue
                }
            }
            if targets == installedTargets {
                return targets.isComplete(observed: Set(observers.keys), enabled: enabled)
            }
        }
        return false
    }

    func stopObservers(using manager: any DeliveryStore) {
        installedTargets = nil
        for query in observers.values { manager.stopObserver(query) }
        observers.removeAll()
        enabled.removeAll()
    }

    func disable(using manager: any DeliveryStore) async -> Bool {
        stopObservers(using: manager)
        var success = true
        for metric in DeliveryTargets.all {
            do {
                try await manager.setDelivery(false, for: metric)
            } catch {
                success = false
            }
        }
        return success
    }
}
