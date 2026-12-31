import Foundation
import HealthKit

struct SleepRequest: Equatable {
    let report: ReportRequest?
    let day: Date
    let mode: SleepMode

    func accepts(current: SleepRequest, cancelled: Bool) -> Bool {
        !cancelled && report != nil && self == current
    }
}

struct SleepSelection: Equatable, Sendable {
    enum Direction: Equatable { case previous, next }
    private var firstSleepStart: Date?
    private var pinned: DateComponents?

    init(firstSleepStart: Date? = nil) {
        self.firstSleepStart = firstSleepStart
    }

    func earliestDay(at now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        guard let start = firstSleepStart, start.timeIntervalSinceReferenceDate.isFinite, start < today else { return today }
        if calendar.component(.hour, from: start) >= 18 {
            guard let next = calendar.dateInterval(of: .day, for: start)?.end else { return today }
            return min(next, today)
        }
        return calendar.startOfDay(for: start)
    }

    func day(at now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        guard let pinned, let date = calendar.date(from: pinned) else { return today }
        return min(today, max(earliestDay(at: now, calendar: calendar), calendar.startOfDay(for: date)))
    }

    func canMove(_ direction: Direction, at now: Date, calendar: Calendar) -> Bool {
        let current = day(at: now, calendar: calendar)
        switch direction {
        case .previous: return current > earliestDay(at: now, calendar: calendar)
        case .next: return current < calendar.startOfDay(for: now)
        }
    }

    func pickerRange(historyReady: Bool, at now: Date, calendar: Calendar) -> ClosedRange<Date>? {
        guard historyReady else { return nil }
        let earliest = earliestDay(at: now, calendar: calendar)
        let today = calendar.startOfDay(for: now)
        return earliest < today ? earliest...today : nil
    }

    mutating func select(_ date: Date?, at now: Date, calendar: Calendar) {
        guard let date, date.timeIntervalSinceReferenceDate.isFinite else { return }
        let selected = max(earliestDay(at: now, calendar: calendar), calendar.startOfDay(for: date))
        pin(min(selected, calendar.startOfDay(for: now)), at: now, calendar: calendar)
    }

    mutating func updateHistory(firstSleepStart: Date?, at now: Date, calendar: Calendar) {
        self.firstSleepStart = firstSleepStart
        pin(day(at: now, calendar: calendar), at: now, calendar: calendar)
    }

    mutating func returnToToday() {
        pinned = nil
    }

    mutating func move(_ direction: Direction, at now: Date, calendar: Calendar) {
        guard canMove(direction, at: now, calendar: calendar) else { return }
        let current = day(at: now, calendar: calendar)
        let next: Date
        switch direction {
        case .previous: next = calendar.startOfDay(for: current.addingTimeInterval(-1))
        case .next:
            guard let end = calendar.dateInterval(of: .day, for: current)?.end else { return }
            next = end
        }
        select(next, at: now, calendar: calendar)
    }

    private mutating func pin(_ date: Date, at now: Date, calendar: Calendar) {
        pinned = date < calendar.startOfDay(for: now) ? calendar.dateComponents([.era, .year, .month, .day], from: date) : nil
    }
}

enum SleepAccess {
    case hidden, pending, readable

    init(access: HealthAccess, pendingReadIDs: Set<String>) {
        guard access == .requested else {
            self = .hidden
            return
        }
        self = pendingReadIDs.contains(HealthMetric.sleep.id) ? .pending : .readable
    }
}

enum SleepEmptyState: Equatable {
    case loading, failed, beforeNap, awakeOnly, unstaged, noRecords

    init(result: QueryResult<SleepData>?, mode: SleepMode, day: Date, at now: Date, calendar: Calendar) {
        guard let result else { self = .loading; return }
        if result.didFail { self = .failed; return }
        if mode == .nap, calendar.isDate(day, inSameDayAs: now),
           let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day), now <= noon {
            self = .beforeNap
        } else if result.payload?.hasUnstagedSleep == true {
            self = .unstaged
        } else if result.payload?.awakeOnly == true {
            self = .awakeOnly
        } else {
            self = .noRecords
        }
    }

    var suggestsAccessCheck: Bool { self == .noRecords }

    func message(mode: SleepMode) -> String {
        switch self {
        case .loading: return "正在读取睡眠记录…"
        case .failed: return "睡眠记录读取失败，请解锁设备后下拉重试。"
        case .beforeNap: return "本次读取时尚未进入小憩统计时段（12:00 至 18:00），请在 12:00 后下拉刷新。"
        case .awakeOnly:
            return mode == .nap ? "小憩时段仅有清醒分期，不计入小憩时长。" : "这一晚仅有清醒分期，无法计算实际睡眠和参考分。"
        case .unstaged, .noRecords: return mode.emptyMessage(hasUnstagedSleep: self == .unstaged)
        }
    }
}

