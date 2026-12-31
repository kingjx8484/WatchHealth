import Foundation

enum WaterReminderPlan {
    static let prefix = "WatchHealth.waterReminder."
    static let intervals = [1, 2, 3]
    static let daytime = 9...17
    static let days = 7

    struct Slot: Equatable {
        let identifier: String
        let date: Date
        let components: DateComponents
    }

    static func hours(every interval: Int) -> [Int] {
        guard intervals.contains(interval) else { return [] }
        return daytime.filter { ($0 - daytime.lowerBound).isMultiple(of: interval) }
    }

    static func needsReminder(_ progress: GoalProgress?) -> Bool {
        guard let progress, progress.fraction != nil else { return false }
        return !progress.achieved
    }

    static func identifier(day: Date, hour: Int, calendar: Calendar) -> String {
        prefix + WatchReportingDay.key(at: day, timeZone: calendar.timeZone) + ".\(hour)"
    }

    static func identifiers(on day: Date, calendar: Calendar) -> [String] {
        daytime.map { identifier(day: day, hour: $0, calendar: calendar) }
    }

    static func dayStarts(at now: Date, calendar: Calendar) -> [Date] {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return [] }
        var starts: [Date] = []
        var day = calendar.startOfDay(for: now)
        for _ in 0..<days {
            starts.append(day)
            guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
            day = next
        }
        return starts
    }

    static func slots(at now: Date, calendar: Calendar, interval: Int, progress: (Date) -> GoalProgress?) -> [Slot] {
        let hours = Self.hours(every: interval)
        guard !hours.isEmpty else { return [] }
        var result: [Slot] = []
        for day in dayStarts(at: now, calendar: calendar) where needsReminder(progress(day)) {
            for hour in hours {
                guard let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day, matchingPolicy: .strict),
                      date > now, calendar.isDate(date, inSameDayAs: day) else { continue }
                let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
                result.append(Slot(identifier: identifier(day: day, hour: hour, calendar: calendar),
                                   date: date, components: components))
            }
        }
        return result
    }

    static func obsolete(in pending: Set<String>, keeping slots: [Slot]) -> [String] {
        let wanted = Set(slots.map(\.identifier))
        return pending.filter { $0.hasPrefix(prefix) && !wanted.contains($0) }.sorted()
    }
}
