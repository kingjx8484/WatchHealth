import Foundation
import SwiftUI

struct BreathingCycle {
    static let duration: TimeInterval = 60
    let inhaling: Bool
    let expansion: Double
    let remaining: Int

    init(elapsed: TimeInterval) {
        let time = elapsed.isFinite ? max(0, min(Self.duration, elapsed)) : 0
        let phase = time.truncatingRemainder(dividingBy: 10)
        inhaling = phase < 5
        expansion = (1 - cos(phase * .pi / 5)) / 2
        remaining = Int(ceil(Self.duration - time))
    }
}

struct BreathingSession {
    private var startedAt: TimeInterval?
    private var accumulated: TimeInterval = 0
    private var reachedAt: TimeInterval?
    private(set) var finished = false

    func cycle(at uptime: TimeInterval) -> BreathingCycle {
        let current = startedAt.map { max(0, uptime - $0) } ?? 0
        return BreathingCycle(elapsed: accumulated + current)
    }

    mutating func setActive(_ active: Bool, at uptime: TimeInterval) {
        guard !finished, reachedAt == nil, uptime.isFinite else { return }
        if active, startedAt == nil {
            startedAt = uptime
        } else if !active, let start = startedAt {
            accumulated += max(0, uptime - start)
            if accumulated >= BreathingCycle.duration { reachedAt = uptime - (accumulated - BreathingCycle.duration) }
            startedAt = nil
        }
    }

    mutating func complete(at uptime: TimeInterval) -> Bool {
        guard !finished, uptime.isFinite, cycle(at: uptime).remaining == 0 else { return false }
        accumulated = BreathingCycle.duration
        startedAt = nil
        finished = true
        return true
    }

    mutating func completionDate(at uptime: TimeInterval, now: Date) -> Date? {
        let threshold = reachedAt ?? startedAt.map { $0 + (BreathingCycle.duration - accumulated) }
        guard let threshold, now.timeIntervalSinceReferenceDate.isFinite, complete(at: uptime) else { return nil }
        return now.addingTimeInterval(-max(0, uptime - threshold))
    }

    mutating func completedCheckIn(at uptime: TimeInterval, now: Date, timeZone: TimeZone) -> WatchCheckIn? {
        guard let completion = completionDate(at: uptime, now: now) else { return nil }
        return WatchCheckIn(kind: .breathing, occurredAt: completion, timeZoneID: timeZone.identifier,
                            activeSeconds: Int(BreathingCycle.duration))
    }
}

enum RecoveryLevel: String, Sendable {
    case golden = "黄金恢复"
    case good = "恢复良好"
    case fair = "恢复一般"
    case low = "恢复不足"

    init(score: Int) {
        switch score {
        case 85...: self = .golden
        case 70...: self = .good
        case 55...: self = .fair
        default: self = .low
        }
    }

    enum Zone: String, Sendable {
        case green = "绿区", yellow = "黄区", red = "红区"

        var color: Color {
            switch self {
            case .green: return .green
            case .yellow: return .yellow
            case .red: return .red
            }
        }
    }

    var zone: Zone {
        switch self {
        case .golden, .good: return .green
        case .fair: return .yellow
        case .low: return .red
        }
    }

    var zoneLabel: String { "\(zone.rawValue) · \(rawValue)" }
}

enum WatchPage: CaseIterable, Hashable {
    case recovery, sleep, today, records

    static func pages(hasReadings: Bool) -> [WatchPage] {
        hasReadings ? allCases : [.recovery, .records]
    }

    func selection(hasReadings: Bool) -> WatchPage {
        Self.pages(hasReadings: hasReadings).contains(self) ? self : .recovery
    }
}

enum WaterServing {
    static let presets = [100, 200, 250, 350, 500]
    static let range = 10...2000
    static let standard = 250
    static let watchKey = "WatchHealth.watchCupML"

    static func parse(_ input: String) -> Int? {
        let digits = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(digits),
              range.contains(value) else { return nil }
        return value
    }

    static func watchSelection(_ stored: Int) -> Int {
        presets.contains(stored) ? stored : standard
    }
}

enum WatchReportingDay {
    static func key(at date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    static func interval(for stamp: Date, source: String?, calendar: Calendar) -> DateInterval? {
        if let source, source != key(at: stamp, timeZone: calendar.timeZone) { return nil }
        return calendar.dateInterval(of: .day, for: stamp)
    }
}

struct WatchWaterBalance: Codable, Equatable, Sendable {
    static let key = "WatchHealth.waterBalance.v1"
    let amount: Int
    let goal: Int
    let updatedAt: Date
    var reportingDay: String?

    var fraction: Double { goal > 0 ? min(1, max(0, Double(amount) / Double(goal))) : 0 }

    func isValid(at now: Date) -> Bool {
        amount >= 0 && (100...6000).contains(goal) && goal.isMultiple(of: 100)
            && updatedAt.timeIntervalSince(now).isFinite && updatedAt.timeIntervalSince(now) <= 300
    }

    func reportingInterval(calendar: Calendar) -> DateInterval? {
        WatchReportingDay.interval(for: updatedAt, source: reportingDay, calendar: calendar)
    }