enum SleepMode: String, CaseIterable, Sendable {
    case night = "夜间睡眠"
    case nap = "日间小憩"

    func emptyMessage(hasUnstagedSleep: Bool) -> String {
        if hasUnstagedSleep { return "这段时间有睡眠记录，但睡着的时段没有分期，暂时无法计算实际睡眠。" }
        return self == .night ? "这一晚暂无可读的睡眠分期。" : "这一天暂无可读的小憩记录。"
    }

    func windowDescription(for day: Date, at now: Date, calendar: Calendar) -> String {
        let today = calendar.isDate(day, inSameDayAs: now)
        let hour = calendar.component(.hour, from: now)
        switch self {
        case .night:
            return today && hour < 12 ? "统计前一天 18:00 至目前的记录。" : "统计前一天 18:00 至当天 12:00 的记录。"
        case .nap:
            if today && hour < 12 { return "今天的小憩统计从 12:00 开始，不计入夜间评分。" }
            let end = today && hour < 18 ? "目前" : " 18:00"
            return "小憩统计当天 12:00 至\(end)，不计入夜间评分。"
        }
    }

    func windows(for day: Date, at now: Date, calendar: Calendar) -> [DateInterval] {
        guard day.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite else { return [] }
        let selected = calendar.startOfDay(for: day)
        guard selected <= now else { return [] }
        switch self {
        case .night:
            guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: selected) else { return [] }
            return SleepSummary.windows(at: min(noon, now), count: RecoveryReport.historyDays + 1, calendar: calendar)
        case .nap:
            var windows: [DateInterval] = []
            var date = selected
            for _ in 0...7 {
                guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date),
                      let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: date),
                      noon < min(now, evening) else { return [] }
                windows.append(DateInterval(start: noon, end: min(now, evening)))
                date = calendar.startOfDay(for: date.addingTimeInterval(-1))
            }
            return windows
        }
    }
}

enum SleepEvidence: Hashable {
    case score, vitals

    static func links(mode: SleepMode, hasScore: Bool, conclusion: SleepVitals.Conclusion?) -> [Self] {
        guard mode == .night else { return [] }
        var links: [Self] = []
        if hasScore { links.append(.score) }
        if conclusion != nil { links.append(.vitals) }
        return links
    }
}

struct SleepGoal: Sendable {
    static let key = "WatchHealth.sleepGoalMinutes"
    static let defaultMinutes = 420
    static let range = SleepDebtLimits.goalRange
    static let step = SleepDebtLimits.goalStep
    static let choices = Array(stride(from: range.lowerBound, through: range.upperBound, by: step))
    let minutes: Int
    var hours: Double { Double(minutes) / 60 }
    var seconds: TimeInterval { Double(minutes) * 60 }

    init(minutes: Int = SleepGoal.defaultMinutes) {
        self.minutes = Self.choices.contains(minutes) ? minutes : Self.defaultMinutes
    }
}

struct SleepStages: Sendable {
    struct Bar: Sendable {
        let row: Int
        let start: Double
        let end: Double
        let previousRow: Int?

        func horizontalRange(width: CGFloat) -> ClosedRange<CGFloat>? {
            guard width.isFinite, width > 0, start.isFinite, end.isFinite, start >= 0, end <= 1, start < end else { return nil }
            return (width * CGFloat(start))...(width * CGFloat(end))
        }
    }

    struct Portion: Identifiable, Sendable {
        enum Tone { case neutral, increased, decreased }

        let stage: HKCategoryValueSleepAnalysis
        let seconds: TimeInterval
        let share: Double
        let displayPercent: Int
        let meanSeconds: TimeInterval?
        var differenceMinutes: Double? { meanSeconds.map { (seconds - $0) / 60 } }
        var differenceTone: Tone {
            guard stage != .awake, let delta = differenceMinutes?.rounded(), delta.isFinite, delta != 0 else {
                return .neutral
            }
            return delta > 0 ? .increased : .decreased
        }
        var id: Int { stage.rawValue }
    }

    let summary: SleepSummary
    let span: DateInterval
    let sessions: [DateInterval]
    let portions: [Portion]
    let bars: [Bar]
    let ticks: [Date]
    let awakenings: Int
    let interruptedSeconds: TimeInterval

    var startLabel: String { summary.clippedStart ? "统计起点" : "入睡" }
    var endLabel: String { summary.clippedEnd || summary.isOngoing ? "截至" : "醒来" }

    static func clocks(in interval: DateInterval, calendar: Calendar) -> (start: String, end: String) {
        let zone = calendar.timeZone
        let changes = zone.secondsFromGMT(for: interval.start) != zone.secondsFromGMT(for: interval.end)
        return (SleepSummary.clock(interval.start, calendar: calendar, showZone: changes),
                SleepSummary.clock(interval.end, calendar: calendar, showZone: changes))
    }

