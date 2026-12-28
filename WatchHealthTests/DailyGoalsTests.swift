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
            for invalid in [Int.min, -1, 0, rule.range.upperBound + 1, Int.max] {
                XCTAssertEqual(goal.validated(invalid), rule.defaultValue)
            }
            XCTAssertEqual(goal.validated(rule.range.lowerBound + 1), rule.step == 1 ? rule.range.lowerBound + 1 : rule.defaultValue)
        }
        XCTAssertEqual(SleepGoal.choices.filter { GoalSetting.sleep.validated($0) == $0 }, SleepGoal.choices)
    }

    func testOnlyThreeLinkedGoalsRequireConfirmationAndAcceptExactBounds() {
        XCTAssertEqual(GoalSetting.allCases.filter(\.requiresPreview), [.sleep, .exercise, .cup])
        let goals = DailyGoals()
        for setting in GoalSetting.allCases {
            var change = GoalChange(setting: setting, goals: goals)
            XCTAssertFalse(change.canConfirm(in: goals))
            let range = setting.configuration.range
            for value in [range.lowerBound, range.upperBound] {
                change.proposed = value
                XCTAssertEqual(change.canConfirm(in: goals), setting.requiresPreview)
                XCTAssertEqual(change.preview[setting], value)
            }
            for value in [Int.min, range.lowerBound - 1, range.upperBound + 1, Int.max] {
                change.proposed = value
                XCTAssertFalse(change.canConfirm(in: goals))
            }
            change.proposed = range.lowerBound + 1
            XCTAssertEqual(change.canConfirm(in: goals), setting == .cup)
        }
    }

    @MainActor
    func testDiscardingPreviewsLeavesAllSixValuesAndStoredKeysUntouched() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(450, forKey: SleepGoal.key)
        let preferences = GoalPreferences(defaults: defaults)
        let settings = GoalSetting.allCases
        let original = settings.map { preferences[$0] }
        let stored = settings.map { defaults.object(forKey: $0.configuration.key) as? Int }
        for setting in settings where setting.requiresPreview {
            var draft = GoalChange(setting: setting, goals: preferences.values)
            draft.proposed = setting.configuration.range.upperBound
            XCTAssertTrue(draft.canConfirm(in: preferences.values))
            XCTAssertNotEqual(draft.preview[setting], preferences[setting])
            XCTAssertEqual(settings.map { preferences[$0] }, original)
        }
        XCTAssertEqual(settings.map { defaults.object(forKey: $0.configuration.key) as? Int }, stored)
        let relaunched = GoalPreferences(defaults: defaults)
        XCTAssertEqual(settings.map { relaunched[$0] }, original)
    }

    @MainActor
    func testConfirmationPersistsOnlyEditedGoalAndRejectsStaleOrInvalidChanges() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = GoalPreferences(defaults: defaults)
        var change = GoalChange(setting: .cup, goals: preferences.values)
        preferences.confirm(change)
        change.proposed = 2001
        preferences.confirm(change)
        XCTAssertNil(defaults.object(forKey: GoalSetting.cup.configuration.key))
        change.proposed = 300
        preferences[.steps] = 9500
        preferences.confirm(change)
        XCTAssertEqual(preferences[.cup], 300)
        XCTAssertEqual(preferences[.steps], 9500)
        change.proposed = 350
        XCTAssertFalse(change.canConfirm(in: preferences.values))
        preferences.confirm(change)
        let restored = GoalPreferences(defaults: defaults)
        XCTAssertEqual(restored[.cup], 300)
        XCTAssertEqual(restored[.steps], 9500)
        for setting in [GoalSetting.water, .daylight, .sleep, .exercise] {
            XCTAssertNil(defaults.object(forKey: setting.configuration.key))
        }
    }

    @MainActor
    func testCupPreviewUsesCurrentLocalDayWithoutChangingRecordedCupsAtMidnight() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let midnight = Date(timeIntervalSince1970: 16 * 3600)
        let evening = midnight.addingTimeInterval(-1)
        let log = DailyLog(defaults: defaults, now: evening, timeZone: zone)
        let preferences = GoalPreferences(defaults: defaults)
        var change = GoalChange(setting: .cup, goals: preferences.values)
        change.proposed = 300
        XCTAssertEqual(change.waterImpact(counts: log.counts), "今天已记 0 杯，共 0 毫升。下一杯：250 → 300 毫升")
        for _ in 0..<3 { log.record(at: evening, timeZone: zone) { $0.drink() } }
        XCTAssertEqual(change.waterImpact(counts: log.previewCounts(at: evening, timeZone: zone)), "今天已记 3 杯，共 750 毫升。下一杯：250 → 300 毫升")
        XCTAssertEqual(change.waterImpact(counts: log.previewCounts(at: midnight, timeZone: zone)), "今天已记 0 杯，共 0 毫升。下一杯：250 → 300 毫升")
        XCTAssertEqual(log.counts?.cups, 3)
        XCTAssertEqual(log.counts?.water(using: preferences.values).value, 750)
        preferences.confirm(change)
        XCTAssertEqual(log.counts?.water(using: preferences.values).value, 750)
        XCTAssertEqual(log.counts?.waterLabels(using: preferences.values).add, "+ 300 毫升")
        let oldLog = DailyLog(defaults: defaults, now: evening, timeZone: zone)
        XCTAssertEqual(oldLog.counts?.cups, 3)
        XCTAssertEqual(DailyLog(defaults: defaults, now: midnight, timeZone: zone).counts?.cups, 0)
    }

    @MainActor
    func testCupPreviewReadsOtherLocalDateWithoutReplacingLoadedCheckIns() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 18 * 3600)
        let west = try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 3600))
        let east = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let log = DailyLog(defaults: defaults, now: now, timeZone: east)
        log.record(at: now, timeZone: east) { $0 = CheckIns(cups: 3, breaths: 1) }
        log.record(at: now, timeZone: west) { $0 = CheckIns(cups: 1, breaths: 2) }
        var change = GoalChange(setting: .cup, goals: DailyGoals())
        change.proposed = 50
        let preview = log.previewCounts(at: now, timeZone: east)
        XCTAssertEqual(preview, CheckIns(cups: 3, breaths: 1))
        XCTAssertEqual(change.waterImpact(counts: preview), "今天已记 3 杯，共 750 毫升。下一杯：250 → 50 毫升")
        XCTAssertTrue(log.isCurrent(at: now, timeZone: west))
        XCTAssertEqual(log.counts, CheckIns(cups: 1, breaths: 2))
        XCTAssertEqual(DailyLog(defaults: defaults, now: now, timeZone: east).counts, preview)
        XCTAssertNil(defaults.object(forKey: GoalSetting.cup.configuration.key))
    }

    func testExercisePreviewSeparatesMissingZeroPendingFailureAndStaleDay() {
        let now = Date(timeIntervalSince1970: 3600)
        let calendar = Calendar.current
        let identifier = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        var data = TodayReadings()
        data.prepare(for: DashboardDay(at: now, calendar: calendar), access: .requested)
        var change = GoalChange(setting: .exercise, goals: DailyGoals())
        change.proposed = 35
        func preview(at date: Date, pending: Set<String> = []) -> String? {
            change.healthImpact(readings: data, access: .requested, pending: pending, at: date, calendar: calendar).first
        }
        XCTAssertEqual(preview(at: now), "正在读取今日锻炼记录…")
        data.dashboard = Dashboard()
        data.snapshots[identifier] = MetricSnapshot(latest: .empty, today: .empty)
        XCTAssertEqual(preview(at: now), "今天暂无可读的锻炼记录，暂不判断是否达标。")
        XCTAssertEqual(preview(at: now, pending: [identifier]), "锻炼或活动圆环记录待授权。")
        data.snapshots[identifier] = MetricSnapshot(latest: .empty, today: .failed)
        XCTAssertEqual(preview(at: now), "今日锻炼读取失败，请返回后下拉重试。")
        data.snapshots[identifier] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .minutes)))
        XCTAssertEqual(preview(at: now), "今天截至读取时已锻炼 0 分钟：未达标 → 未达标")
        XCTAssertEqual(preview(at: now.addingTimeInterval(2 * 86400)), "正在更新今天的记录…")
    }

    func testExercisePreviewIgnoresPendingSourceAndSeparatesUnfinishedFromEmpty() {
        let now = Date(timeIntervalSince1970: 3600)
        let exercise = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        let summary = HKObjectType.activitySummaryType().identifier
        var data = TodayReadings()
        data.prepare(for: DashboardDay(at: now), access: .requested)
        data.dashboard = Dashboard()
        var change = GoalChange(setting: .exercise, goals: DailyGoals())
        change.proposed = 35
        func preview(pending: Set<String> = [], refreshing: Bool = false) -> [String] {
            change.healthImpact(readings: data, access: .requested, pending: pending, at: now,
                                calendar: .current, isRefreshing: refreshing)
        }
        XCTAssertEqual(preview(refreshing: true), ["正在读取今日锻炼记录…"])
        XCTAssertEqual(preview(), ["今天暂无可读的锻炼记录，暂不判断是否达标。"])
        data.snapshots[exercise] = MetricSnapshot(latest: .empty, today: .failed)
        XCTAssertEqual(preview(pending: [exercise]), ["锻炼或活动圆环记录待授权。"])
        data.dashboard = Dashboard(activity: ActivityReadings(minutes: 30))
        data.snapshots[exercise] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .minutes)))
        XCTAssertEqual(preview(pending: [exercise]), ["今天截至读取时已锻炼 30 分钟：已达标 → 未达标"])
        XCTAssertEqual(preview(pending: [summary]), ["今天截至读取时已锻炼 0 分钟：未达标 → 未达标"])
        XCTAssertEqual(preview(pending: [exercise, summary]), ["锻炼或活动圆环记录待授权。"])
    }

    func testExercisePreviewWaitsForPreferredSummaryAndUnfinishedFallback() {
        let now = Date(timeIntervalSince1970: 3600)
        let exercise = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        let summary = HKObjectType.activitySummaryType().identifier
        var data = TodayReadings()
        data.prepare(for: DashboardDay(at: now), access: .requested)
        var change = GoalChange(setting: .exercise, goals: DailyGoals())
        change.proposed = 35
        func preview(pending: Set<String> = []) -> [String] {
            change.healthImpact(readings: data, access: .requested, pending: pending, at: now,
                                calendar: .current, isRefreshing: true)
        }
        let loading = ["正在读取今日锻炼记录…"]
        XCTAssertEqual(preview(pending: [exercise]), loading)
        XCTAssertEqual(preview(pending: [summary]), loading)
        data.snapshots[exercise] = MetricSnapshot(latest: .empty, today: .value(.quantity(40, .minutes)))
        XCTAssertEqual(preview(), loading)
        XCTAssertEqual(preview(pending: [summary]), ["今天截至读取时已锻炼 40 分钟：已达标 → 已达标"])
        data.dashboard = Dashboard(activity: ActivityReadings(minutes: 0))
        XCTAssertEqual(preview(), ["今天截至读取时已锻炼 0 分钟：未达标 → 未达标"])
        data.dashboard = Dashboard(activity: ActivityReadings(summaryFailed: true))
        data.snapshots[exercise] = nil
        XCTAssertEqual(preview(), loading)
        data.snapshots[exercise] = MetricSnapshot(latest: .empty, today: .empty)
        XCTAssertEqual(preview(), ["今日锻炼读取失败，请返回后下拉重试。"])
    }

    func testExercisePreviewUsesUnroundedValuesAcrossOldAndNewThresholds() {
        let now = Date(timeIntervalSince1970: 3600)
        let day = DashboardDay(at: now)
        var data = TodayReadings()
        data.prepare(for: day, access: .requested)
        var change = GoalChange(setting: .exercise, goals: DailyGoals())
        change.proposed = 35
        let cases: [(Double, String)] = [
            (29.999, "不足30 分钟：未达标 → 未达标"), (30, "30 分钟：已达标 → 未达标"),
            (34.999, "不足35 分钟：已达标 → 未达标"), (35, "35 分钟：已达标 → 已达标")
        ]
        for (minutes, expected) in cases {
            data.dashboard = Dashboard(activity: ActivityReadings(minutes: minutes, minuteGoal: 45))
            let lines = change.healthImpact(readings: data, access: .requested, pending: [], at: now, calendar: .current)
            XCTAssertEqual(lines, ["今天截至读取时已锻炼 " + expected])
        }
    }

    func testLowerExerciseGoalUsesExactThresholdsEvenWhenDisplayRoundsUp() {
        let now = Date(timeIntervalSince1970: 43200)
        var data = TodayReadings()
        data.prepare(for: DashboardDay(at: now), access: .requested)
        var change = GoalChange(setting: .exercise, goals: DailyGoals())
        change.proposed = 25
        let cases: [(Double, String)] = [
            (24.999, "不足25 分钟：未达标 → 未达标"), (25, "25 分钟：未达标 → 已达标"),
            (29.999, "不足30 分钟：未达标 → 已达标"), (30, "30 分钟：已达标 → 已达标")
        ]
        for (minutes, expected) in cases {
            data.dashboard = Dashboard(activity: ActivityReadings(minutes: minutes, minuteGoal: 45))
            let preview = change.healthImpact(readings: data, access: .requested, pending: [], at: now,
                                              calendar: .current, isRefreshing: true)
            XCTAssertEqual(preview, ["今天截至读取时已锻炼 " + expected])
        }
    }

    @MainActor
    func testExerciseConfirmationUsesRingReadingButOnlyChangesPersonalGoal() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = GoalPreferences(defaults: defaults)
        let now = Date(timeIntervalSince1970: 3600)
        let day = DashboardDay(at: now)
        var data = TodayReadings()
        data.prepare(for: day, access: .requested)
        data.dashboard = Dashboard(activity: ActivityReadings(minutes: 30, minuteGoal: 45))
        let identifier = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        data.snapshots[identifier] = MetricSnapshot(latest: .empty, today: .value(.quantity(60, .minutes)))
        var change = GoalChange(setting: .exercise, goals: preferences.values)
        change.proposed = 40
        let preview = change.healthImpact(readings: data, access: .requested, pending: [], at: now, calendar: .current)
        XCTAssertEqual(preview, ["今天截至读取时已锻炼 30 分钟：已达标 → 未达标"])
        XCTAssertTrue(change.explanation.contains("优先使用活动圆环汇总"))
        XCTAssertTrue(change.explanation.contains("分析页按每日累计锻炼时间判断"))
        XCTAssertTrue(change.explanation.contains("不改变系统活动圆环目标"))
        let before = TodayCards(readings: data, day: day, access: .requested, refreshing: false,
                                counts: CheckIns(), goals: preferences.values)
        XCTAssertTrue(before.habits.exercise.achieved)
        preferences.confirm(change)
        let after = TodayCards(readings: data, day: day, access: .requested, refreshing: false,
                               counts: CheckIns(), goals: preferences.values)
        XCTAssertFalse(after.habits.exercise.achieved)
        XCTAssertEqual(after.rings.exercise.goal, 45)
        XCTAssertEqual(after.rings.exercise.value, before.rings.exercise.value)
        XCTAssertEqual(data.today(.appleExerciseTime), 60)
        XCTAssertEqual(GoalPreferences(defaults: defaults)[.exercise], 40)
        data.dashboard = Dashboard(activity: ActivityReadings(summaryFailed: true))
        let fallback = change.healthImpact(readings: data, access: .requested, pending: [], at: now, calendar: .current)
        XCTAssertEqual(fallback, ["今天截至读取时已锻炼 60 分钟：已达标 → 已达标"])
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
        XCTAssertEqual(counts.water(using: goals).value, 1000)
        XCTAssertFalse(counts.water(using: goals).achieved)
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
