import Foundation

enum SampleProcessing {
    static func merge(
        _ cached: [SampleRecord], additions: [SampleRecord], deleted: Set<UUID>, since cutoff: Date,
        before end: Date? = nil
    ) -> [SampleRecord] {
        var byID: [UUID: SampleRecord] = [:]
        for batch in [cached, additions] {
            for record in batch {
                guard record.endDate.timeIntervalSinceReferenceDate.isFinite, record.endDate >= cutoff,
                      !deleted.contains(record.id) else { continue }
                if let end, record.endDate >= end { continue }
                byID[record.id] = record
            }
        }
        return byID.values.sorted { first, second in
            if first.endDate != second.endDate { return first.endDate > second.endDate }
            return first.id.uuidString < second.id.uuidString
        }
    }
}
