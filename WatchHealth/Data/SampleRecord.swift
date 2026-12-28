import Foundation

struct SampleRecord: Codable, Identifiable, Sendable {
    enum Value: Codable, Sendable {
        case quantity(Double)
        case sleep(Int)
        case electrocardiogram(Int)
    }

    let id: UUID
    let startDate: Date
    let endDate: Date
    let value: Value
    let deviceName: String
    var seriesCount: Int?
}

enum SampleRange: String, CaseIterable, Sendable {
    case week = "最近 7 天"
    case month = "最近 30 天"
    case all = "全部"

    func start(at now: Date, calendar: Calendar = .current) -> Date? {
        guard self != .all else { return nil }
        let period: TrendPeriod = self == .week ? .week : .month
        return period.dates(endingAt: now, calendar: calendar).first ?? now
    }
}
