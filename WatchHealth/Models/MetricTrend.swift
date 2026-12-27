import Foundation

enum TrendPeriod: Int, CaseIterable, Sendable {
    case week = 7
    case month = 30
}

struct MetricTrend: Sendable {
    enum Aggregation: Sendable {
        case sum, average, averageAndRange, count
    }

    struct Point: Identifiable, Sendable {
        let day: Date
        let value: Double
        let minimum: Double?
        let maximum: Double?
        let series: Int

        var id: Date { day }
    }

    let aggregation: Aggregation
    let unit: String
    let domain: ClosedRange<Date>
    let points: [Point]
}