    func laneClockNote(calendar: Calendar) -> String? {
        guard let first = ticks.first, let last = ticks.last,
              calendar.timeZone.secondsFromGMT(for: first) != calendar.timeZone.secondsFromGMT(for: last) else { return nil }
        let times = Self.clocks(in: DateInterval(start: first, end: last), calendar: calendar)
        return "期间调钟，时间线按实际经过时间排列：\(times.start) 至 \(times.end)。"
    }
    var clippedBedtimeNote: String? {
        summary.clippedStart ? "就寝时间按统计起点代算，截点不代表实际入睡时间。" : nil
    }

    func tickOffset(_ index: Int, width: CGFloat) -> CGFloat? {
        guard ticks.indices.contains(index), ticks.count > 1, width.isFinite, width > 0 else { return nil }
        return width * (CGFloat(index) / CGFloat(ticks.count - 1))
    }

    func tickLabelIndices(width: CGFloat, labelWidth: CGFloat) -> [Int] {
        guard let spacing = tickOffset(1, width: width), labelWidth.isFinite, labelWidth > 0 else { return [] }
        if ticks.count > 2, spacing < labelWidth * 1.5 + 6 { return [0, ticks.count - 1] }
        return Array(ticks.indices)
    }

    init?(newestFirst summaries: [SleepSummary]) {
        guard let current = summaries.first, current.recordedSleepDuration != nil,
              let onset = current.segments.first(where: { $0.stage != .awake })?.start,
              let wake = current.segments.last(where: { $0.stage != .awake })?.end, onset < wake,
              let start = current.segments.first?.start, let end = current.segments.last?.end,
              let width = DashboardMath.positive(end.timeIntervalSince(start)),
              let total = DashboardMath.positive(current.totalDuration) else { return nil }
        summary = current
        span = DateInterval(start: onset, end: wake)
        let breaks = current.segments.filter { $0.stage == .awake && $0.start >= onset && $0.end <= wake }
        awakenings = breaks.count
        interruptedSeconds = breaks.reduce(0) { $0 + $1.duration }
        let history = summaries.dropFirst().prefix(7).filter { $0.recordedSleepDuration != nil }
        var previousEnd: Date?
        var previousRow: Int?
        var sessionStart: Date?
        var periods: [DateInterval] = []
        bars = current.segments.compactMap { segment -> Bar? in
            guard let row = SleepSummary.stages.firstIndex(of: segment.stage) else { return nil }
            let adjacent = previousEnd == segment.start
            if !adjacent { sessionStart = nil }
            if segment.stage != .awake {
                if let startOfSession = sessionStart {
                    periods[periods.count - 1] = DateInterval(start: startOfSession, end: segment.end)
                } else {
                    sessionStart = segment.start
                    periods.append(DateInterval(start: segment.start, end: segment.end))
                }
            }
            let lower = segment.start.timeIntervalSince(start) / width
            let upper = segment.end.timeIntervalSince(start) / width
            let bar = Bar(row: row, start: lower, end: upper, previousRow: adjacent ? previousRow : nil)
            previousEnd = segment.end
            previousRow = row
            return bar
        }
        sessions = periods
        let intervals = width < 180 ? 1 : 3
        ticks = (0...intervals).map { index in
            index == intervals ? end : start.addingTimeInterval(width * (Double(index) / Double(intervals)))
        }
        let durations = SleepSummary.stages.map { current.duration(for: $0) }
        let shares = durations.map { DashboardMath.fraction($0, of: total) }
        let percentages = Self.wholePercentages(durations, total: total)
        portions = SleepSummary.stages.indices.map { index in
            let stage = SleepSummary.stages[index]
            let mean = MetricHistory.mean(history.map { $0.duration(for: stage) })
            return Portion(stage: stage, seconds: durations[index], share: shares[index],
                           displayPercent: percentages[index], meanSeconds: mean)
        }
    }

    private static func wholePercentages(_ durations: [TimeInterval], total: TimeInterval) -> [Int] {
        let scale = total >= Double.greatestFiniteMagnitude / 100 ? total : 1
        let divisor = total / scale
        let numerators = durations.map { ($0 / scale) * 100 }
        var whole = numerators.map { Int($0 / divisor) }
        let remainders = numerators.map { $0.truncatingRemainder(dividingBy: divisor) }
        let remaining = max(0, 100 - whole.reduce(0, +))
        let order = remainders.indices.sorted { left, right in
            remainders[left] == remainders[right] ? left < right : remainders[left] > remainders[right]
        }
        for index in order.prefix(remaining) { whole[index] += 1 }
        return whole
    }
}

