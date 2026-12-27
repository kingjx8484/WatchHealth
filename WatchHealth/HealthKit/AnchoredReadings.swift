import Foundation
import HealthKit

struct SampleChanges: Sendable {
    let additions: [SampleRecord]
    let deleted: Set<UUID>
    let anchor: HKQueryAnchor
    let received: Int
}

extension HealthKitManager {
    private enum AnchorError: Error {
        case missingAnchor
    }

    func changes(
        for metric: HealthMetric, since start: Date?, through end: Date? = nil,
        anchor: HKQueryAnchor?, limit: Int = HKObjectQueryNoLimit
    ) async throws -> SampleChanges {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictEndDate)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKAnchoredObjectQuery(
                type: metric.sampleType, predicate: predicate, anchor: anchor, limit: limit
            ) { _, samples, deletions, nextAnchor, error in
                do {
                    if let error { throw error }
                    guard let nextAnchor else { throw AnchorError.missingAnchor }
                    let records = try (samples ?? []).compactMap { try self.record($0, for: metric) }
                    continuation.resume(returning: SampleChanges(
                        additions: records, deleted: Set((deletions ?? []).map(\.uuid)), anchor: nextAnchor,
                        received: (samples?.count ?? 0) + (deletions?.count ?? 0)
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            store.execute(query)
        }
    }
}
