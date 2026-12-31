import Foundation
import UserNotifications
import XCTest
@testable import WatchHealth

@MainActor
private final class TestWaterReminderCenter: WaterReminderCenter {
    enum Failure: Error { case unavailable }

    var status: UNAuthorizationStatus = .authorized
    var answer: UNAuthorizationStatus = .authorized
    var requests = 0
    var pending: Set<String> = ["other.reminder"]
    var nextSnapshot: Set<String>?
    var additions = 0
    var failNext = false
    var permissionFails = false
    var onFirstAdd: (@MainActor () -> Void)?

    func authorization() async -> UNAuthorizationStatus { status }

    func requestPermission() async throws {
        requests += 1
        if permissionFails { throw Failure.unavailable }
        status = answer
    }

    func pendingIDs() async -> Set<String> {
        defer { nextSnapshot = nil }
        return nextSnapshot ?? pending
    }

    func remove(_ identifiers: [String]) { pending.subtract(identifiers) }

    func add(_ slot: WaterReminderPlan.Slot) async throws {
        additions += 1
        if additions == 1 { onFirstAdd?() }
        if failNext {
            failNext = false
            throw Failure.unavailable
        }
        pending.insert(slot.identifier)
    }
}

final class WaterReminderTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private func hour(_ value: Int) -> Date { Date(timeIntervalSince1970: Double(value * 3600)) }

    private func slots(at now: Date, interval: Int) -> [WaterReminderPlan.Slot] {
        WaterReminderPlan.slots(at: now, calendar: calendar, interval: interval) { _ in GoalProgress(0, goal: 500) }
    }

    func testWaterReminderWindowUsesOnlyFutureDaytimeHours() {
        let justBefore = hour(9).addingTimeInterval(-1)
        XCTAssertEqual(slots(at: justBefore, interval: 1).first?.date, hour(9))
        XCTAssertEqual(slots(at: hour(9), interval: 1).first?.date, hour(10))
        XCTAssertEqual(slots(at: hour(17).addingTimeInterval(-1), interval: 1).first?.date, hour(17))
        XCTAssertEqual(slots(at: hour(17), interval: 1).first?.date, hour(33))
        XCTAssertEqual(slots(at: hour(23), interval: 3).first?.date, hour(33))
        XCTAssertTrue(slots(at: hour(0), interval: 0).isEmpty)
        XCTAssertTrue(slots(at: hour(0), interval: 4).isEmpty)
    }

    func testWaterReminderIntervalsUseStableUniqueLocalSlotsWithinSevenDays() {
        for (interval, hours) in [(1, Array(9...17)), (2, [9, 11, 13, 15, 17]), (3, [9, 12, 15])] {
            let planned = slots(at: hour(0), interval: interval)
            XCTAssertEqual(planned.count, hours.count * 7)
            XCTAssertLessThanOrEqual(planned.count, 63)
            XCTAssertEqual(Set(planned.map(\.identifier)).count, planned.count)
            XCTAssertEqual(planned.prefix(hours.count).compactMap { $0.components.hour }, hours)
            XCTAssertTrue(planned.allSatisfy { $0.components.minute == 0 && $0.components.second == 0 && $0.components.timeZone == nil })
            XCTAssertEqual(planned.map(\.date), planned.map(\.date).sorted())
            XCTAssertEqual(planned, slots(at: hour(8), interval: interval))
        }
    }

    func testWaterReminderSkipsUnreadableAndAchievedDaysButKeepsRealZero() {
        let readings: [GoalProgress?] = [nil, GoalProgress(nil, goal: 500), GoalProgress(0, goal: 0),
                                         GoalProgress(500, goal: 500), GoalProgress(600, goal: 500),
                                         GoalProgress(0, goal: 500), GoalProgress(499, goal: 500)]
        let planned = WaterReminderPlan.slots(at: hour(0), calendar: calendar, interval: 3) { day in
            readings[Int(day.timeIntervalSince1970 / 86400)]
        }
        XCTAssertEqual(planned.map(\.date), [129, 132, 135, 153, 156, 159].map { hour($0) })
    }

    func testWaterReminderAchievementDoesNotCarryAcrossNewYearOrClockChanges() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day, hours) in [(3, 9, 23), (11, 2, 25), (12, 31, 24)] {
            let now = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day, hour: 9)))
            let planned = WaterReminderPlan.slots(at: now, calendar: local, interval: 2) { date in
                GoalProgress(local.isDate(now, inSameDayAs: date) ? 500 : 0, goal: 500)
            }
            let first = try XCTUnwrap(planned.first)
            XCTAssertEqual(first.date.timeIntervalSince(now), Double(hours * 3600))
            XCTAssertEqual(first.components.hour, 9)
            XCTAssertEqual(first.components.year, month == 12 ? 2025 : 2024)
            XCTAssertEqual(planned.count, 30)
        }
    }

    func testWaterReminderWithdrawalCoversEveryIntervalAcrossLocalDayBoundary() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 14 * 3600))
        let now = hour(11)
        let starts = WaterReminderPlan.dayStarts(at: now, calendar: local)
        XCTAssertEqual(starts, [10, 34, 58, 82, 106, 130, 154].map { hour($0) })
        let identifiers = Set(starts.flatMap { WaterReminderPlan.identifiers(on: $0, calendar: local) })
        XCTAssertEqual(identifiers.count, 63)
        for interval in [1, 2, 3] {
            let planned = WaterReminderPlan.slots(at: now, calendar: local, interval: interval) { _ in GoalProgress(0, goal: 500) }
            XCTAssertEqual(planned.first?.date, hour(19))
            XCTAssertTrue(Set(planned.map(\.identifier)).isSubset(of: identifiers))
        }
        XCTAssertFalse(identifiers.contains(WaterReminderPlan.identifier(day: now, hour: 9, calendar: calendar)))
        XCTAssertTrue(WaterReminderPlan.dayStarts(at: Date(timeIntervalSince1970: .nan), calendar: local).isEmpty)
    }

    @MainActor
    private func withReminders(_ check: @MainActor (WaterReminders, TestWaterReminderCenter, DailyLog, GoalPreferences,
                                                   UserDefaults) async throws -> Void) async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let now = hour(11)
        let local = calendar
        let log = DailyLog(defaults: defaults, now: now, timeZone: local.timeZone)
        let goals = GoalPreferences(defaults: defaults)
        goals[.water] = 500
        let center = TestWaterReminderCenter()
        let reminders = WaterReminders(log: log, goals: goals, defaults: defaults, center: center, clock: { (now, local) })
        log.onUnavailable = { [weak reminders] in reminders?.refresh() }
        log.onCommit = { [weak reminders] _, before, after in
            if before.cups != after.cups { reminders?.refresh() }
        }
        try await check(reminders, center, log, goals, defaults)
    }

    @MainActor
    func testWaterReminderPromptFailureRequiresNewExplicitActionEvenAfterRestart() async throws {
        try await withReminders { reminders, center, log, goals, defaults in
            center.status = .notDetermined
            center.permissionFails = true
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertTrue(reminders.failed)
            XCTAssertEqual(reminders.authorization, .notDetermined)
            let now = hour(11)
            let local = calendar
            let restored = WaterReminders(log: log, goals: goals, defaults: defaults, center: center, clock: { (now, local) })
            center.permissionFails = false
            restored.refresh()
            await restored.update?.value
            XCTAssertEqual(center.requests, 1)
            XCTAssertEqual(center.pending, ["other.reminder"])
            restored.setEnabled(false)
            restored.setEnabled(true)
            await restored.update?.value
            XCTAssertEqual(center.requests, 2)
            XCTAssertEqual(restored.authorization, .authorized)
            XCTAssertEqual(center.pending.count, 34)
        }
    }

    @MainActor
    func testWaterReminderSwitchOffWithdrawsBeforeAwaitAndRapidReenableRepairsStaleList() async throws {
        try await withReminders { reminders, center, _, _, _ in
            reminders.setEnabled(true)
            await reminders.update?.value
            let original = center.pending
            center.nextSnapshot = original
            reminders.setEnabled(false)
            XCTAssertEqual(center.pending, ["other.reminder"])
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertEqual(center.pending, original)
            XCTAssertEqual(center.additions, 66)
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(center.additions, 66)
            XCTAssertEqual(center.requests, 0)
        }
    }

    @MainActor
    func testWaterReminderImmediateUndoRestoresOnlyTodayDespiteStalePendingIDs() async throws {
        try await withReminders { reminders, center, log, _, _ in
            let now = hour(11)
            let zone = calendar.timeZone
            reminders.setEnabled(true)
            await reminders.update?.value
            let original = center.pending
            center.nextSnapshot = original
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
            XCTAssertEqual(center.pending.count, 31)
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
            await reminders.update?.value
            XCTAssertEqual(center.pending, original)
            XCTAssertEqual(center.additions, 36)
            XCTAssertEqual(reminders.today?.value, 0)
        }
    }

    @MainActor
    func testWaterReminderWatchReadFailurePausesOnlyAffectedDayWithoutCommitting() async throws {
        try await withReminders { reminders, center, log, _, defaults in
            let now = hour(11)
            let zone = calendar.timeZone
            reminders.setEnabled(true)
            await reminders.update?.value
            var commits = 0
            log.onCommit = { _, _, _ in commits += 1 }
            for occurredAt in [hour(-12), hour(10)] {
                let key = CheckIns.dayKey(at: occurredAt, timeZone: zone) + ".records"
                defaults.set(Data([255]), forKey: key)
                let event = WatchCheckIn(kind: .water, occurredAt: occurredAt, timeZoneID: "GMT", milliliters: 500)
                XCTAssertNil(log.receive(event, at: now))
                XCTAssertEqual(center.pending.count, occurredAt < hour(0) ? 34 : 31)
                await reminders.update?.value
                XCTAssertEqual(center.pending.count, occurredAt < hour(0) ? 34 : 31)
            }
            XCTAssertEqual(commits, 0)
            XCTAssertNil(reminders.today)
            XCTAssertFalse(reminders.shouldPresent(WaterReminderPlan.identifier(day: now, hour: 11, calendar: calendar)))
            XCTAssertTrue(center.pending.contains("other.reminder"))
        }
    }

    @MainActor
    func testWaterReminderChangingIntervalDuringAddDropsSupersededRequest() async throws {
        try await withReminders { reminders, center, _, _, _ in
            center.onFirstAdd = { [weak reminders] in reminders?.setInterval(3) }
            reminders.setEnabled(true)
            await reminders.update?.value
            let expected = Set(slots(at: hour(11), interval: 3).map(\.identifier))
            XCTAssertEqual(center.pending, expected.union(["other.reminder"]))
            XCTAssertEqual(center.additions, 21)
            XCTAssertEqual(reminders.interval, 3)
            XCTAssertFalse(reminders.shouldPresent(WaterReminderPlan.identifier(day: hour(11), hour: 11, calendar: calendar)))
        }
    }

    @MainActor
    func testWaterReminderAsksOnlyOnExplicitEnableAndRecoversAfterSettingsChange() async throws {
        try await withReminders { reminders, center, _, _, _ in
            center.status = .notDetermined
            center.answer = .denied
            reminders.refresh()
            await reminders.update?.value
            XCTAssertFalse(reminders.enabled)
            XCTAssertEqual(center.requests, 0)
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertEqual(reminders.authorization, .denied)
            XCTAssertEqual(center.requests, 1)
            XCTAssertFalse(reminders.shouldPresent(WaterReminderPlan.identifier(day: hour(11), hour: 11, calendar: calendar)))
            reminders.setEnabled(false)
            reminders.setEnabled(true)
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(center.requests, 1)
            XCTAssertEqual(center.pending, ["other.reminder"])
            center.status = .authorized
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 34)
            XCTAssertEqual(center.requests, 1)
            center.status = .denied
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(center.pending, ["other.reminder"])
        }
    }

    @MainActor
    func testWaterReminderReschedulesOnlyChangedSlotsAndPersistsPreferences() async throws {
        try await withReminders { reminders, center, log, goals, defaults in
            center.status = .notDetermined
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertEqual(center.requests, 1)
            XCTAssertEqual(center.additions, 33)
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(center.additions, 33)
            reminders.setInterval(3)
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 21)
            XCTAssertEqual(center.additions, 40)
            reminders.setInterval(0)
            let restored = WaterReminders(log: log, goals: goals, defaults: defaults, center: center)
            XCTAssertTrue(restored.enabled)
            XCTAssertEqual(restored.interval, 3)
            reminders.setEnabled(false)
            await reminders.update?.value
            XCTAssertEqual(center.pending, ["other.reminder"])
            XCTAssertFalse(WaterReminders(log: log, goals: goals, defaults: defaults, center: center).enabled)
        }
    }

    @MainActor
    private func connectCelebrations(to log: DailyLog, goals: GoalPreferences, reminders: WaterReminders,
                                     defaults: UserDefaults) -> GoalCelebrations {
        let now = hour(11)
        let zone = calendar.timeZone
        let celebrations = GoalCelebrations(defaults: defaults)
        celebrations.active = true
        let refresh: @MainActor () -> Void = { [weak reminders] in
            guard let reminders else { return }
            celebrations.reconcileWater(reminders.today)
            reminders.refresh()
        }
        log.onUnavailable = refresh
        log.onCommit = { day, before, after in
            celebrations.committed(day: day, before: before, after: after, goals: goals.values, at: now, timeZone: zone)
            if before.cups != after.cups { refresh() }
        }
        return celebrations
    }

    @MainActor
    func testWaterGoalIncreaseRestoresRemindersWithoutKeepingOrReplayingCelebration() async throws {
        try await withReminders { reminders, center, log, goals, defaults in
            let now = hour(11)
            let zone = calendar.timeZone
            let celebrations = connectCelebrations(to: log, goals: goals, reminders: reminders, defaults: defaults)
            reminders.setEnabled(true)
            await reminders.update?.value
            let original = center.pending
            let watch = WatchCheckIn(kind: .water, occurredAt: hour(10), timeZoneID: "GMT", milliliters: 500)
            XCTAssertEqual(log.receive(watch, at: now)?.accepted, true)
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.finishBreathing() })
            XCTAssertEqual(celebrations.badge, [.water, .breathing])
            XCTAssertEqual(center.pending.count, 31)
            goals[.water] = 600
            celebrations.reconcileWater(reminders.today)
            reminders.refresh()
            XCTAssertEqual(celebrations.badge, [.breathing])
            await reminders.update?.value
            XCTAssertEqual(center.pending, original)
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
            XCTAssertEqual(log.receive(watch, at: now)?.accepted, true)
            XCTAssertEqual(reminders.today?.value, 0)
            celebrations.dismiss()
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(600, at: now) })
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 31)
            XCTAssertTrue(celebrations.badge.isEmpty)
            XCTAssertEqual(celebrations.feedback, 1)
        }
    }

    @MainActor
    func testWaterBadgeRecheckPreservesAchievementButClearsUnreadableProgress() async throws {
        try await withReminders { reminders, _, log, goals, defaults in
            let now = hour(11)
            let zone = calendar.timeZone
            let key = CheckIns.dayKey(at: now, timeZone: zone)
            let celebrations = connectCelebrations(to: log, goals: goals, reminders: reminders, defaults: defaults)
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
            XCTAssertEqual(celebrations.badge, [.water])
            defaults.set(Data([255]), forKey: key + ".records")
            log.load(at: now, timeZone: zone)
            XCTAssertNil(reminders.today)
            XCTAssertTrue(celebrations.badge.isEmpty)
            XCTAssertEqual(defaults.stringArray(forKey: key + ".celebrated"), ["water"])
        }
    }

    @MainActor
    func testWaterTwoUndosResumeRemindersOnlyAfterFallingBelowGoal() async throws {
        try await withReminders { reminders, center, log, goals, defaults in
            let now = hour(11)
            let zone = calendar.timeZone
            let current = WaterReminderPlan.identifier(day: now, hour: 11, calendar: calendar)
            let celebrations = connectCelebrations(to: log, goals: goals, reminders: reminders, defaults: defaults)
            reminders.setEnabled(true)
            await reminders.update?.value
            let original = center.pending
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(100, at: now) })
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
            XCTAssertEqual(reminders.today?.value, 500)
            XCTAssertEqual(celebrations.badge, [.water])
            XCTAssertFalse(reminders.shouldPresent(current))
            XCTAssertEqual(center.pending.count, 31)
            center.nextSnapshot = original
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
            XCTAssertEqual(reminders.today?.value, 0)
            XCTAssertTrue(celebrations.badge.isEmpty)
            XCTAssertTrue(reminders.shouldPresent(current))
            await reminders.update?.value
            XCTAssertEqual(center.pending, original)
            XCTAssertEqual(celebrations.feedback, 1)
        }
    }

    @MainActor
    func testWaterLoweringGoalDoesNotConsumeFirstRealCrossingWhenRemindersAreOff() async throws {
        try await withReminders { reminders, center, log, goals, defaults in
            let now = hour(11)
            let zone = calendar.timeZone
            let celebrations = connectCelebrations(to: log, goals: goals, reminders: reminders, defaults: defaults)
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(400, at: now) })
            goals[.water] = 400
            celebrations.reconcileWater(reminders.today)
            reminders.refresh()
            XCTAssertEqual(reminders.today?.achieved, true)
            XCTAssertEqual(celebrations.feedback, 0)
            XCTAssertTrue(celebrations.badge.isEmpty)
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(400, at: now) })
            XCTAssertEqual(celebrations.feedback, 1)
            XCTAssertEqual(celebrations.badge, [.water])
            XCTAssertNil(reminders.update)
            XCTAssertEqual(center.requests, 0)
            XCTAssertEqual(center.pending, ["other.reminder"])
        }
    }

    @MainActor
    func testWaterUnreadablePreviousDayDoesNotWithdrawTodaysBadgeOrRestoreItsSlots() async throws {
        try await withReminders { reminders, center, log, goals, defaults in
            let now = hour(11)
            let zone = calendar.timeZone
            let celebrations = connectCelebrations(to: log, goals: goals, reminders: reminders, defaults: defaults)
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
            let paused = center.pending
            let previous = hour(-12)
            defaults.set(Data([255]), forKey: CheckIns.dayKey(at: previous, timeZone: zone) + ".records")
            let watch = WatchCheckIn(kind: .water, occurredAt: previous, timeZoneID: "GMT", milliliters: 250)
            XCTAssertNil(log.receive(watch, at: now))
            XCTAssertEqual(celebrations.badge, [.water])
            XCTAssertEqual(celebrations.feedback, 1)
            XCTAssertEqual(reminders.today?.value, 500)
            await reminders.update?.value
            XCTAssertEqual(center.pending, paused)
            XCTAssertEqual(center.pending.count, 31)
        }
    }

    @MainActor
    func testWaterReminderPhoneGoalUndoAndGoalEditAffectOnlyRemainingSlots() async throws {
        try await withReminders { reminders, center, log, goals, _ in
            let now = hour(11)
            let zone = calendar.timeZone
            let current = WaterReminderPlan.identifier(day: now, hour: 11, calendar: calendar)
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertTrue(reminders.shouldPresent(current))
            XCTAssertFalse(reminders.shouldPresent(WaterReminderPlan.identifier(day: hour(-13), hour: 11, calendar: calendar)))
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
            XCTAssertFalse(reminders.shouldPresent(current))
            XCTAssertEqual(center.pending.count, 31)
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 31)
            XCTAssertTrue(center.pending.contains(WaterReminderPlan.identifier(day: hour(33), hour: 9, calendar: calendar)))
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 34)
            XCTAssertFalse(center.pending.contains(current))
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(400, at: now) })
            goals[.water] = 400
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 31)
            goals[.water] = 600
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 34)
        }
    }

    @MainActor
    func testWaterReminderWatchReplayAfterUndoAndPreviousDayCannotPauseToday() async throws {
        try await withReminders { reminders, center, log, _, _ in
            let now = hour(11)
            let old = WatchCheckIn(kind: .water, occurredAt: hour(-12), timeZoneID: "GMT", milliliters: 500)
            let event = WatchCheckIn(kind: .water, occurredAt: hour(10), timeZoneID: "GMT", milliliters: 500)
            reminders.setEnabled(true)
            XCTAssertEqual(log.receive(old, at: now)?.accepted, true)
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 34)
            XCTAssertEqual(log.receive(event, at: now)?.accepted, true)
            XCTAssertEqual(center.pending.count, 31)
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 31)
            XCTAssertTrue(log.record(at: now, timeZone: calendar.timeZone) { $0.undoDrink() })
            XCTAssertEqual(log.receive(event, at: now)?.accepted, true)
            await reminders.update?.value
            XCTAssertEqual(center.pending.count, 34)
            XCTAssertEqual(reminders.today?.value, 0)
        }
    }

    @MainActor
    func testWaterReminderCorruptLogSuppressesTodayUntilReadable() async throws {
        try await withReminders { reminders, center, log, _, defaults in
            let now = hour(11)
            let zone = calendar.timeZone
            let key = CheckIns.dayKey(at: now, timeZone: zone) + ".records"
            defaults.set(Data([255]), forKey: key)
            log.load(at: now, timeZone: zone)
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertNil(reminders.today)
            XCTAssertEqual(center.pending.count, 31)
            defaults.removeObject(forKey: key)
            log.load(at: now, timeZone: zone)
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(reminders.today?.value, 0)
            XCTAssertEqual(center.pending.count, 34)
        }
    }

    @MainActor
    func testWaterReminderDisableDuringAddRemovesLateRequestWithoutTouchingOthers() async throws {
        try await withReminders { reminders, center, _, _, _ in
            center.onFirstAdd = { [weak reminders] in reminders?.setEnabled(false) }
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertEqual(center.additions, 1)
            XCTAssertEqual(center.pending, ["other.reminder"])
            XCTAssertFalse(reminders.enabled)
        }
    }

    @MainActor
    func testWaterReminderLateAddAfterDisableIsRemovedEvenWhenPendingListOmitsIt() async throws {
        try await withReminders { reminders, center, _, _, _ in
            center.onFirstAdd = { [weak reminders, weak center] in
                reminders?.setEnabled(false)
                center?.nextSnapshot = ["other.reminder"]
            }
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertEqual(center.additions, 1)
            XCTAssertEqual(center.pending, ["other.reminder"])
            XCTAssertFalse(reminders.enabled)
        }
    }

    @MainActor
    func testWaterReminderLateAddWithStaleListReplansOnlyTheNewInterval() async throws {
        try await withReminders { reminders, center, _, _, _ in
            center.onFirstAdd = { [weak reminders, weak center] in
                reminders?.setInterval(3)
                center?.nextSnapshot = ["other.reminder"]
            }
            reminders.setEnabled(true)
            await reminders.update?.value
            let expected = Set(slots(at: hour(11), interval: 3).map(\.identifier))
            XCTAssertEqual(center.pending, expected.union(["other.reminder"]))
            XCTAssertEqual(center.additions, expected.count + 1)
            XCTAssertEqual(center.requests, 0)
        }
    }

    @MainActor
    func testWaterReminderSharedSlotIsReaddedWhenStaleListStillContainsWithdrawnAdd() async throws {
        try await withReminders { reminders, center, _, _, _ in
            let shared = WaterReminderPlan.identifier(day: hour(11), hour: 13, calendar: calendar)
            center.onFirstAdd = { [weak reminders, weak center] in
                reminders?.setInterval(1)
                center?.nextSnapshot = ["other.reminder", shared]
            }
            reminders.setEnabled(true)
            await reminders.update?.value
            let expected = Set(slots(at: hour(11), interval: 1).map(\.identifier))
            XCTAssertEqual(expected.count, 60)
            XCTAssertTrue(center.pending.contains(shared))
            XCTAssertEqual(center.pending, expected.union(["other.reminder"]))
            XCTAssertEqual(center.additions, 61)
            reminders.refresh()
            await reminders.update?.value
            XCTAssertEqual(center.additions, 61)
        }
    }

    @MainActor
    func testWaterReminderGoalReachedDuringAddSuppressesLateSlotUntilUndo() async throws {
        try await withReminders { reminders, center, log, _, _ in
            let now = hour(11)
            let zone = calendar.timeZone
            let today = Set(WaterReminderPlan.identifiers(on: now, calendar: calendar))
            let planned = Set(slots(at: now, interval: 2).map(\.identifier))
            center.onFirstAdd = { [weak center] in
                XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.drink(500, at: now) })
                center?.nextSnapshot = ["other.reminder"]
            }
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertEqual(reminders.today?.achieved, true)
            XCTAssertEqual(center.pending, planned.subtracting(today).union(["other.reminder"]))
            XCTAssertEqual(center.additions, 31)
            XCTAssertTrue(log.record(at: now, timeZone: zone) { $0.undoDrink() })
            await reminders.update?.value
            XCTAssertEqual(reminders.today?.value, 0)
            XCTAssertEqual(center.pending, planned.union(["other.reminder"]))
            XCTAssertEqual(center.additions, 34)
        }
    }

    @MainActor
    func testWaterReminderNextDayReopenExtendsOnlyTheNewSeventhDayAfterGoal() async throws {
        try await withReminders { reminders, center, log, goals, defaults in
            let today = hour(11)
            let tomorrow = hour(32)
            let local = calendar
            center.status = .provisional
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertTrue(log.record(at: today, timeZone: local.timeZone) { $0.drink(500, at: today) })
            await reminders.update?.value
            let retained = center.pending
            XCTAssertEqual(retained.count, 31)
            XCTAssertEqual(center.additions, 33)
            let reopened = WaterReminders(log: log, goals: goals, defaults: defaults, center: center,
                                          clock: { (tomorrow, local) })
            reopened.refresh()
            await reopened.update?.value
            let lastDay = hour(7 * 24)
            let added = Set([9, 11, 13, 15, 17].map { WaterReminderPlan.identifier(day: lastDay, hour: $0, calendar: local) })
            XCTAssertEqual(reopened.today?.value, 0)
            XCTAssertEqual(center.pending, retained.union(added))
            XCTAssertEqual(center.additions, 38)
            XCTAssertEqual(center.requests, 0)
        }
    }

    @MainActor
    func testWaterReminderRetryRepairsOnlyTheFailedRequestWithoutAskingAgain() async throws {
        try await withReminders { reminders, center, _, _, _ in
            center.failNext = true
            reminders.setEnabled(true)
            await reminders.update?.value
            XCTAssertTrue(reminders.failed)
            XCTAssertEqual(center.pending.count, 33)
            reminders.refresh()
            await reminders.update?.value
            XCTAssertFalse(reminders.failed)
            XCTAssertEqual(center.pending.count, 34)
            XCTAssertEqual(center.additions, 34)
            XCTAssertEqual(center.requests, 0)
        }
    }
}