struct SleepDebt: Sendable {
    static let windowNights = SleepDebtLimits.windowNights
    static let ceiling = SleepDebtLimits.ceiling
    let recordedNights: Int
    let missingMinutes: Int
    let suggestedMinutes: Int
    let completion: Double
    let capped: Bool
    let deficitSeconds: TimeInterval
    var hasDeficit: Bool { deficitSeconds > 0 }
    var underMinute: Bool { hasDeficit && deficitSeconds < 60 }
    var missingLabel: String { underMinute ? "不足 1 分钟" : "\(missingMinutes) 分钟" }

    init?(newestFirst seconds: [TimeInterval?], goal: SleepGoal) {
        let recorded = seconds.prefix(Self.windowNights).compactMap { DashboardMath.positive($0) }
        guard !recorded.isEmpty else { return nil }
        recordedNights = recorded.count
        let deficit = recorded.reduce(0.0) { $0 + max(0, goal.seconds - $1) }
        deficitSeconds = deficit
        missingMinutes = Int((deficit / 60).rounded())
        let suggestion = goal.minutes + missingMinutes
        suggestedMinutes = min(Self.ceiling, suggestion)
        capped = suggestion > Self.ceiling
        let credited = recorded.reduce(0.0) { $0 + min(goal.seconds, $1) }
        completion = DashboardMath.fraction(credited, of: goal.seconds * Double(recorded.count))
    }
}

struct SleepDebtSummary {
    let coverage: String
    let missing: String
    let excluded: String?
    let estimateTitle: String
    let estimate: String?
    let completion: Double?
    let message: String

    init(debt: SleepDebt?, through day: Date, today: Date, calendar: Calendar) {
        let year = calendar.component(.year, from: day)
        let prefix = year == calendar.component(.year, from: today) ? "" : "\(year)年"
        let date = "\(prefix)\(calendar.component(.month, from: day))月\(calendar.component(.day, from: day))日"
        coverage = "截至\(date) · 近 \(SleepDebt.windowNights) 晚有 \(debt?.recordedNights ?? 0) 晚记录"
        let isToday = calendar.isDate(day, inSameDayAs: today)
        estimateTitle = isToday ? "估算时长" : "按当前目标回算"
        completion = debt?.completion
        guard let debt else {
            missing = "—"
            excluded = nil
            estimate = nil
            message = "有夜间睡眠分期后才能估算"
            return
        }
        let unrecorded = SleepDebt.windowNights - debt.recordedNights
        excluded = unrecorded > 0 ? "其余 \(unrecorded) 晚未计入" : nil
        missing = debt.missingLabel
        if isToday && debt.recordedNights < BedtimeSuggestion.minimumNights {
            estimate = nil
            message = "待补时长只累计有记录夜晚的不足部分。"
            return
        }
        estimate = MetricFormatter.duration(Double(debt.suggestedMinutes) * 60)
        if !debt.hasDeficit {
            message = "有记录的夜晚均达到目标。"
        } else if debt.underMinute {
            message = "待补时长不足 1 分钟，估算时按整分钟取整。"
        } else if debt.capped {
            message = "估算时长最多为 9 小时，不必一晚补足。"
        } else {
            message = "在每晚目标上加上待补时长，只累计未达标的部分。"
        }
    }
}

struct SleepScore: Sendable {
    let duration: Int
    let bedtime: Int
    let bedtimeBasis: String
    let interruptions: Int
    var total: Int { duration + bedtime + interruptions }

    static func caption(for result: QueryResult<SleepData>?, mode: SleepMode) -> String? {
        guard mode == .night, let result else { return nil }
        if result.didFail { return "睡眠记录读取失败" }
        guard let stages = result.payload?.stages else { return "暂无可评分的睡眠分期" }
        if stages.summary.isOngoing { return "睡眠仍在记录，结束后再评分" }
        return "依据：时长、就寝时间与中断"
    }

    init(stages: SleepStages, goal: SleepGoal, calendar: Calendar) {
        bedtimeBasis = stages.clippedBedtimeNote ?? "就寝时间按首次入睡的本地时间计算。"
        let credited = min(stages.summary.asleepDuration, goal.seconds)
        duration = Int((50 * credited / goal.seconds).rounded())
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: stages.span.start)
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let seconds = minutes * 60 + (parts.second ?? 0)
        let local = Double(seconds) + Double(parts.nanosecond ?? 0) / 1_000_000_000
        let outside = min(local, max(0, 22 * 3600 - local))
        bedtime = max(0, 30 - Int(outside / 360))
        let penalty = Double(stages.awakenings) * 2 + floor(stages.interruptedSeconds / 300)
        interruptions = Int(max(0, 20 - penalty))
    }
}