    func isCurrent(at now: Date, calendar: Calendar = .current) -> Bool {
        guard isValid(at: now), let day = reportingInterval(calendar: calendar) else { return false }
        return now >= day.start && now < day.end
    }

    static func decode(_ data: Data?, newerThan previous: WatchWaterBalance?, at now: Date,
                       calendar: Calendar = .current) -> WatchWaterBalance? {
        guard let data, let balance = try? JSONDecoder().decode(Self.self, from: data),
              balance.isValid(at: now), balance.updatedAt >= calendar.startOfDay(for: now) else { return nil }
        if let previous, previous.isValid(at: now), balance.updatedAt <= previous.updatedAt { return nil }
        return balance
    }

    func matches(_ other: WatchWaterBalance, calendar: Calendar = .current) -> Bool {
        amount == other.amount && goal == other.goal && reportingDay == other.reportingDay
            && calendar.isDate(updatedAt, inSameDayAs: other.updatedAt)
    }
}

struct WatchCheckIn: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case water, breathing }

    static let key = "WatchHealth.checkIn.v1"
    static let attemptKey = "WatchHealth.checkIn.attempt"
    static let lifetime: TimeInterval = 7 * 86400
    var version = 1
    var eventID = UUID()
    let kind: Kind
    let occurredAt: Date
    let timeZoneID: String
    var milliliters: Int?
    var activeSeconds: Int?

    var title: String {
        switch kind {
        case .water: return milliliters.map { "喝水 \($0) 毫升" } ?? "喝水"
        case .breathing: return "慢呼吸 1 分钟"
        }
    }

    static func decode(_ data: Data?) -> WatchCheckIn? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    var payloadZone: TimeZone? {
        guard version == 1, occurredAt.timeIntervalSinceReferenceDate.isFinite,
              let zone = TimeZone(identifier: timeZoneID) else { return nil }
        switch kind {
        case .water:
            guard let milliliters, WaterServing.presets.contains(milliliters), activeSeconds == nil else { return nil }
        case .breathing:
            guard milliliters == nil, activeSeconds == Int(BreathingCycle.duration) else { return nil }
        }
        return zone
    }

    func validatedZone(at now: Date) -> TimeZone? {
        guard (-300...Self.lifetime).contains(now.timeIntervalSince(occurredAt)) else { return nil }
        return payloadZone
    }
}

struct WatchReceipt: Codable, Equatable, Sendable {
    static let key = "WatchHealth.receipt.v1"
    var version = 1
    let eventID: UUID
    let accepted: Bool

    static func decode(_ data: Data?) -> WatchReceipt? {
        guard let data, let receipt = try? JSONDecoder().decode(Self.self, from: data),
              receipt.version == 1 else { return nil }
        return receipt
    }
}

struct WatchOutbox: Codable, Equatable, Sendable {
    private static let retryInterval: TimeInterval = 60

    enum Delivery: String, Codable, Sendable {
        case live, deferred, queued, sent, failed
    }

    struct Item: Codable, Equatable, Sendable {
        let event: WatchCheckIn
        var attempts = 0
        var lastAttempt: Date?
        var delivery: Delivery?

        var message: String {
            switch delivery {
            case .live, .sent: return "\(event.title)已发送，待手机确认。"
            case .failed: return "\(event.title)发送失败，已保留，请重试。"
            case .deferred, .queued, nil: return "\(event.title)已排队，等待同步。"
            }
        }
    }

    private(set) var pending: [Item] = []
    private var expiredCount: Int?

    var reviewMessage: String? {
        guard let expiredCount, expiredCount > 0 else { return nil }
        return "有 \(expiredCount) 笔超过 7 天未确认，请在手机核对。"
    }

    mutating func confirmReview() { expiredCount = nil }

    static func restore(from stored: Any?) -> WatchOutbox? {
        guard let stored else { return WatchOutbox() }
        guard let data = stored as? Data, let queue = try? JSONDecoder().decode(Self.self, from: data),
              (queue.expiredCount ?? 0) >= 0 else { return nil }
        var identifiers: Set<UUID> = []
        for item in queue.pending {
            guard identifiers.insert(item.event.eventID).inserted, (0...3).contains(item.attempts),
                  item.event.validatedZone(at: item.lastAttempt ?? item.event.occurredAt) != nil else { return nil }
            if item.attempts == 0 {
                guard item.lastAttempt == nil, item.delivery == nil else { return nil }
            } else {
                guard item.lastAttempt != nil, item.delivery != .live || item.attempts == 1 else { return nil }
            }
        }
        return queue
    }

    mutating func enqueue(_ event: WatchCheckIn, at now: Date) -> Bool {
        guard event.validatedZone(at: now) != nil, !pending.contains(where: { $0.event.eventID == event.eventID }) else { return false }
        pending.append(Item(event: event))
        return true
    }

    func savingBreathing(_ event: WatchCheckIn, at now: Date, stored: WatchOutbox?,
                         write: (WatchOutbox) -> Bool) -> WatchOutbox? {
        guard event.kind == .breathing, let stored else { return nil }
        if let existing = stored.pending.first(where: { $0.event.eventID == event.eventID }) {
            return existing.event == event ? stored : nil
        }
        var next = self
        guard stored == self, next.enqueue(event, at: now), write(next) else { return nil }
        return next
    }

