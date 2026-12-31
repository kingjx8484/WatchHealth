import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class GoalCelebrationsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 86400 + 1800)
    private let zone = TimeZone(secondsFromGMT: 0)!
    private var day: String { CheckIns.dayKey(at: now, timeZone: zone) }

    private var goals: DailyGoals {
        var values = DailyGoals()
        values[.water] = 500
        return values
    }

    private func cards(_ dashboard: Dashboard?, steps: QueryResult<MetricValue> = .empty,
                       daylight: QueryResult<MetricValue> = .empty, access: HealthAccess = .requested,
                       pending: Set<String> = []) -> TodayCards {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = DashboardDay(at: now, calendar: calendar)
        var readings = TodayReadings()
        readings.prepare(for: today, access: .requested)
        readings.dashboard = dashboard
        readings.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: steps)
        readings.snapshots[HKQuantityTypeIdentifier.timeInDaylight.rawValue] = MetricSnapshot(latest: .empty, today: daylight)
        return TodayCards(readings: readings, day: today, access: access, refreshing: false, counts: nil,
                          goals: goals, pendingReadIDs: pending)
    }

    @MainActor
    private func connectedLog(_ defaults: UserDefaults, celebrations: GoalCelebrations) -> DailyLog {
        let log = DailyLog(defaults: defaults, now: now, timeZone: zone)
        log.onCommit = { [now, zone, goals] key, before, after in
            celebrations.committed(day: key, before: before, after: after, goals: goals, at: now, timeZone: zone)
        }
        return log
    }

    @MainActor
    func testCelebrationLiveInstancesMergeNewGoalsWithoutReplayingEachOthersFeedback() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = GoalCelebrations(defaults: defaults)
        let second = GoalCelebrations(defaults: defaults)
        first.active = true
        second.active = true
        defaults.set(["futureGoal"], forKey: day + ".celebrated")
        let steps = cards(Dashboard(), steps: .value(.quantity(8000, .steps)))
        let both = cards(Dashboard(), steps: .value(.quantity(8000, .steps)), daylight: .value(.quantity(30, .minutes)))
        first.report(steps, at: now, timeZone: zone)
        second.report(both, at: now, timeZone: zone)
        XCTAssertEqual(first.badge, [.steps])
        XCTAssertEqual(second.badge, [.daylight])
        first.dismiss()
        first.report(both, at: now, timeZone: zone)
        XCTAssertTrue(first.badge.isEmpty)
        XCTAssertEqual(first.feedback, 1)
        XCTAssertEqual(second.feedback, 1)
        XCTAssertEqual(defaults.stringArray(forKey: day + ".celebrated"), ["daylight", "futureGoal", "steps"])
    }

    @MainActor
    func testCelebrationPendingAndFailedReportsDoNotConsumeLaterFirstCrossing() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let reached = QueryResult<MetricValue>.value(.quantity(8000, .steps))
        let pending = cards(Dashboard(), steps: reached, pending: [HKQuantityTypeIdentifier.stepCount.rawValue])
        for report in [pending, cards(Dashboard(), steps: .failed), cards(Dashboard(), steps: .value(.quantity(0, .steps)))] {
            state.report(report, at: now, timeZone: zone)
        }
        XCTAssertNil(defaults.object(forKey: day + ".celebrated"))
        XCTAssertEqual(state.feedback, 0)
        state.report(cards(Dashboard(), steps: reached), at: now, timeZone: zone)
        XCTAssertEqual(state.badge, [.steps])
        state.dismiss()
        state.report(pending, at: now, timeZone: zone)
        state.report(cards(Dashboard(), steps: reached), at: now, timeZone: zone)
        XCTAssertTrue(state.badge.isEmpty)
        XCTAssertEqual(state.feedback, 1)
    }

    @MainActor
    func testCelebrationConflictingWatchPayloadCannotPreemptASeparateDrink() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let log = connectedLog(defaults, celebrations: state)
        let first = WatchCheckIn(kind: .water, occurredAt: now, timeZoneID: "GMT", milliliters: 250)
        var conflict = first
        conflict.milliliters = 500
        XCTAssertEqual(log.receive(first, at: now)?.accepted, true)
        XCTAssertNil(log.receive(conflict, at: now))
        XCTAssertEqual(log.counts?.water(using: goals).value, 250)
        XCTAssertNil(defaults.object(forKey: day + ".celebrated"))
        let second = WatchCheckIn(kind: .water, occurredAt: now, timeZoneID: "GMT", milliliters: 250)
        XCTAssertEqual(log.receive(second, at: now)?.accepted, true)
        XCTAssertEqual(state.badge, [.water])
        state.dismiss()
        XCTAssertEqual(log.receive(first, at: now)?.accepted, true)
        XCTAssertEqual(log.receive(second, at: now)?.accepted, true)
        XCTAssertEqual(log.counts?.water(using: goals).value, 500)
        XCTAssertTrue(state.badge.isEmpty)
        XCTAssertEqual(state.feedback, 1)
    }

    func testCelebrationDecisionKeepsEarnedGoalsAfterUndoAndOnlyAnnouncesNewOnes() {
        let first = CelebrationDecision(reached: [.water, .steps], previous: [.steps], day: day, today: day,
                                        enabled: true, active: true)
        XCTAssertEqual(first.announce, [.water])
        let undo = CelebrationDecision(reached: [], previous: first.handled, day: day, today: day, enabled: true, active: true)
        XCTAssertEqual(undo.handled, [.water, .steps])
        let again = CelebrationDecision(reached: [.water, .breathing], previous: undo.handled, day: day, today: day,
                                        enabled: true, active: true)
        XCTAssertEqual(again.announce, [.breathing])
        XCTAssertEqual(again.handled, [.water, .steps, .breathing])
    }

    func testCelebrationLedgerKeepsUnrecognizedFlagsWhenAddingNewGoals() {
        let decision = CelebrationDecision(reached: [.steps, .water], previous: [.water], day: day, today: day,
                                           enabled: true, active: true)
        XCTAssertEqual(decision.announce, [.steps])
        XCTAssertEqual(decision.storedValues(keeping: ["water", "futureGoal", "water"]), ["futureGoal", "steps", "water"])
    }

    @MainActor
    func testCelebrationWatchAndReportShareOneLedgerAcrossFreshDefaultsInstances() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let drink = WatchCheckIn(kind: .water, occurredAt: now, timeZoneID: "GMT", milliliters: 500)
        let first = GoalCelebrations(defaults: defaults)
        first.active = true
        let log = connectedLog(defaults, celebrations: first)
        XCTAssertEqual(log.receive(drink, at: now)?.accepted, true)
        let activity = ActivityReadings(minutes: 20, minuteGoal: 20)
        first.report(cards(Dashboard(activity: activity), steps: .value(.quantity(8000, .steps))), at: now, timeZone: zone)
        XCTAssertEqual(first.badge, [.water, .exercise, .steps])
        XCTAssertEqual(first.feedback, 1)
        first.active = false
        let reopened = try XCTUnwrap(UserDefaults(suiteName: name))
        XCTAssertEqual(reopened.stringArray(forKey: day + ".celebrated"), ["exercise", "steps", "water"])
        let restored = GoalCelebrations(defaults: reopened)
        restored.active = true
        let reloaded = connectedLog(reopened, celebrations: restored)
        XCTAssertEqual(reloaded.receive(drink, at: now)?.accepted, true)
        XCTAssertEqual(reloaded.counts?.cups, 1)
        let later = ActivityReadings(minutes: 30, minuteGoal: 20)
        restored.report(cards(Dashboard(activity: later), steps: .value(.quantity(9000, .steps))), at: now, timeZone: zone)
        XCTAssertTrue(restored.badge.isEmpty)
        XCTAssertEqual(restored.feedback, 0)
        XCTAssertTrue(reloaded.record(at: now, timeZone: zone) { $0.finishBreathing() })
        XCTAssertEqual(restored.badge, [.breathing])
        XCTAssertEqual(restored.feedback, 1)
    }

    @MainActor
    func testCelebrationDisabledWatchDrinkStaysSilentAfterReenableUndoAndRestart() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = GoalCelebrations(defaults: defaults)
        first.enabled = false
        let state = GoalCelebrations(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        XCTAssertFalse(state.enabled)
        state.active = true
        let log = connectedLog(defaults, celebrations: state)
        let drink = WatchCheckIn(kind: .water, occurredAt: now, timeZoneID: "GMT", milliliters: 500)
        XCTAssertEqual(log.receive(drink, at: now)?.accepted, true)
        XCTAssertEqual(log.counts?.water(using: goals).value, 500)
        XCTAssertTrue(state.badge.isEmpty)
        state.enabled = true
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
        XCTAssertEqual(log.receive(drink, at: now)?.accepted, true)
        XCTAssertEqual(log.counts?.water(using: goals).value, 0)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
        XCTAssertEqual(state.feedback, 0)
        XCTAssertTrue(state.badge.isEmpty)
        let restored = GoalCelebrations(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        XCTAssertTrue(restored.enabled)
        restored.active = true
        restored.committed(day: day, before: CheckIns(), after: CheckIns(cups: 2), goals: goals, at: now, timeZone: zone)
        XCTAssertEqual(restored.feedback, 0)
    }

    @MainActor
    func testCelebrationUndoAndSwitchOnlyDismissVisibleGoalsWithoutReplayingFeedback() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let log = connectedLog(defaults, celebrations: state)
        let report = cards(Dashboard(), daylight: .value(.quantity(30, .minutes)))
        state.report(report, at: now, timeZone: zone)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
        XCTAssertEqual(state.badge, [.water, .daylight])
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
        XCTAssertEqual(state.badge, [.daylight])
        state.enabled = false
        XCTAssertTrue(state.badge.isEmpty)
        state.enabled = true
        state.report(report, at: now, timeZone: zone)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
        XCTAssertTrue(state.badge.isEmpty)
        XCTAssertEqual(state.feedback, 1)
    }

    @MainActor
    func testCelebrationChangingTimeZoneWithinSameLocalDateDoesNotGiveSecondChance() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let east = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        XCTAssertEqual(CheckIns.dayKey(at: now, timeZone: east), day)
        for current in [zone, east] {
            state.committed(day: day, before: CheckIns(), after: CheckIns(breaths: 1), goals: goals, at: now, timeZone: current)
            state.dismiss()
        }
        XCTAssertEqual(state.feedback, 1)
    }

    func testCelebrationDisabledOrInactiveConsumesOnlyTodaysAchievements() {
        for (enabled, active) in [(false, true), (true, false), (false, false)] {
            let result = CelebrationDecision(reached: [.move], previous: [], day: day, today: day,
                                             enabled: enabled, active: active)
            XCTAssertTrue(result.announce.isEmpty)
            XCTAssertEqual(result.handled, [.move])
            let resumed = CelebrationDecision(reached: [.move], previous: result.handled, day: day, today: day,
                                              enabled: true, active: true)
            XCTAssertTrue(resumed.announce.isEmpty)
        }
        let late = CelebrationDecision(reached: [.water], previous: [.move], day: "昨天", today: day, enabled: true, active: true)
        XCTAssertTrue(late.announce.isEmpty)
        XCTAssertEqual(late.handled, [.move])
    }

    func testCelebrationHealthUsesActualThresholdsAndOneExerciseIdentity() {
        let report = RecoveryReport(newestFirst: [NightReading(seconds: 25200)])
        let activity = ActivityReadings(calories: 450, minutes: 30, hours: 10, calorieGoal: 450, minuteGoal: 25, hourGoal: 10)
        let view = cards(Dashboard(recovery: report, activity: activity), steps: .value(.quantity(8000, .steps)),
                         daylight: .value(.quantity(30, .minutes)))
        XCTAssertEqual(DailyAchievement.health(view), [.sleep, .steps, .daylight, .exercise, .move, .stand])
        let ringOnly = ActivityReadings(minutes: 25, minuteGoal: 25)
        XCTAssertEqual(DailyAchievement.health(cards(Dashboard(activity: ringOnly))), [.exercise])
    }

    func testCelebrationExcludesReferenceRingsButKeepsPersonalHabitAndMoveTime() {
        let references = ActivityReadings(calories: 600, minutes: 30, hours: 12)
        XCTAssertEqual(DailyAchievement.health(cards(Dashboard(activity: references))), [.exercise])
        var timed = ActivityReadings(usesMoveTime: true, moveMinutes: 40)
        XCTAssertTrue(DailyAchievement.health(cards(Dashboard(activity: timed))).isEmpty)
        timed.moveMinuteGoal = 40
        XCTAssertEqual(DailyAchievement.health(cards(Dashboard(activity: timed))), [.move])
    }

    func testCelebrationRejectsIncompletePendingAndFailedHealthReadingsWithoutLosingZero() {
        let steps = QueryResult<MetricValue>.value(.quantity(9000, .steps))
        let report = RecoveryReport(newestFirst: [NightReading(seconds: 28800)])
        let activity = ActivityReadings(calories: 600, calorieGoal: 500)
        let dashboard = Dashboard(recovery: report, activity: activity)
        let blocked: Set<String> = [HealthMetric.sleep.id, HKObjectType.activitySummaryType().identifier,
                                    HKQuantityTypeIdentifier.stepCount.rawValue, HKQuantityTypeIdentifier.timeInDaylight.rawValue]
        let pending = cards(dashboard, steps: steps, daylight: .value(.quantity(50, .minutes)), pending: blocked)
        XCTAssertTrue(DailyAchievement.health(pending).isEmpty)
        XCTAssertTrue(DailyAchievement.health(cards(dashboard, steps: steps, access: .needsRequest)).isEmpty)
        XCTAssertTrue(DailyAchievement.health(cards(nil, steps: steps)).isEmpty)
        var failed = dashboard
        failed.failedRecovery.insert(HealthMetric.sleep.id)
        failed.activity.summaryFailed = true
        let view = cards(failed, steps: .value(.quantity(0, .steps)), daylight: .failed)
        XCTAssertEqual(view.habits.steps.value, 0)
        XCTAssertNil(view.habits.daylight.value)
        XCTAssertTrue(DailyAchievement.health(view).isEmpty)
    }

    func testCelebrationOngoingSleepAndAlmostAchievedValuesStaySilent() {
        let report = RecoveryReport(newestFirst: [NightReading(seconds: 28800, isOngoing: true)])
        let view = cards(Dashboard(recovery: report), steps: .value(.quantity(7999.9, .steps)),
                         daylight: .value(.quantity(29.99, .minutes)))
        XCTAssertTrue(DailyAchievement.health(view).isEmpty)
    }

    @MainActor
    func testCelebrationPhoneDrinkUndoAndReachingAgainSurviveRestart() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let log = connectedLog(defaults, celebrations: state)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(499, at: now) })
        XCTAssertTrue(state.badge.isEmpty)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(10, at: now) })
        XCTAssertEqual(state.badge, [.water])
        XCTAssertEqual(state.feedback, 1)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
        XCTAssertTrue(state.badge.isEmpty)
        let restored = GoalCelebrations(defaults: defaults)
        restored.active = true
        let reopened = connectedLog(defaults, celebrations: restored)
        XCTAssertTrue(reopened.record(at: now, timeZone: zone) { $0.drink(250, at: now) })
        XCTAssertEqual(reopened.counts?.water(using: goals).value, 749)
        XCTAssertEqual(restored.feedback, 0)
        XCTAssertTrue(restored.badge.isEmpty)
    }

    @MainActor
    func testCelebrationSameDayWatchBackfillReplayAndUndoRespectOccurrenceOrder() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let log = connectedLog(defaults, celebrations: state)
        let event = WatchCheckIn(kind: .water, occurredAt: now.addingTimeInterval(-1200), timeZoneID: "GMT", milliliters: 350)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(150, at: now) })
        XCTAssertEqual(log.receive(event, at: now)?.accepted, true)
        XCTAssertEqual(state.badge, [.water])
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
        XCTAssertEqual(log.receive(event, at: now)?.accepted, true)
        XCTAssertEqual(log.counts?.water(using: goals).value, 350)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(150, at: now) })
        XCTAssertTrue(state.badge.isEmpty)
        XCTAssertEqual(state.feedback, 1)
    }

    @MainActor
    func testCelebrationWatchEventUsesSourceDayAndBackgroundBreathingDoesNotReplay() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let log = connectedLog(defaults, celebrations: state)
        let old = WatchCheckIn(kind: .water, occurredAt: now, timeZoneID: "America/Los_Angeles", milliliters: 500)
        XCTAssertEqual(log.receive(old, at: now)?.accepted, true)
        XCTAssertEqual(log.counts?.cups, 0)
        XCTAssertTrue(state.badge.isEmpty)
        state.active = false
        let breath = WatchCheckIn(kind: .breathing, occurredAt: now, timeZoneID: "GMT", activeSeconds: 60)
        XCTAssertEqual(log.receive(breath, at: now)?.accepted, true)
        state.active = true
        XCTAssertEqual(log.receive(breath, at: now)?.accepted, true)
        XCTAssertEqual(log.counts?.breaths, 1)
        XCTAssertEqual(state.feedback, 0)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
        XCTAssertEqual(state.badge, [.water])
    }

    @MainActor
    func testCelebrationPreferenceDefaultsOnPersistsAndDoesNotCatchUp() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        XCTAssertTrue(state.enabled)
        state.active = true
        let log = connectedLog(defaults, celebrations: state)
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.finishBreathing() })
        XCTAssertEqual(state.badge, [.breathing])
        state.enabled = false
        XCTAssertTrue(state.badge.isEmpty)
        let report = cards(Dashboard(), steps: .value(.quantity(8000, .steps)))
        state.report(report, at: now, timeZone: zone)
        let restored = GoalCelebrations(defaults: defaults)
        XCTAssertFalse(restored.enabled)
        restored.active = true
        restored.enabled = true
        restored.report(report, at: now, timeZone: zone)
        XCTAssertEqual(restored.feedback, 0)
        XCTAssertTrue(restored.badge.isEmpty)
    }

    @MainActor
    func testCelebrationLocalMidnightResetsEachGoalWithoutErasingYesterday() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let before = now.addingTimeInterval(-1801)
        let midnight = now.addingTimeInterval(-1800)
        for instant in [before, midnight, before] {
            let key = CheckIns.dayKey(at: instant, timeZone: zone)
            state.committed(day: key, before: CheckIns(), after: CheckIns(cups: 2), goals: goals, at: instant, timeZone: zone)
        }
        XCTAssertEqual(state.feedback, 2)
        XCTAssertTrue(state.badge.isEmpty)
    }

    @MainActor
    func testCelebrationUnreadableLogAndRejectedWatchEventsNeverCommit() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        defaults.set(Data([0xff]), forKey: day + ".records")
        let log = connectedLog(defaults, celebrations: state)
        var event = WatchCheckIn(kind: .water, occurredAt: now, timeZoneID: "GMT", milliliters: 500)
        XCTAssertFalse(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
        XCTAssertNil(log.receive(event, at: now))
        XCTAssertNil(log.counts)
        defaults.removeObject(forKey: day + ".records")
        event.milliliters = 501
        XCTAssertEqual(log.receive(event, at: now)?.accepted, false)
        XCTAssertEqual(state.feedback, 0)
        event.milliliters = 500
        XCTAssertEqual(log.receive(event, at: now)?.accepted, true)
        XCTAssertEqual(state.badge, [.water])
    }

    @MainActor
    func testCelebrationMalformedDedupeStoreDoesNotOverwriteOrBlockAccounting() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let log = connectedLog(defaults, celebrations: state)
        defaults.set(42, forKey: day + ".celebrated")
        XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
        XCTAssertEqual(log.counts?.water(using: goals).value, 500)
        XCTAssertEqual(defaults.integer(forKey: day + ".celebrated"), 42)
        XCTAssertEqual(state.feedback, 0)
    }

    @MainActor
    func testCelebrationGroupsReportsAndIgnoresStaleDaysAndTimeZones() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = GoalCelebrations(defaults: defaults)
        state.active = true
        let report = cards(Dashboard(), steps: .value(.quantity(8000, .steps)), daylight: .value(.quantity(35, .minutes)))
        state.report(report, at: now.addingTimeInterval(86400), timeZone: zone)
        state.report(report, at: now, timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: 3600)))
        XCTAssertTrue(state.badge.isEmpty)
        state.report(report, at: now, timeZone: zone)
        state.committed(day: day, before: CheckIns(), after: CheckIns(breaths: 1), goals: goals, at: now, timeZone: zone)
        XCTAssertEqual(state.badge, [.steps, .daylight, .breathing])
        XCTAssertEqual(state.feedback, 1)
        state.active = false
        XCTAssertTrue(state.badge.isEmpty)
        state.active = true
        state.report(report, at: now, timeZone: zone)
        XCTAssertEqual(state.feedback, 1)
    }
}
