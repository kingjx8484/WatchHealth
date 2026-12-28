import Foundation
import HealthKit

struct SampleChanges: Sendable {
    let additions: [SampleRecord]
    let deleted: Set<UUID>
    let anchor: HKQueryAnchor
    let received: Int
}

extension HealthKitManager {
    func changes(
        for metric: HealthMetric, since start: Date?, through end: Date? = nil,
        anchor: HKQueryAnchor?, limit: Int? = nil
    ) async throws -> SampleChanges {
        try Task.checkCancellation()
        let predicate = Self.recordPredicate(since: start, through: end)
        let query = HKAnchoredObjectQueryDescriptor<HKSample>(
            predicates: [.sample(type: metric.sampleType, predicate: predicate)], anchor: anchor, limit: limit
        )
        let page = try await run(query)
        let records = try page.addedSamples.compactMap { sample in
            try Task.checkCancellation()
            return try record(sample, for: metric)
        }
        return SampleChanges(
            additions: records, deleted: Set(page.deletedObjects.map(\.uuid)), anchor: page.newAnchor,
            received: page.addedSamples.count + page.deletedObjects.count
        )
    }
}