    mutating func receive(_ receipt: WatchReceipt) -> WatchCheckIn? {
        guard receipt.version == 1, let index = pending.firstIndex(where: { $0.event.eventID == receipt.eventID }),
              pending[index].attempts > 0 else { return nil }
        return pending.remove(at: index).event
    }

    func nextRetry(at now: Date, outstanding: Set<UUID>) -> Date? {
        pending.compactMap { item -> Date? in
            guard let last = item.lastAttempt, item.attempts < 3, item.delivery != .deferred,
                  !outstanding.contains(item.event.eventID), item.event.validatedZone(at: now) != nil else { return nil }
            let due = max(now, last.addingTimeInterval(Self.retryInterval))
            return due.timeIntervalSince(item.event.occurredAt) <= WatchCheckIn.lifetime ? due : nil
        }.min()
    }

    mutating func transfers(at now: Date, outstanding: Set<UUID>, manual: Bool = false,
                            reachable: Bool = false) -> [Item] {
        var events: [Item] = []
        for index in pending.indices {
            let item = pending[index]
            guard !outstanding.contains(item.event.eventID), item.event.validatedZone(at: now) != nil else { continue }
            if item.delivery != .deferred {
                guard manual || item.attempts < 3 else { continue }
                if !manual || item.delivery == .live, let last = item.lastAttempt,
                   now.timeIntervalSince(last) < Self.retryInterval { continue }
                pending[index].attempts = min(item.attempts, 2) + 1
            }
            pending[index].lastAttempt = now
            pending[index].delivery = reachable && item.attempts == 0 ? .live : .queued
            events.append(pending[index])
        }
        return events
    }

    mutating func deferTransfer(_ id: UUID, attemptedAt: Date, delivery: Delivery) -> Bool {
        guard let index = pending.firstIndex(where: { $0.event.eventID == id }),
              pending[index].lastAttempt == attemptedAt, pending[index].delivery == delivery,
              delivery == .live || delivery == .queued else { return false }
        pending[index].delivery = .deferred
        return true
    }

    mutating func finishTransfer(_ id: UUID, attemptedAt: Date, success: Bool) -> Bool {
        guard let index = pending.firstIndex(where: { $0.event.eventID == id }),
              pending[index].lastAttempt == attemptedAt, pending[index].delivery == .queued else { return false }
        pending[index].delivery = success ? .sent : .failed
        return true
    }

    mutating func removeExpired(at now: Date) -> Int {
        let previous = pending.count
        pending.removeAll { now.timeIntervalSince($0.event.occurredAt) > WatchCheckIn.lifetime }
        let removed = previous - pending.count
        if removed > 0 { expiredCount = min(Int.max - removed, expiredCount ?? 0) + removed }
        return removed
    }
}

struct WatchActivity: Codable, Equatable, Sendable {
    let move: Double?
    let exercise: Double?
    let stand: Double?
    let moveValue: Int?
    let usesMoveTime: Bool
    let hasReference: Bool
    var moveBelowUnit: Bool?

    var hasProgress: Bool { move != nil || exercise != nil || stand != nil }

    var isValid: Bool {
        (hasProgress || moveValue != nil) && (moveValue ?? 0) >= 0
            && (moveBelowUnit != true || moveValue == 0)
            && [move, exercise, stand].compactMap { $0 }.allSatisfy { (0...1).contains($0) }
    }

    var moveText: String? {
        guard let moveValue else { return nil }
        let unit = usesMoveTime ? "分钟" : "千卡"
        if moveValue == 0, moveBelowUnit == true || (move ?? 0) > 0 { return "活动不足 1 \(unit)" }
        return "活动 \(moveValue) \(unit)"
    }

    private func percent(_ fraction: Double?) -> String {
        guard let fraction, (0...1).contains(fraction) else { return "暂无" }
        if fraction > 0, fraction < 0.01 { return "不足 1%" }
        if fraction == 1 { return "100%" }
        return "\(min(99, Int((fraction * 100).nextUp)))%"
    }

    var ringText: String {
        return "活动 \(percent(move))，锻炼 \(percent(exercise))，站立 \(percent(stand))"
    }

    var ringReadings: WatchSnapshot.AccessoryReadings? {
        let values = [("活动", move), ("锻炼", exercise), ("站立", stand)]
        let labels = values.compactMap { title, fraction -> String? in
            guard let fraction, (0...1).contains(fraction) else { return nil }
            return "\(title) \(percent(fraction))"
        }
        guard let first = labels.first else { return nil }
        let multiple = labels.count > 1
        let marker = hasReference ? (multiple ? "（含参考）" : "（参考）") : ""
        let source = multiple ? "，部分圆环采用参考目标" : "，采用参考目标"
        let compact = first.replacingOccurrences(of: " ", with: "") + (multiple ? "等" : "") + marker
        return WatchSnapshot.AccessoryReadings(first: first + marker,
                                               second: multiple ? labels.dropFirst().joined(separator: " · ") : nil,
                                               spoken: ringText + (hasReference ? source : ""), compact: compact)
    }
}

