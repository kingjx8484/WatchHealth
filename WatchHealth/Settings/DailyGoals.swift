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

    var requiresPreview: Bool { self == .cup || self == .sleep || self == .exercise }

    func formatted(_ value: Int) -> String {
        let unit: String
        switch self {
        case .sleep: return MetricFormatter.duration(Double(value) * 60)
        case .steps: unit = "步"
        case .daylight, .exercise: unit = "分钟"
        case .water, .cup: unit = "毫升"
        }
        return "\(MetricFormatter.number(Double(value))) \(unit)"
    }

    var configuration: (key: String, defaultValue: Int, range: ClosedRange<Int>, step: Int) {
        switch self {
        case .sleep: return (SleepGoal.key, SleepGoal.defaultMinutes, SleepGoal.range, SleepGoal.step)
        case .steps: return ("WatchHealth.stepGoal", 8000, 500...50000, 500)
        case .daylight: return ("WatchHealth.daylightGoalMinutes", 30, 5...360, 5)
        case .exercise: return ("WatchHealth.exerciseGoalMinutes", 30, 5...240, 5)
        case .water: return ("WatchHealth.waterGoalML", 2000, 100...6000, 100)
        case .cup: return ("WatchHealth.cupSizeML", WaterServing.standard, WaterServing.range, 1)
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

struct GoalChange {
    let setting: GoalSetting
    let original: DailyGoals
    var proposed: Int

    init(setting: GoalSetting, goals: DailyGoals) {
        self.setting = setting
        original = goals
        proposed = goals[setting]
    }

    var preview: DailyGoals {
        var goals = original
        goals[setting] = proposed
        return goals
    }

    func canConfirm(in goals: DailyGoals) -> Bool {
        setting.requiresPreview && original[setting] == goals[setting] && proposed != original[setting]
            && setting.validated(proposed) == proposed
    }
}

@MainActor
@Observable
final class GoalPreferences {
    private let defaults: UserDefaults
    private(set) var values = DailyGoals()
    var wake: WakeGoal {
        didSet { defaults.set(wake.minutes, forKey: WakeGoal.key) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.wake = WakeGoal(minutes: defaults.object(forKey: WakeGoal.key) as? Int)
        for goal in GoalSetting.allCases {
            values[goal] = defaults.integer(forKey: goal.configuration.key)
        }
    }

    func confirm(_ change: GoalChange) {
        guard change.canConfirm(in: values) else { return }
        self[change.setting] = change.proposed
    }

    subscript(goal: GoalSetting) -> Int {
        get { values[goal] }
        set {
            values[goal] = newValue
            defaults.set(values[goal], forKey: goal.configuration.key)
        }
    }
}
