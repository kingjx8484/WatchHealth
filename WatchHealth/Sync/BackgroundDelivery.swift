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

@MainActor
final class BackgroundDelivery {
    private let metrics: [HealthMetric] = {
        let ids: Set<String> = [
            HKQuantityTypeIdentifier.heartRate.rawValue,
            HKCategoryTypeIdentifier.sleepAnalysis.rawValue,
            HKQuantityTypeIdentifier.oxygenSaturation.rawValue
        ]
        return HealthMetric.all.filter { ids.contains($0.id) }
    }()
    private var observers: [String: HKObserverQuery] = [:]
    private var enabled: Set<String> = []

    func install(
        using manager: HealthKitManager,
        onFailure: @escaping @MainActor @Sendable (HealthMetric) -> Void,
        onUpdate: @escaping @MainActor @Sendable (HealthMetric) async -> Void
    ) {
        for metric in metrics where observers[metric.id] == nil && manager.canQuery(metric.sampleType) {
            let query = HKObserverQuery(sampleType: metric.sampleType, predicate: nil) { [weak self] query, complete, error in
                Task { @MainActor [weak self] in
                    defer { complete() }
                    guard let self, self.observers[metric.id] === query else { return }
                    if error != nil {
                        manager.store.stop(query)
                        self.observers[metric.id] = nil
                        self.enabled.remove(metric.id)
                        onFailure(metric)
                        return
                    }
                    await onUpdate(metric)
                }
            }
            observers[metric.id] = query
            manager.store.execute(query)
        }
    }

    func enable(using manager: HealthKitManager) async -> Bool {
        for metric in metrics where !enabled.contains(metric.id) && manager.canQuery(metric.sampleType) {
            guard let observer = observers[metric.id] else { continue }
            do {
                try await manager.store.enableBackgroundDelivery(for: metric.sampleType, frequency: .immediate)
                guard observers[metric.id] === observer else { continue }
                enabled.insert(metric.id)
            } catch {
                continue
            }
        }
        return observers.count == metrics.count && enabled.count == metrics.count
    }

    func disable(using manager: HealthKitManager) async -> Bool {
        for query in observers.values { manager.store.stop(query) }
        observers.removeAll()
        enabled.removeAll()
        var success = true
        for metric in metrics {
            do {
                try await manager.store.disableBackgroundDelivery(for: metric.sampleType)
            } catch {
                success = false
            }
        }
        return success
    }
}
