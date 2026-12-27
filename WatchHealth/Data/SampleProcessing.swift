import Foundation

enum SampleProcessing {
    enum Aggregation {
        case sum, average, count
    }

    static func merge(
        _ cached: [SampleRecord], additions: [SampleRecord], deleted: Set<UUID>, since cutoff: Date
    ) -> [SampleRecord] {
        var byID: [UUID: SampleRecord] = [:]
        for batch in [cached, additions] {
            for record in batch where record.endDate >= cutoff && !deleted.contains(record.id) {
                byID[record.id] = record
            }
        }
        return byID.values.sorted { first, second in
            if first.endDate != second.endDate { return first.endDate > second.endDate }
            return first.id.uuidString < second.id.uuidString
        }
    }

    static func dailyValues(
        _ records: [SampleRecord], aggregation: Aggregation, calendar: Calendar = .current
    ) -> [Date: Double] {
        let groups = Dictionary(grouping: records) { record in
            calendar.startOfDay(for: aggregation == .average ? record.endDate : record.startDate)
        }
        return groups.compactMapValues { group -> Double? in
            if aggregation == .count { return Double(group.count) }
            let numbers = group.compactMap { record -> Double? in
                guard case .quantity(let number) = record.value else { return nil }
                return number
            }
            guard !numbers.isEmpty else { return nil }
            let sum = numbers.reduce(0, +)
            return aggregation == .sum ? sum : sum / Double(numbers.count)
        }
    }
}