enum DailyState: String, Codable, Sendable {
    case great = "状态很棒"
    case steady = "状态平稳"
    case elevated = "压力偏高"
    case high = "压力很高"
}

enum WatchNightBand: String, Codable, Equatable, Sendable {
    case below, within, above, unavailable

    var label: String {
        switch self {
        case .below: return "偏低"
        case .within: return "范围内"
        case .above: return "偏高"
        case .unavailable: return "不可评估"
        }
    }
}

enum SleepDebtLimits {
    static let windowNights = 7
    static let minimumBedtimeNights = 3
    static let goalRange = 300...540
    static let goalStep = 30
    static let ceiling = 540
}

struct WatchSleepDebt: Equatable, Sendable {
    let nights: Int
    let missing: String
    let suggestion: String
    let capped: Bool

    init?(_ snapshot: WatchSnapshot) {
        guard snapshot.sleepOngoing != true,
              let nights = snapshot.sleepDebtNights, (1...SleepDebtLimits.windowNights).contains(nights),
              let minutes = snapshot.sleepDebtMinutes, minutes >= 0, minutes <= nights * SleepDebtLimits.goalRange.upperBound,
              let suggested = snapshot.suggestedSleepMinutes, suggested >= SleepDebtLimits.goalRange.lowerBound,
              suggested <= SleepDebtLimits.ceiling,
              snapshot.debtUnderMinute != true || minutes <= 1 else { return nil }
        let capped = snapshot.suggestionCapped == true
        if capped {
            guard suggested == SleepDebtLimits.ceiling, minutes > 0 else { return nil }
        } else {
            let goal = suggested - minutes
            guard SleepDebtLimits.goalRange.contains(goal), minutes <= nights * goal,
                  (goal - SleepDebtLimits.goalRange.lowerBound).isMultiple(of: SleepDebtLimits.goalStep) else { return nil }
        }
        self.nights = nights
        missing = snapshot.debtUnderMinute == true ? "不足 1 分钟" : "\(minutes) 分钟"
        suggestion = "\(suggested) 分钟"
        self.capped = capped
    }

    var coverage: String { "近 \(SleepDebtLimits.windowNights) 晚有 \(nights) 晚有效" }
    var isTrial: Bool { nights < SleepDebtLimits.minimumBedtimeNights }
    var suggestionTitle: String { isTrial ? "目标加待补（试算）" : "建议时长（估算）" }
    var limit: String {
        let hours = SleepDebtLimits.ceiling / 60
        return capped ? "已按 \(hours) 小时封顶，不必一晚补足。" : "只计有效夜晚，估算时长最多 \(hours) 小时。"
    }
    var spoken: String { "\(coverage)，待补 \(missing)，\(suggestionTitle) \(suggestion)。\(limit)" }
}

struct WatchSnapshot: Codable, Equatable, Sendable {
    static let key = "WatchHealth.snapshot.v1"
    private static let clockTolerance: TimeInterval = 5 * 60

    static func supports(_ version: Int?) -> Bool {
        (1...2).contains(version ?? 1)
    }

    let recoveryScore: Int?
    let state: DailyState?
    let sleepMinutes: Int?
    let steps: Int?
    var updatedAt: Date
    var schemaVersion: Int?
    var readAt: Date?
    var emptyReason: String?
    var sleepScore: Int?
    var sleepOngoing: Bool?
    var recoveryBuilding: Bool?
    var stressScore: Int?
    var dailyHRV: Double?
    var activity: WatchActivity?
    var reportingDay: String?
    var sleepDebtNights: Int?
    var sleepDebtMinutes: Int?
    var suggestedSleepMinutes: Int?
    var debtUnderMinute: Bool?
    var suggestionCapped: Bool?
    var nightHRVBand: WatchNightBand?
    var nightPulseBand: WatchNightBand?

