import Foundation
import HealthKit

struct SampleChanges: Sendable {
    enum PagingError: Error { case stalled }
    static let pageLimit = 2_000

    let additions: [SampleRecord]
    let deleted: Set<UUID>
    let anchor: HKQueryAnchor
    let received: Int

    func hasNextPage(after previous: HKQueryAnchor?) throws -> Bool {
        guard received > 0 else { return false }
        guard anchor != previous else { throw PagingError.stalled }
        return true
    }
}

extension HealthKitManager {
    func changes(
        for metric: HealthMetric, since start: Date?, through end: Date? = nil,
        anchor: HKQueryAnchor?
    ) async throws -> SampleChanges {
        try Task.checkCancellation()
        let predicate = Self.recordPredicate(since: start, through: end)
        let query = HKAnchoredObjectQueryDescriptor<HKSample>(
            predicates: [.sample(type: metric.sampleType, predicate: predicate)], anchor: anchor, limit: SampleChanges.pageLimit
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
