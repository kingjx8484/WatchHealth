import Foundation
import Observation

enum GoalSetting: String, CaseIterable, Identifiable, Sendable {
    case sleep = "睡眠时长"
    case steps = "步数"
    case daylight = "日光照射"
    case exercise = "锻炼时间"
    case water = "喝水量"
    case cup = "每杯容量"

    var id: Self { self }

    var configuration: (key: String, defaultValue: Int, range: ClosedRange<Int>, step: Int) {
        switch self {
        case .sleep: return (SleepGoal.key, SleepGoal.defaultMinutes, SleepGoal.range, SleepGoal.step)
        case .steps: return ("WatchHealth.stepGoal", 8000, 500...50000, 500)
        case .daylight: return ("WatchHealth.daylightGoalMinutes", 30, 5...360, 5)
        case .exercise: return ("WatchHealth.exerciseGoalMinutes", 30, 5...240, 5)
        case .water: return ("WatchHealth.waterGoalML", 2000, 100...6000, 100)
        case .cup: return ("WatchHealth.cupSizeML", 250, 50...1000, 25)
        }
    }

    func validated(_ value: Int?) -> Int {
        let rule = configuration
        guard let value, rule.range.contains(value), (value - rule.range.lowerBound).isMultiple(of: rule.step) else {
            return rule.defaultValue
        }
        return value
    }
}

struct DailyGoals: Sendable {
    private var stored: [GoalSetting: Int] = [:]

    subscript(goal: GoalSetting) -> Int {
        get { goal.validated(stored[goal]) }
        set { stored[goal] = goal.validated(newValue) }
    }

    var sleep: SleepGoal { SleepGoal(minutes: self[.sleep]) }

    var habits: HabitGoals {
        HabitGoals(sleepHours: sleep.hours, steps: Double(self[.steps]), daylightMinutes: Double(self[.daylight]),
                   exerciseMinutes: Double(self[.exercise]))
    }
}

@MainActor
@Observable
final class GoalPreferences {
    private let defaults: UserDefaults
    private(set) var values = DailyGoals()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for goal in GoalSetting.allCases {
            values[goal] = defaults.integer(forKey: goal.configuration.key)
        }
    }

    subscript(goal: GoalSetting) -> Int {
        get { values[goal] }
        set {
            values[goal] = newValue
            defaults.set(values[goal], forKey: goal.configuration.key)
        }
    }
}
