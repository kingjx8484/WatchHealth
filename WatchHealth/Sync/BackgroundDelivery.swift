import Foundation
import HealthKit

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
        onFailure: @escaping @MainActor @Sendable () -> Void,
        onUpdate: @escaping @MainActor @Sendable (HealthMetric) async -> Void
    ) {
        for metric in metrics where observers[metric.id] == nil {
            let query = HKObserverQuery(sampleType: metric.sampleType, predicate: nil) { [weak self] query, complete, error in
                Task { @MainActor [weak self] in
                    defer { complete() }
                    guard let self, self.observers[metric.id] === query else { return }
                    if error != nil {
                        manager.store.stop(query)
                        self.observers[metric.id] = nil
                        self.enabled.remove(metric.id)
                        onFailure()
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
        for metric in metrics where observers[metric.id] != nil && !enabled.contains(metric.id) {
            do {
                try await manager.store.enableBackgroundDelivery(for: metric.sampleType, frequency: .immediate)
                enabled.insert(metric.id)
            } catch {
                continue
            }
        }
        return observers.count == metrics.count && enabled.count == metrics.count
    }
}
