import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class DailyGoalsTests: XCTestCase {
    func testAllDefaultsAndBounds() {
        let goals = DailyGoals()
        XCTAssertEqual(GoalSetting.allCases.map { goals[$0] }, [420, 8000, 30, 30, 2000, 250])
        XCTAssertEqual(GoalSetting.allCases.map { $0.configuration.key }, [
            "WatchHealth.sleepGoalMinutes", "WatchHealth.stepGoal", "WatchHealth.daylightGoalMinutes",
            "WatchHealth.exerciseGoalMinutes", "WatchHealth.waterGoalML", "WatchHealth.cupSizeML"
        ])
        for goal in GoalSetting.allCases {
            let rule = goal.configuration
            XCTAssertEqual(goal.validated(rule.range.lowerBound), rule.range.lowerBound)
            XCTAssertEqual(goal.validated(rule.range.upperBound), rule.range.upperBound)
            for invalid in [Int.min, -1, 0, rule.range.lowerBound + 1, Int.max] {
                XCTAssertEqual(goal.validated(invalid), rule.defaultValue)
            }
        }
        XCTAssertEqual(SleepGoal.choices.filter { GoalSetting.sleep.validated($0) == $0 }, SleepGoal.choices)
    }

    func testGoalsRecalculateCurrentCardsAndDebtWithoutChangingTheSamples() throws {
        let day = DashboardDay(at: Date(timeIntervalSinceReferenceDate: 1000))
        var readings = TodayReadings()
        readings.prepare(for: day, access: .requested)
        let night = NightReading(seconds: 7 * 3600)
        readings.dashboard = Dashboard(recovery: RecoveryReport(newestFirst: [night]))
        func set(_ identifier: HKQuantityTypeIdentifier, _ amount: Double, _ unit: MetricUnit) {
            readings.snapshots[identifier.rawValue] = MetricSnapshot(latest: .empty, today: .value(.quantity(amount, unit)))
        }
        set(.stepCount, 8000, .steps)
        set(.timeInDaylight, 30, .minutes)
        set(.appleExerciseTime, 30, .minutes)
        let counts = CheckIns(cups: 4, breaths: 1)
        var goals = DailyGoals()
        func cards() -> TodayCards {
            TodayCards(readings: readings, day: day, access: .requested, refreshing: false, counts: counts, goals: goals)
        }
        XCTAssertEqual(cards().habits.completed, 5)
        XCTAssertEqual(counts.water(using: goals).fraction, 0.5)
        goals[.sleep] = 480
        goals[.steps] = 10000
        goals[.daylight] = 45
        goals[.exercise] = 60
        goals[.water] = 1500
        goals[.cup] = 375
        XCTAssertEqual(cards().habits.completed, 1)
        XCTAssertEqual(cards().rings.exercise.goal, 30)
        XCTAssertEqual(cards().habits.steps.value, 8000)
        XCTAssertEqual(counts.water(using: goals).value, 1500)
        XCTAssertTrue(counts.water(using: goals).achieved)
        let debt = try XCTUnwrap(SleepDebt(newestFirst: [night.seconds, nil], goal: goals.sleep))
        XCTAssertEqual(debt.missingMinutes, 60)
    }

    @MainActor
    func testRestoresExistingSleepPreferenceAndAllSixKeys() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(510, forKey: "WatchHealth.sleepGoalMinutes")
        defaults.set(-100, forKey: "WatchHealth.cupSizeML")
        let preferences = GoalPreferences(defaults: defaults)
        XCTAssertEqual(preferences.values.sleep.minutes, 510)
        XCTAssertEqual(preferences[.cup], 250)
        for goal in GoalSetting.allCases { preferences[goal] = goal.configuration.range.upperBound }
        let restored = GoalPreferences(defaults: defaults)
        for goal in GoalSetting.allCases {
            XCTAssertEqual(restored[goal], goal.configuration.range.upperBound)
            XCTAssertEqual(defaults.integer(forKey: goal.configuration.key), restored[goal])
        }
    }
}