    static func empty(at date: Date) -> WatchSnapshot {
        WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: nil, updatedAt: date)
    }

    static func clear(at date: Date, reason: String? = nil) -> WatchSnapshot {
        var packet = empty(at: date)
        packet.schemaVersion = 2
        packet.emptyReason = reason
        return packet
    }

    func published(at date: Date) -> WatchSnapshot {
        var packet = self
        packet.updatedAt = date
        return packet
    }

    func hasSameContent(as other: WatchSnapshot) -> Bool {
        guard (schemaVersion ?? 1) == (other.schemaVersion ?? 1) else { return false }
        var packet = published(at: other.updatedAt)
        packet.schemaVersion = other.schemaVersion
        packet.readAt = other.readAt
        return packet == other
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    func hasValidTimestamp(at date: Date) -> Bool {
        let offset = updatedAt.timeIntervalSince(date)
        guard offset.isFinite, offset <= Self.clockTolerance else { return false }
        guard let readAt else { return true }
        let reportOffset = readAt.timeIntervalSince(min(date, updatedAt))
        return reportOffset.isFinite && reportOffset <= Self.clockTolerance
    }

    static func decode(_ data: Data, newerThan previous: WatchSnapshot? = nil, at now: Date = Date()) -> WatchSnapshot? {
        guard var snapshot = try? JSONDecoder().decode(WatchSnapshot.self, from: data),
              snapshot.hasValidTimestamp(at: now),
              (0...100).contains(snapshot.recoveryScore ?? 0),
              (snapshot.sleepMinutes ?? 0) >= 0, (snapshot.steps ?? 0) >= 0 else { return nil }
        if let previous, previous.hasValidTimestamp(at: now),
           snapshot.updatedAt <= previous.updatedAt { return nil }
        guard (0...100).contains(snapshot.sleepScore ?? 0), (0...100).contains(snapshot.stressScore ?? 0),
              snapshot.activity?.isValid != false, (snapshot.dailyHRV ?? 1) > 0,
              snapshot.dailyHRV?.isFinite != false else { return nil }
        if snapshot.sleepOngoing == true && (snapshot.sleepScore != nil || snapshot.recoveryScore != nil
            || snapshot.state != nil || snapshot.hasNightBands) {
            return nil
        }
        if snapshot.sleepDebtNights != nil || snapshot.sleepDebtMinutes != nil || snapshot.suggestedSleepMinutes != nil
            || snapshot.debtUnderMinute != nil || snapshot.suggestionCapped != nil {
            guard snapshot.sleepDebt != nil else { return nil }
        }
        if snapshot.recoveryScore == nil { snapshot.recoveryBuilding = nil }
        if snapshot.hasReadings { snapshot.emptyReason = nil }
        return snapshot
    }

    func reportingInterval(calendar: Calendar) -> DateInterval? {
        let stamp = reportingDay == nil ? updatedAt : (readAt ?? updatedAt)
        return WatchReportingDay.interval(for: stamp, source: reportingDay, calendar: calendar)
    }

    func isCurrent(at date: Date, calendar: Calendar = .current) -> Bool {
        guard hasValidTimestamp(at: date), let day = reportingInterval(calendar: calendar) else { return false }
        return date >= day.start && date < day.end
    }

    func isVisible(at date: Date, calendar: Calendar = .current) -> Bool {
        isCurrent(at: date, calendar: calendar) && hasReadings
    }

    var hasReadings: Bool {
        recoveryScore != nil || state != nil || sleepMinutes != nil || steps != nil
            || sleepScore != nil || stressScore != nil || dailyHRV != nil || activity != nil || sleepDebt != nil
            || hasAssessedNightBand
    }

    var hasNightBands: Bool { nightHRVBand != nil || nightPulseBand != nil }

    private var hasAssessedNightBand: Bool {
        (nightHRVBand ?? .unavailable) != .unavailable || (nightPulseBand ?? .unavailable) != .unavailable
    }

    var sleepDebt: WatchSleepDebt? { WatchSleepDebt(self) }

    var level: RecoveryLevel? { recoveryScore.map { RecoveryLevel(score: $0) } }
    var recoveryText: String {
        guard let level else { return "暂无恢复分" }
        return level.zoneLabel + (recoveryBuilding == true ? " · 建立中" : "")
    }

    var sleepGlance: String {
        if sleepOngoing == true { return "记录中" }
        return sleepScore.map { "\($0) 分" } ?? sleepText
    }

    var thirdTitle: String { stressScore == nil ? "今日状态" : "压力参考" }
    var thirdGlance: String { stressScore.map { "\($0) 分" } ?? stateText }
    var timeTitle: String { readAt == nil ? "更新于" : "报告截至" }

    var dailyHRVText: String? {
        guard let dailyHRV, dailyHRV.isFinite, dailyHRV > 0 else { return nil }
        if dailyHRV < 0.1 { return "心率变异性日均不足 0.1 毫秒" }
        return "心率变异性日均 \(String(format: "%.1f", dailyHRV)) 毫秒"
    }

    private var partialReadings: AccessoryReadings? {
        guard recoveryScore == nil, sleepMinutes == nil, sleepScore == nil, stressScore == nil, state == nil else { return nil }
        if steps != nil { return AccessoryReadings(first: stepsText, second: nil) }
        if let value = activity?.moveText ?? dailyHRVText { return AccessoryReadings(first: value, second: nil) }
        return activity?.ringReadings
    }

    var partialReading: String? {
        if let partialReadings { return partialReadings.summary }
        return primaryReadings == nil ? accessoryReadings?.summary : nil
    }

    struct AccessoryReadings: Equatable, Sendable {
        let first: String
        let second: String?
        var spoken: String?
        var compact: String?

        var summary: String { [first, second].compactMap { $0 }.joined(separator: " · ") }
    }

    private var primaryReadings: AccessoryReadings? {
        let status = stressScore.map { "压力参考 \($0)" } ?? state.map { "今日状态：\($0.rawValue)" }
        if sleepScore != nil || sleepMinutes != nil {
            return AccessoryReadings(first: "睡眠 \(sleepGlance)", second: status)
        }
        if let partialReadings { return partialReadings }
        guard let first = status ?? (steps == nil ? nil : stepsText) else { return nil }
        return AccessoryReadings(first: first, second: nil)
    }

    private var readingsWithDebt: AccessoryReadings? {
        guard let debt = sleepDebt else { return primaryReadings }
        let missing = "待补 \(debt.missing)"
        guard let primary = primaryReadings else {
            return AccessoryReadings(first: missing, second: debt.coverage, spoken: debt.spoken,
                                     compact: "待补\(debt.missing.replacingOccurrences(of: " ", with: ""))")
        }
        let second = primary.second ?? (sleepMinutes != nil || sleepScore != nil ? missing : nil)
        return AccessoryReadings(first: primary.first, second: second,
                                 spoken: (primary.spoken ?? primary.summary) + "，" + debt.spoken, compact: primary.compact)
    }

    var accessoryReadings: AccessoryReadings? {
        let base = readingsWithDebt
        guard hasNightBands, sleepOngoing != true else { return base }
        let variability = nightHRVBand.map { "夜间心率变异性 \($0.label)" }
        let resting = nightPulseBand.map { "静息心率 \($0.label)" }
        let spoken = "个人过往范围，" + [variability, resting].compactMap { $0 }.joined(separator: "，")
        if var base {
            let previous = base.spoken ?? base.summary
            base.spoken = previous + (previous.hasSuffix("。") ? "" : "，") + spoken
            return base
        }
        if let variability, nightHRVBand != .unavailable {
            return AccessoryReadings(first: variability, second: resting, spoken: spoken, compact: variability)
        }
        guard let resting, nightPulseBand != .unavailable else { return nil }
        return AccessoryReadings(first: resting, second: variability, spoken: spoken, compact: resting)
    }

    var stateText: String { state?.rawValue ?? "暂未评估" }
    var stepsText: String { steps.map { "\($0) 步" } ?? "暂无记录" }

    var sleepText: String {
        guard let minutes = sleepMinutes else { return "暂无记录" }
        if minutes == 0 { return "不足1分钟" }
        if minutes < 60 { return "\(minutes)分钟" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)小时" : "\(hours)小时\(remainder)分"
    }
}

