import Foundation

enum DailyState: String, Codable, Sendable {
    case great = "状态很棒"
    case steady = "状态平稳"
    case elevated = "压力偏高"
    case high = "压力很高"
}

struct WatchSnapshot: Codable, Equatable, Sendable {
    static let key = "WatchHealth.snapshot.v1"
    private static let clockTolerance: TimeInterval = 5 * 60

    let recoveryScore: Int?
    let state: DailyState?
    let sleepMinutes: Int?
    let steps: Int?
    let updatedAt: Date

    static func empty(at date: Date) -> WatchSnapshot {
        WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: nil, updatedAt: date)
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    func hasValidTimestamp(at date: Date) -> Bool {
        let offset = updatedAt.timeIntervalSince(date)
        return offset.isFinite && offset <= Self.clockTolerance
    }

    static func decode(_ data: Data, newerThan previous: WatchSnapshot? = nil, at now: Date = Date()) -> WatchSnapshot? {
        guard let snapshot = try? JSONDecoder().decode(WatchSnapshot.self, from: data),
              snapshot.hasValidTimestamp(at: now),
              (0...100).contains(snapshot.recoveryScore ?? 0),
              (snapshot.sleepMinutes ?? 0) >= 0, (snapshot.steps ?? 0) >= 0 else { return nil }
        if let previous, previous.hasValidTimestamp(at: now),
           snapshot.updatedAt <= previous.updatedAt { return nil }
        return snapshot
    }

    func isCurrent(at date: Date, calendar: Calendar = .current) -> Bool {
        hasValidTimestamp(at: date) && calendar.isDate(updatedAt, inSameDayAs: date)
    }

    func isVisible(at date: Date, calendar: Calendar = .current) -> Bool {
        isCurrent(at: date, calendar: calendar) && (recoveryScore != nil || state != nil || sleepMinutes != nil || steps != nil)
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

        var hint: String {
            switch self {
            case .waiting: return "请在配对手机上打开应用，下拉刷新“今日”。"
            case .empty: return "请在手机上检查健康记录和读取权限，再刷新“今日”。"
            case .expired: return "手表本地日期已变。请在手机上刷新“今日”。"
            }
        }

        var complicationHint: String {
            switch self {
            case .waiting: return "请打开手机应用"
            case .empty: return "请检查健康记录"
            case .expired: return "请用手机刷新"
            }
        }
    }

    let date: Date
    let notice: Notice?
    let score: Int?
    let updatedAt: Date?

    init(date: Date, snapshot: WatchSnapshot? = nil, calendar: Calendar = .current) {
        self.date = date
        if let snapshot, snapshot.isVisible(at: date, calendar: calendar) {
            notice = nil
            score = snapshot.recoveryScore
            updatedAt = snapshot.updatedAt
        } else {
            score = nil
            updatedAt = nil
            if let snapshot, snapshot.isCurrent(at: date, calendar: calendar) {
                notice = .empty
            } else if let snapshot, snapshot.updatedAt < date {
                notice = .expired
            } else {
                notice = .waiting
            }
        }
    }

    var scoreText: String {
        if let notice { return notice.rawValue }
        return score.map { "恢复分 \($0)" } ?? "暂无恢复分"
    }

    var complicationLabel: String {
        guard let notice else { return scoreText }
        return "\(notice.rawValue)。\(notice.hint)"
    }

    var compactText: String {
        switch notice {
        case .waiting: return "待同步"
        case .expired: return "已过期"
        case .empty: return "无数据"
        case nil: return score.map { String($0) } ?? "暂无分"
        }
    }

    var compactInlineText: String {
        if notice != nil { return compactText }
        return score.map { "恢复 \($0)" } ?? scoreText
    }

    static func timeline(snapshot: WatchSnapshot?, at now: Date, calendar: Calendar = .current) -> [WatchSnapshotDisplay] {
        var entries = [WatchSnapshotDisplay(date: now, snapshot: snapshot, calendar: calendar)]
        guard let snapshot, snapshot.hasValidTimestamp(at: now),
              let day = calendar.dateInterval(of: .day, for: snapshot.updatedAt), day.end > now else { return entries }
        if day.start > now {
            entries.append(WatchSnapshotDisplay(date: day.start, snapshot: snapshot, calendar: calendar))
        }
        entries.append(WatchSnapshotDisplay(date: day.end, snapshot: snapshot, calendar: calendar))
        return entries
    }
}
