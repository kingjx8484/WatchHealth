import Foundation
import HealthKit
import Observation

enum DailyAchievement: String, Sendable {
    case water, breathing, sleep, steps, daylight, exercise, move, stand

    var title: String {
        switch self {
        case .water: return "喝水"
        case .breathing: return "慢呼吸"
        case .sleep: return "睡眠"
        case .steps: return "步数"
        case .daylight: return "日光"
        case .exercise: return "锻炼"
        case .move: return "活动"
        case .stand: return "站立"
        }
    }

    static func records(_ counts: CheckIns, goals: DailyGoals) -> Set<Self> {
        var reached: Set<Self> = []
        if counts.water(using: goals).achieved { reached.insert(.water) }
        if Double(counts.breaths) >= goals.habits.breathingMinutes { reached.insert(.breathing) }
        return reached
    }

    static func health(_ cards: TodayCards) -> Set<Self> {
        guard cards.access == .requested, cards.readings.dashboard != nil else { return [] }
        let habits = cards.habits
        let rings = cards.rings
        var reached: Set<Self> = []
        if cards.dashboardMessage == nil, !cards.report.night.isOngoing, habits.sleep.achieved { reached.insert(.sleep) }
        if !cards.pendingReadIDs.contains(HKQuantityTypeIdentifier.stepCount.rawValue), habits.steps.achieved {
            reached.insert(.steps)
        }
        if !cards.pendingReadIDs.contains(HKQuantityTypeIdentifier.timeInDaylight.rawValue), habits.daylight.achieved {
            reached.insert(.daylight)
        }
        if habits.exercise.achieved || (!rings.exercise.isReference && rings.exercise.achieved) { reached.insert(.exercise) }
        if !rings.move.isReference, rings.move.achieved { reached.insert(.move) }
        if !rings.stand.isReference, rings.stand.achieved { reached.insert(.stand) }
        return reached
    }
}

struct CelebrationDecision {
    let handled: Set<DailyAchievement>
    let announce: Set<DailyAchievement>

    init(reached: Set<DailyAchievement>, previous: Set<DailyAchievement>, day: String, today: String,
         enabled: Bool, active: Bool) {
        let fresh: Set<DailyAchievement> = day == today ? reached.subtracting(previous) : []
        handled = previous.union(fresh)
        announce = enabled && active ? fresh : []
    }

    func storedValues(keeping stored: [String]) -> [String] {
        Set(stored).union(handled.map(\.rawValue)).sorted()
    }
}

@MainActor
@Observable
final class GoalCelebrations {
    private static let preference = "WatchHealth.goalCelebrations"
    private let defaults: UserDefaults
    private var badgeDay = ""
    @ObservationIgnored private var dismissal: Task<Void, Never>?
    private(set) var badge: Set<DailyAchievement> = []
    private(set) var feedback = 0
    var active = false {
        didSet { if !active { dismiss() } }
    }
    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.preference)
            if !enabled { dismiss() }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Self.preference) as? Bool ?? true
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        badge.removeAll()
    }

    func beginDay(_ today: String) {
        guard badgeDay != today else { return }
        badgeDay = today
        dismiss()
    }

    func reconcileWater(_ progress: GoalProgress?) {
        guard progress?.achieved != true, badge.contains(.water) else { return }
        badge.remove(.water)
        if badge.isEmpty { dismiss() }
    }

    func committed(day: String, before: CheckIns, after: CheckIns, goals: DailyGoals,
                   at now: Date = Date(), timeZone: TimeZone = .current) {
        let today = CheckIns.dayKey(at: now, timeZone: timeZone)
        let previous = DailyAchievement.records(before, goals: goals)
        let reached = DailyAchievement.records(after, goals: goals)
        if day == today, !badge.isEmpty {
            badge.subtract(previous.subtracting(reached))
            if badge.isEmpty { dismiss() }
        }
        process(reached.subtracting(previous), day: day, today: today)
    }

    func report(_ cards: TodayCards, at now: Date, timeZone: TimeZone = .current) {
        guard let day = cards.readings.day, day.timeZone == timeZone else { return }
        process(DailyAchievement.health(cards), day: CheckIns.dayKey(at: day.start, timeZone: day.timeZone),
                today: CheckIns.dayKey(at: now, timeZone: timeZone))
    }

    private func process(_ reached: Set<DailyAchievement>, day: String, today: String) {
        beginDay(today)
        guard !reached.isEmpty else { return }
        let key = today + ".celebrated"
        guard let stored = (defaults.object(forKey: key) ?? [String]()) as? [String] else { return }
        let previous = Set(stored.compactMap(DailyAchievement.init(rawValue:)))
        let result = CelebrationDecision(reached: reached, previous: previous, day: day, today: today,
                                         enabled: enabled, active: active)
        guard result.handled != previous else { return }
        let values = result.storedValues(keeping: stored)
        defaults.set(values, forKey: key)
        guard defaults.stringArray(forKey: key) == values, !result.announce.isEmpty else { return }
        if badge.isEmpty { feedback += 1 }
        badge.formUnion(result.announce)
        dismissal?.cancel()
        dismissal = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }
}