extension WatchSnapshot {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let version: Int?
        if fields.contains(.schemaVersion) {
            version = try fields.decode(Int.self, forKey: .schemaVersion)
        } else {
            version = nil
        }
        guard Self.supports(version) else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: fields, debugDescription: "不支持的快照版本")
        }
        self.init(recoveryScore: try fields.decodeIfPresent(Int.self, forKey: .recoveryScore),
                  state: try fields.decodeIfPresent(DailyState.self, forKey: .state),
                  sleepMinutes: try fields.decodeIfPresent(Int.self, forKey: .sleepMinutes),
                  steps: try fields.decodeIfPresent(Int.self, forKey: .steps),
                  updatedAt: try fields.decode(Date.self, forKey: .updatedAt), schemaVersion: version)
        guard version == 2 else { return }
        readAt = try fields.decodeIfPresent(Date.self, forKey: .readAt)
        emptyReason = try fields.decodeIfPresent(String.self, forKey: .emptyReason)
        sleepScore = try fields.decodeIfPresent(Int.self, forKey: .sleepScore)
        sleepOngoing = try fields.decodeIfPresent(Bool.self, forKey: .sleepOngoing)
        recoveryBuilding = try fields.decodeIfPresent(Bool.self, forKey: .recoveryBuilding)
        stressScore = try fields.decodeIfPresent(Int.self, forKey: .stressScore)
        dailyHRV = try fields.decodeIfPresent(Double.self, forKey: .dailyHRV)
        activity = try fields.decodeIfPresent(WatchActivity.self, forKey: .activity)
        reportingDay = try fields.decodeIfPresent(String.self, forKey: .reportingDay)
        sleepDebtNights = try fields.decodeIfPresent(Int.self, forKey: .sleepDebtNights)
        sleepDebtMinutes = try fields.decodeIfPresent(Int.self, forKey: .sleepDebtMinutes)
        suggestedSleepMinutes = try fields.decodeIfPresent(Int.self, forKey: .suggestedSleepMinutes)
        debtUnderMinute = try fields.decodeIfPresent(Bool.self, forKey: .debtUnderMinute)
        suggestionCapped = try fields.decodeIfPresent(Bool.self, forKey: .suggestionCapped)
        nightHRVBand = try fields.decodeIfPresent(WatchNightBand.self, forKey: .nightHRVBand)
        nightPulseBand = try fields.decodeIfPresent(WatchNightBand.self, forKey: .nightPulseBand)
    }
}

enum WatchSnapshotRead: Equatable, Sendable {
    case missing, invalid, failed, value(WatchSnapshot)

    init(at now: Date, load: () throws -> Data?) {
        do {
            guard let data = try load() else { self = .missing; return }
            guard let snapshot = WatchSnapshot.decode(data, at: now) else { self = .invalid; return }
            self = .value(snapshot)
        } catch {
            self = .failed
        }
    }
}

struct WatchSnapshotCache {
    struct Update {
        let snapshot: WatchSnapshot
        let repairedCache: Bool
    }

    let file: URL

