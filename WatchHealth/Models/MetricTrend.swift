import Foundation

enum TrendPeriod: Int, CaseIterable, Sendable {
    case week = 7
    case month = 30

    func dates(endingAt now: Date, calendar: Calendar, precedingDays: Int = 0) -> [Date] {
        guard now.timeIntervalSinceReferenceDate.isFinite, (0...RecoveryReport.historyDays).contains(precedingDays) else { return [] }
        var cursor = calendar.startOfDay(for: now)
        var days: [Date] = []
        for _ in 0..<(rawValue + precedingDays) {
            days.append(cursor)
            let previous = calendar.startOfDay(for: cursor.addingTimeInterval(-1))
            guard previous < cursor else { return [] }
            cursor = previous
        }
        return Array(days.reversed())
    }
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
    let days: [Date]
    let points: [Point]
}
