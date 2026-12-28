import Foundation
import Observation

struct CheckIns: Equatable {
    private(set) var cups: Int
    private(set) var breaths: Int

    init(cups: Int = 0, breaths: Int = 0) {
        self.cups = max(0, cups)
        self.breaths = max(0, breaths)
    }

    func water(using goals: DailyGoals = DailyGoals()) -> GoalProgress {
        GoalProgress(Double(cups) * Double(goals[.cup]), goal: Double(goals[.water]))
    }

    var waterCaption: String { "今日喝水 · \(cups) 杯" }
    var breathingCaption: String { "慢呼吸 · 今天 \(breaths) 次" }
    var canUndoDrink: Bool { cups > 0 }

    func waterLabels(using goals: DailyGoals) -> (amount: String, add: String) {
        let progress = water(using: goals)
        let amount = "\(MetricFormatter.number(progress.value)) / \(MetricFormatter.number(progress.goal)) 毫升"
        return (amount, "+ \(goals[.cup]) 毫升")
    }

    mutating func drink() { if cups < Int.max { cups += 1 } }
    mutating func undoDrink() { if canUndoDrink { cups -= 1 } }
    mutating func finishBreathing() { if breaths < Int.max { breaths += 1 } }

    static func dayKey(at date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "WatchHealth.daily.\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}

@MainActor
@Observable
final class DailyLog {
    private let defaults: UserDefaults
    private var loadedKey = ""
    private(set) var date: Date
    private(set) var counts = CheckIns()

    init(defaults: UserDefaults = .standard, now: Date = Date(), timeZone: TimeZone = .current) {
        self.defaults = defaults
        date = now
        load(at: now, timeZone: timeZone)
    }

    @discardableResult
    func load(at now: Date, timeZone: TimeZone = .current) -> String {
        date = now
        let key = CheckIns.dayKey(at: now, timeZone: timeZone)
        loadedKey = key
        counts = storedCounts(for: key)
        return key
    }

    private func storedCounts(for key: String) -> CheckIns {
        CheckIns(cups: defaults.integer(forKey: key + ".cups"), breaths: defaults.integer(forKey: key + ".breaths"))
    }

    func previewCounts(at now: Date, timeZone: TimeZone = .current) -> CheckIns {
        let key = CheckIns.dayKey(at: now, timeZone: timeZone)
        return key == loadedKey ? counts : storedCounts(for: key)
    }

    func isCurrent(at now: Date, timeZone: TimeZone = .current) -> Bool {
        loadedKey == CheckIns.dayKey(at: now, timeZone: timeZone)
    }

    func record(at now: Date = Date(), timeZone: TimeZone = .current, _ action: (inout CheckIns) -> Void) {
        let key = load(at: now, timeZone: timeZone)
        action(&counts)
        defaults.set(counts.cups, forKey: key + ".cups")
        defaults.set(counts.breaths, forKey: key + ".breaths")
    }
}

struct BreathingCycle {
    static let duration: TimeInterval = 60
    static let instruction = "练满 \(MetricFormatter.duration(duration))记 1 次"
    static let startTitle = "开始 \(MetricFormatter.duration(duration))"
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
    private(set) var finished = false

    func cycle(at uptime: TimeInterval) -> BreathingCycle {
        let current = startedAt.map { max(0, uptime - $0) } ?? 0
        return BreathingCycle(elapsed: accumulated + current)
    }

    mutating func setActive(_ active: Bool, at uptime: TimeInterval) {
        guard !finished, uptime.isFinite else { return }
        if active, startedAt == nil {
            startedAt = uptime
        } else if !active, let start = startedAt {
            accumulated += max(0, uptime - start)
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
}