    func bytes(legacy: @autoclosure () -> Data?) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return legacy()
        }
    }

    func load(at now: Date, legacy: @autoclosure () -> Data?) throws -> WatchSnapshot? {
        guard let data = try bytes(legacy: legacy()) else { return nil }
        return WatchSnapshot.decode(data, at: now)
    }

    func update(_ data: Data?, current: WatchSnapshot?, at now: Date,
                legacy: @autoclosure () -> Data?) throws -> Update? {
        let stored = try load(at: now, legacy: legacy())
        let latest = [stored, current].compactMap { $0 }.filter { $0.hasValidTimestamp(at: now) }
            .max { $0.updatedAt < $1.updatedAt }
        guard let data, let incoming = WatchSnapshot.decode(data, newerThan: stored, at: now) else {
            guard let latest, latest != current else { return nil }
            return Update(snapshot: latest, repairedCache: false)
        }
        if let latest, incoming.updatedAt <= latest.updatedAt, incoming != latest { return nil }
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return Update(snapshot: incoming, repairedCache: current != nil && stored != current)
    }
}

enum WatchReceiveWait: Equatable {
    case wait(Duration), finished, cancelled, timedOut

    init(elapsed: Duration, activating: Bool, pending: Bool, cancelled: Bool) {
        guard !cancelled else { self = .cancelled; return }
        guard activating || pending else { self = .finished; return }
        let remaining = Duration.seconds(4) - elapsed
        guard remaining > .zero else { self = .timedOut; return }
        let delay: Duration
        if elapsed < .milliseconds(200) { delay = .milliseconds(100) }
        else if elapsed < .seconds(1) { delay = .milliseconds(250) }
        else { delay = .milliseconds(500) }
        self = .wait(min(delay, remaining))
    }
}

struct WatchSnapshotDisplay: Equatable, Sendable {
    enum Notice: String, Sendable {
        case waiting = "等待手机同步"
        case empty = "今日暂无数据"
        case expired = "数据已过期"
        case failed = "暂时无法读取"
        case invalid = "同步内容无效"

        var hint: String {
            switch self {
            case .waiting: return "请在配对手机上打开应用，下拉刷新“今日”。"
            case .empty: return "请在手机上检查健康记录和读取权限，再刷新“今日”。"
            case .expired: return "手表本地日期已变。请在手机上刷新“今日”。"
            case .failed: return "请稍后再查看，或在手表上打开应用。"
            case .invalid: return "请在配对手机上刷新“今日”。"
            }
        }

        var complicationHint: String {
            switch self {
            case .waiting: return "请打开手机应用"
            case .empty: return "请检查健康记录"
            case .expired: return "请用手机刷新"
            case .failed: return "请稍后再看"
            case .invalid: return "请用手机刷新"
            }
        }
    }

    let date: Date
    let notice: Notice?
    let score: Int?
    let updatedAt: Date?
    let readAt: Date?
    let readings: WatchSnapshot.AccessoryReadings?
    let clockText: String?
    let relevanceInterval: DateInterval?
    let recoveryText: String?
    let hint: String?
    let compactHint: String?

    init(date: Date, snapshot: WatchSnapshot? = nil, calendar: Calendar = .current, missingNotice: Notice = .waiting) {
        self.date = date
        if let snapshot, snapshot.isVisible(at: date, calendar: calendar) {
            notice = nil
            score = snapshot.recoveryScore
            updatedAt = snapshot.updatedAt
            readAt = snapshot.readAt
            readings = snapshot.accessoryReadings
            let stamp = snapshot.readAt ?? snapshot.updatedAt
            clockText = String(format: "%02d:%02d", calendar.component(.hour, from: stamp),
                               calendar.component(.minute, from: stamp))
            relevanceInterval = Self.relevanceInterval(for: snapshot, at: date, calendar: calendar)
            recoveryText = snapshot.level == nil ? nil : snapshot.recoveryText
            hint = nil
            compactHint = nil
        } else {
            score = nil
            updatedAt = nil
            readAt = nil
            readings = nil
            clockText = nil
            relevanceInterval = nil
            recoveryText = nil
            if let snapshot, snapshot.isCurrent(at: date, calendar: calendar) {
                notice = .empty
                switch snapshot.emptyReason {
                case "unavailable":
                    hint = "手机暂时无法读取健康数据。仍可记录喝水和慢呼吸。"
                    compactHint = "健康数据不可用"
                case "pending":
                    hint = "请先打开手机应用，检查健康读取权限，再刷新“今日”。"
                    compactHint = "请检查读取权限"
                case "failed":
                    hint = "手机读取失败，请稍后在手机上刷新“今日”。"
                    compactHint = "手机读取失败"
                default:
                    hint = Notice.empty.hint
                    compactHint = Notice.empty.complicationHint
                }
            } else if let snapshot, snapshot.updatedAt < date {
                notice = .expired
                hint = "数据可能已过期。请在手机上刷新“今日”。"
                compactHint = Notice.expired.complicationHint
            } else {
                notice = missingNotice
                hint = missingNotice.hint
                compactHint = missingNotice.complicationHint
            }
        }
    }

    var scoreText: String {
        if let notice { return notice.rawValue }
        return score.map { "恢复分 \($0)" } ?? "暂无恢复分"
    }

    var summary: String? { readings?.summary }

    var timeLabel: String? {
        guard let clockText else { return nil }
        return readAt == nil ? "更新于 \(clockText)" : "报告截至 \(clockText)"
    }

    var complicationLabel: String {
        guard let notice else { return [scoreText, recoveryText].compactMap { $0 }.joined(separator: "，") }
        return "\(notice.rawValue)。\(notice == .empty ? hint ?? notice.hint : notice.hint)"
    }

