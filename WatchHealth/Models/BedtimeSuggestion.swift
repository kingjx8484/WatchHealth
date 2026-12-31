import Foundation

struct WakeGoal: Equatable, Sendable {
    static let key = "WatchHealth.wakeGoalMinutes"
    static let pickerZone = TimeZone(secondsFromGMT: 0) ?? .current
    let minutes: Int

    init(minutes: Int? = nil) {
        if let minutes, (0..<1440).contains(minutes) {
            self.minutes = minutes
        } else {
            self.minutes = 7 * 60
        }
    }

    var pickerDate: Date { Date(timeIntervalSinceReferenceDate: TimeInterval(minutes * 60)) }

    init(pickerDate: Date) {
        guard pickerDate.timeIntervalSinceReferenceDate.isFinite else {
            self.init()
            return
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.pickerZone
        let hour = calendar.component(.hour, from: pickerDate)
        let minute = calendar.component(.minute, from: pickerDate)
        self.init(minutes: hour * 60 + minute)
    }
}

enum BedtimeSuggestion: Equatable {
    case estimate(bedtime: Date, wake: Date)
    case unavailable(String)

    static let minimumNights = SleepDebtLimits.minimumBedtimeNights
    static let insufficient = BedtimeSuggestion.unavailable("近 \(SleepDebt.windowNights) 晚至少要有 \(minimumNights) 晚睡眠分期，才能估算入睡时间。")

    init?(debt: SleepDebt?, through day: Date, at now: Date, wakeGoal: WakeGoal, calendar: Calendar,
          tonightOngoing: QueryResult<Bool> = .empty) {
        guard let debt, day.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite,
              calendar.isDate(day, inSameDayAs: now),
              let tomorrow = calendar.dateInterval(of: .day, for: now)?.end else { return nil }
        guard debt.recordedNights >= Self.minimumNights else {
            self = .insufficient
            return
        }
        guard let wake = Self.uniqueTime(minutes: wakeGoal.minutes, on: tomorrow, calendar: calendar) else {
            self = .unavailable("明天调钟，起床目标对应的时刻不存在或重复，暂不估算入睡时间。")
            return
        }
        let bedtime = wake.addingTimeInterval(-TimeInterval(debt.suggestedMinutes * 60))
        let hour = calendar.component(.hour, from: bedtime)
        let minute = calendar.component(.minute, from: bedtime)
        guard wakeGoal.minutes <= 12 * 60, bedtime >= tomorrow || hour >= 18 else {
            self = .unavailable("仅估算今天 18:00 至明天 12:00 内的夜间睡眠，请检查起床目标。")
            return
        }
        guard Self.uniqueTime(minutes: hour * 60 + minute, on: bedtime, calendar: calendar) == bedtime else {
            self = .unavailable("调钟会让入睡时刻重复，今晚暂不估算。")
            return
        }
        let suggestion = BedtimeSuggestion.estimate(bedtime: bedtime, wake: wake).asOf(now)
        if case .estimate = suggestion, tonightOngoing.didFail {
            self = .unavailable("今晚的睡眠记录读取失败，请下拉刷新后再查看入睡建议。")
        } else if case .estimate = suggestion, tonightOngoing.payload == true {
            self = .unavailable("今晚的睡眠仍在记录，暂不建议入睡时刻。")
        } else {
            self = suggestion
        }
    }

    private var expires: Date? {
        guard case .estimate(let bedtime, _) = self else { return nil }
        return bedtime.addingTimeInterval(60)
    }

    func asOf(_ now: Date) -> BedtimeSuggestion {
        if let expires, now >= expires { return .unavailable("今晚估算的入睡时间已过。") }
        return self
    }

    func updates(in day: DateInterval) -> [Date] {
        if let expires, expires > day.start, expires < day.end {
            return [day.start, expires, day.end]
        }
        return [day.start, day.end]
    }

    private static func uniqueTime(minutes: Int, on day: Date, calendar: Calendar) -> Date? {
        func match(_ policy: Calendar.RepeatedTimePolicy) -> Date? {
            calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day,
                          matchingPolicy: .strict, repeatedTimePolicy: policy, direction: .forward)
        }
        guard let first = match(.first), calendar.isDate(first, inSameDayAs: day), first == match(.last),
              calendar.component(.hour, from: first) == minutes / 60,
              calendar.component(.minute, from: first) == minutes % 60 else { return nil }
        return first
    }
}
