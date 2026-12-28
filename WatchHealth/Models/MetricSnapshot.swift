import Foundation
import HealthKit

enum MetricValue: Sendable {
    case quantity(Double, MetricUnit)
    case sleepStage(HKCategoryValueSleepAnalysis, duration: TimeInterval)
    case sleepDuration(TimeInterval)
    case electrocardiogram(HKElectrocardiogram)
    case recordingCount(Int)
}

struct MetricSample: Identifiable, Sendable {
    let id: UUID
    let value: MetricValue
    let endDate: Date
    let sourceName: String
    var seriesCount: Int?

    var sourceLabel: String {
        let source = "来源：\(sourceName)"
        guard let seriesCount else { return source }
        return "聚合样本（\(seriesCount) 次测量）\n\(source)"
    }
}

enum QueryResult<Value: Sendable>: Sendable {
    case value(Value)
    case empty
    case failed

    var payload: Value? {
        if case .value(let value) = self { return value }
        return nil
    }

    var didFail: Bool {
        if case .failed = self { return true }
        return false
    }

    var hasValue: Bool {
        if case .value = self { return true }
        return false
    }
}

struct MetricSnapshot: Sendable {
    let latest: QueryResult<MetricSample>
    let today: QueryResult<MetricValue>

    var hasReadableData: Bool { latest.hasValue || today.hasValue }

    var isEmpty: Bool {
        guard case .empty = latest, case .empty = today else { return false }
        return true
    }

    func lostReadings(since previous: MetricSnapshot) -> Bool {
        (previous.latest.hasValue && !latest.hasValue) || (previous.today.hasValue && !today.hasValue)
    }
}