    var rectangularLabel: String {
        [complicationLabel, readings?.spoken ?? summary].compactMap { $0 }.joined(separator: "，")
    }

    var zone: RecoveryLevel.Zone? { score.map { RecoveryLevel(score: $0).zone } }

    var compactText: String {
        switch notice {
        case .waiting: return "待同步"
        case .expired: return "已过期"
        case .failed: return "读失败"
        case .invalid: return "需刷新"
        case .empty: return "无数据"
        case nil: return score.map { String($0) } ?? "暂无分"
        }
    }

    var compactInlineText: String {
        if notice != nil { return compactText }
        return score.map { "恢复 \($0)" } ?? scoreText
    }

    var dialLabel: String {
        if let zone { return "恢复·\(zone.rawValue)" }
        return compactHint ?? "恢复分"
    }

    var inlineText: String {
        guard let score else { return scoreText }
        return "\(dialLabel) \(score)"
    }

    var compactRectangularText: String {
        if score == nil, let readings { return readings.compact ?? readings.first }
        return compactText
    }

    var relevanceDuration: TimeInterval? {
        guard let relevanceInterval, date >= relevanceInterval.start else { return nil }
        return relevanceInterval.end.timeIntervalSince(date)
    }

    private static func relevanceInterval(for snapshot: WatchSnapshot, at date: Date, calendar: Calendar) -> DateInterval? {
        guard snapshot.recoveryScore != nil,
              let day = calendar.dateInterval(of: .day, for: date),
              let start = calendar.dateInterval(of: .minute, for: snapshot.readAt ?? snapshot.updatedAt)?.start,
              start >= day.start, start < day.end else { return nil }
        let end = min(start.addingTimeInterval(60 * 60), day.end)
        return end > date ? DateInterval(start: start, end: end) : nil
    }

    static func statusDates(snapshot: WatchSnapshot?, water: WatchWaterBalance? = nil, at now: Date,
                            calendar: Calendar = .current) -> [Date] {
        var dates: Set<Date> = [now]
        func includeDay(_ interval: DateInterval?) {
            guard let day = interval, day.end > now else { return }
            if day.start > now { dates.insert(day.start) }
            dates.insert(day.end)
        }
        if let snapshot, snapshot.hasValidTimestamp(at: now) { includeDay(snapshot.reportingInterval(calendar: calendar)) }
        if let water, water.isValid(at: now) { includeDay(water.reportingInterval(calendar: calendar)) }
        return dates.sorted()
    }

    static func timeline(snapshot: WatchSnapshot?, at now: Date, calendar: Calendar = .current) -> [WatchSnapshotDisplay] {
        statusDates(snapshot: snapshot, at: now, calendar: calendar).map {
            WatchSnapshotDisplay(date: $0, snapshot: snapshot, calendar: calendar)
        }
    }
}

struct WatchComplicationTimeline: Sendable {
    let entries: [WatchSnapshotDisplay]
    let failureStart: Date?

    init(snapshot: WatchSnapshot?, at now: Date, calendar: Calendar = .current) {
        var plan = WatchSnapshotDisplay.timeline(snapshot: snapshot, at: now, calendar: calendar)
        if let start = plan.compactMap(\.relevanceInterval).first?.start, start > now,
           !plan.contains(where: { $0.date == start }) {
            plan.append(WatchSnapshotDisplay(date: start, snapshot: snapshot, calendar: calendar))
            plan.sort { $0.date < $1.date }
        }
        entries = plan
        failureStart = nil
    }

    init(read: WatchSnapshotRead, at now: Date, failedSince: Date? = nil, calendar: Calendar = .current) {
        switch read {
        case .value(let snapshot):
            self.init(snapshot: snapshot, at: now, calendar: calendar)
        case .missing:
            self.init(snapshot: nil, at: now, calendar: calendar)
        case .invalid, .failed:
            self.init(notice: read == .failed ? .failed : .invalid, at: now, failedSince: failedSince)
        }
    }

    private init(notice: WatchSnapshotDisplay.Notice, at now: Date, failedSince: Date?) {
        entries = [WatchSnapshotDisplay(date: now, missingNotice: notice)]
        failureStart = notice == .failed ? min(failedSince ?? now, now) : nil
    }

    var nextReload: Date? {
        if let failureStart, let now = entries.first?.date {
            for delay in [300.0, 1200, 4800] {
                let retry = failureStart.addingTimeInterval(delay)
                if retry > now { return retry }
            }
            return nil
        }
        return entries.count > 1 ? entries.last?.date : nil
    }
    var relevanceInterval: DateInterval? { entries.compactMap(\.relevanceInterval).first }

    func requiresReload(comparedTo previous: WatchComplicationTimeline) -> Bool {
        guard entries.count == previous.entries.count else { return true }
        for index in entries.indices {
            let current = entries[index]
            let old = previous.entries[index]
            if index > 0 && current.date != old.date { return true }
            if current.notice != old.notice || current.score != old.score || current.readings != old.readings
                || current.recoveryText != old.recoveryText || current.timeLabel != old.timeLabel
                || current.hint != old.hint || current.compactHint != old.compactHint { return true }
        }
        return false
    }
}
