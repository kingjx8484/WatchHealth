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
}

enum SampleRange: String, CaseIterable, Sendable {
    case week = "最近 7 天"
    case month = "最近 30 天"
    case all = "全部"

    func start(at now: Date, calendar: Calendar = .current) -> Date? {
        guard self != .all else { return nil }
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: self == .week ? -6 : -29, to: today) ?? today
    }
}
