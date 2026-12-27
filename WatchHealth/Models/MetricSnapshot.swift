import Foundation
import HealthKit

enum MetricValue: Sendable {
    case quantity(Double, MetricUnit)
    case sleepStage(HKCategoryValueSleepAnalysis, duration: TimeInterval)
    case sleepDuration(TimeInterval)
    case electrocardiogram(HKElectrocardiogram)
    case cachedECG(HKElectrocardiogram.Classification)
    case recordingCount(Int)
}

struct MetricSample: Identifiable, Sendable {
    let id: UUID
    let value: MetricValue
    let endDate: Date
    let sourceName: String
}

enum QueryResult<Value: Sendable>: Sendable {
    case value(Value)
    case empty
    case failed
}

struct MetricSnapshot: Sendable {
    let latest: QueryResult<MetricSample>
    let today: QueryResult<MetricValue>
}
