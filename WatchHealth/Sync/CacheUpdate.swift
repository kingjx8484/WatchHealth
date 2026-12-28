import Foundation

enum SyncPass {
    case foreground, maintenance, observer

    func readsSnapshot(visible: Bool, existing: MetricSnapshot? = nil) -> Bool {
        guard visible, self != .maintenance else { return false }
        guard self == .foreground, let existing else { return true }
        return !existing.latest.hasValue || existing.today.didFail
    }
    var waitsForCache: Bool { self != .foreground }
}

enum CacheAction: Equatable {
    case discard, synchronize

    init?(permitted: Bool, observed: Bool, snapshot: MetricSnapshot?) {
        guard permitted, observed || snapshot != nil else { return nil }
        if let snapshot, case .empty = snapshot.latest {
            self = .discard
        } else {
            self = .synchronize
        }
    }
}

struct CacheUpdate {
    let additions: [Int: [SampleRecord]]
    let expired: Set<Int>
    let affected: Set<Int>
    let deferredEnd: Date?

    static func bucket(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSinceReferenceDate / 86_400))
    }

    init(existing: Set<Int>, records: [SampleRecord], deleted: Set<UUID>, cutoff: Date, now: Date, previousCutoff: Date?) {
        let first = Self.bucket(cutoff)
        expired = existing.filter { $0 < first }
        let valid = records.filter {
            $0.endDate.timeIntervalSinceReferenceDate.isFinite && $0.endDate >= cutoff && !deleted.contains($0.id)
        }
        deferredEnd = valid.lazy.map(\.endDate).filter { $0 >= now }.min()
        additions = Dictionary(grouping: valid.filter { $0.endDate < now }) { Self.bucket($0.endDate) }
        var touched = Set(additions.keys)
        if !deleted.isEmpty { touched.formUnion(existing.subtracting(expired)) }
        if previousCutoff != cutoff, existing.contains(first) { touched.insert(first) }
        affected = touched
    }
}
