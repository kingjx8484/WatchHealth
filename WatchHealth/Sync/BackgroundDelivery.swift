import Foundation
import HealthKit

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

struct DeliveryTargets {
    static let all: [HealthMetric] = {
        let ids: Set<String> = [
            HKQuantityTypeIdentifier.heartRate.rawValue,
            HKCategoryTypeIdentifier.sleepAnalysis.rawValue,
            HKQuantityTypeIdentifier.oxygenSaturation.rawValue
        ]
        return HealthMetric.all.filter { ids.contains($0.id) }
    }()
    let eligible: [HealthMetric]

    init(pendingReadIDs: Set<String>) {
        eligible = Self.all.filter { !pendingReadIDs.contains($0.id) }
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
final class BackgroundDelivery {
    private var observers: [String: HKObserverQuery] = [:]
    private var enabled: Set<String> = []

    func install(
        using manager: HealthKitManager,
        onFailure: @escaping @MainActor @Sendable (HealthMetric) -> Void,
        onUpdate: @escaping @MainActor @Sendable (HealthMetric) async -> Void
    ) {
        let store = manager.store
        let targets = DeliveryTargets(pendingReadIDs: manager.pendingReadIDs)
        for identifier in manager.pendingReadIDs {
            if let query = observers.removeValue(forKey: identifier) { manager.store.stop(query) }
            enabled.remove(identifier)
        }
        for metric in targets.eligible where observers[metric.id] == nil {
            let query = HKObserverQuery(sampleType: metric.sampleType, predicate: nil) { @Sendable [weak self] query, complete, error in
                Task { @MainActor [weak self] in
                    defer { complete() }
                    guard let self, self.observers[metric.id] === query else { return }
                    if error != nil {
                        store.stop(query)
                        self.observers[metric.id] = nil
                        self.enabled.remove(metric.id)
                        onFailure(metric)
                        return
                    }
                    await onUpdate(metric)
                }
            }
            observers[metric.id] = query
            store.execute(query)
        }
    }

    func enable(using manager: HealthKitManager) async -> Bool {
        let targets = DeliveryTargets(pendingReadIDs: manager.pendingReadIDs)
        for metric in targets.eligible where !enabled.contains(metric.id) {
            guard let observer = observers[metric.id] else { continue }
            do {
                try await manager.store.enableBackgroundDelivery(for: metric.sampleType, frequency: .immediate)
                guard observers[metric.id] === observer else { continue }
                enabled.insert(metric.id)
            } catch {
                continue
            }
        }
        return targets.isComplete(observed: Set(observers.keys), enabled: enabled)
    }

    func disable(using manager: HealthKitManager) async -> Bool {
        for query in observers.values { manager.store.stop(query) }
        observers.removeAll()
        enabled.removeAll()
        var success = true
        for metric in DeliveryTargets.all {
            do {
                try await manager.store.disableBackgroundDelivery(for: metric.sampleType)
            } catch {
                success = false
            }
        }
        return success
    }
}
