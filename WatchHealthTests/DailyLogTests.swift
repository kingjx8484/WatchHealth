import Foundation
import SwiftUI
import XCTest
@testable import WatchHealth

final class DailyLogTests: XCTestCase {
    func testWaterPresetsUseThreeColumnsThenTwoAtExtraLargeType() {
        let normal: [DynamicTypeSize] = [.xSmall, .small, .medium, .large]
        let enlarged: [DynamicTypeSize] = [.xLarge, .xxLarge, .xxxLarge]
        for size in normal {
            XCTAssertEqual(DashboardLayout(typeSize: size).waterColumnCount, 3)
        }
        for size in enlarged {
            XCTAssertEqual(DashboardLayout(typeSize: size).waterColumnCount, 2)
        }
    }

    func testWaterPresetsAndHabitRingsUseOneColumnAtEveryAccessibilitySize() {
        let sizes: [DynamicTypeSize] = [.accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5]
        for size in sizes {
            let layout = DashboardLayout(typeSize: size)
            XCTAssertEqual(layout.waterColumnCount, 1)
            XCTAssertEqual(layout.metricColumns.count, 1)
        }
    }

    func testLocalCaptionsAndIndependentCountersFromEmptyThroughUndo() {
        var counts = CheckIns()
        XCTAssertEqual(counts.waterCaption, "今日喝水 · 0 杯")
        XCTAssertEqual(counts.breathingCaption, "慢呼吸 · 今天 0 次")
        counts.drink()
        counts.finishBreathing()
        XCTAssertEqual(counts.waterCaption, "今日喝水 · 1 杯")
        XCTAssertEqual(counts.breathingCaption, "慢呼吸 · 今天 1 次")
        counts.undoDrink()
        counts.undoDrink()
        XCTAssertEqual(counts.water().value, 0)
        XCTAssertEqual(counts.breaths, 1)
    }

    func testQuickWaterAmountTracksCupSizeAndDisablesUndoAtZero() {
        var goals = DailyGoals()
        goals[.cup] = 125
        goals[.water] = 900
        var counts = CheckIns(breaths: 2)
        XCTAssertFalse(counts.canUndoDrink)
        XCTAssertEqual(counts.waterLabels(using: goals).amount, "0 / 900 毫升")
        XCTAssertEqual(counts.waterLabels(using: goals).add, "+ 125 毫升")
        counts.drink(goals[.cup])
        counts.drink(goals[.cup])
        XCTAssertTrue(counts.canUndoDrink)
        XCTAssertEqual(counts.waterCaption, "今日喝水 · 2 杯")
        XCTAssertEqual(counts.waterLabels(using: goals).amount, "250 / 900 毫升")
        goals[.cup] = 300
        XCTAssertEqual(counts.waterLabels(using: goals).amount, "250 / 900 毫升")
        XCTAssertEqual(counts.waterLabels(using: goals).add, "+ 300 毫升")
        counts.undoDrink()
        counts.undoDrink()
        XCTAssertFalse(counts.canUndoDrink)
        XCTAssertEqual(counts.breathingCaption, "慢呼吸 · 今天 2 次")
    }

    func testQuickBreathingCountChangesOnceOnlyAfterFullActiveMinute() {
        XCTAssertEqual(BreathingCycle.instruction, "练满 1 分钟记 1 次")
        XCTAssertEqual(BreathingCycle.startTitle, "开始 1 分钟")
        var counts = CheckIns(cups: 2)
        var session = BreathingSession()
        session.setActive(true, at: 0)
        session.setActive(false, at: 30)
        session.setActive(true, at: 90)
        XCTAssertFalse(session.complete(at: 119.9))
        XCTAssertEqual(counts.breathingCaption, "慢呼吸 · 今天 0 次")
        for uptime in [120.0, 121.0] {
            if session.complete(at: uptime) { counts.finishBreathing() }
        }
        XCTAssertEqual(counts.breathingCaption, "慢呼吸 · 今天 1 次")
        XCTAssertEqual(counts.cups, 2)
    }

    @MainActor
    func testFirstUndoAfterNewYearDoesNotRemoveLastNightsCup() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midnight = Date(timeIntervalSince1970: 1_735_689_600)
        let before = midnight.addingTimeInterval(-1)
        let log = DailyLog(defaults: defaults, now: before, timeZone: zone)
        log.record(at: before, timeZone: zone) { $0.drink() }
        XCTAssertTrue(log.isCurrent(at: before, timeZone: zone))
        XCTAssertFalse(log.isCurrent(at: midnight, timeZone: zone))
        log.record(at: midnight, timeZone: zone) { $0.undoDrink() }
        XCTAssertTrue(log.isCurrent(at: midnight, timeZone: zone))
        XCTAssertEqual(log.counts, CheckIns())
        log.load(at: before, timeZone: zone)
        XCTAssertEqual(log.counts?.cups, 1)
        XCTAssertEqual(log.counts?.breaths, 0)
        XCTAssertEqual(log.counts?.water().value, 250)
        XCTAssertEqual(CheckIns.dayKey(at: midnight, timeZone: zone), "WatchHealth.daily.2025-1-1")
    }

    @MainActor
    func testCrossMidnightBreathingIsCreditedOnlyOnceOnCompletionDate() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let start = Date(timeIntervalSince1970: 86370)
        let end = start.addingTimeInterval(60)
        let log = DailyLog(defaults: defaults, now: start, timeZone: zone)
        var session = BreathingSession()
        session.setActive(true, at: 10)
        for tick in [69.9, 70.0, 70.1] {
            if session.complete(at: tick) { log.record(at: end, timeZone: zone) { $0.finishBreathing() } }
        }
        XCTAssertEqual(log.counts, CheckIns(breaths: 1))
        log.load(at: start, timeZone: zone)
        XCTAssertEqual(log.counts, CheckIns())
        let restored = DailyLog(defaults: defaults, now: end, timeZone: zone)
        XCTAssertEqual(restored.counts, CheckIns(breaths: 1))
    }

    func testBreathingCycleAndInvalidClockStayWithinBounds() {
        for elapsed in [Double.nan, .infinity, -.infinity, -1, 0, 4.99, 5, 10, 59.99, 60, .greatestFiniteMagnitude] {
            let cycle = BreathingCycle(elapsed: elapsed)
            XCTAssertTrue((0...60).contains(cycle.remaining))
            XCTAssertTrue((0.0...1.0).contains(cycle.expansion))
        }
        var session = BreathingSession()
        session.setActive(true, at: 20)
        XCTAssertFalse(session.complete(at: .infinity))
        XCTAssertFalse(session.complete(at: 10))
        session.setActive(false, at: .nan)
        XCTAssertTrue(session.complete(at: 80))
    }

    func testLocalDayKeyAcrossLeapDayAndBothDSTTransitions() throws {
        var calendar = Calendar(identifier: .gregorian)
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        calendar.timeZone = zone
        for (month, day, hours) in [(2, 29, 24), (3, 10, 23), (11, 3, 25)] {
            let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: month, day: day)))
            let next = start.addingTimeInterval(Double(hours * 3600))
            let key = CheckIns.dayKey(at: start, timeZone: zone)
            XCTAssertEqual(key, CheckIns.dayKey(at: next.addingTimeInterval(-1), timeZone: zone))
            XCTAssertNotEqual(key, CheckIns.dayKey(at: next, timeZone: zone))
        }
    }

    @MainActor
    func testChangingLocalDateByTravellingDoesNotOverwriteEitherDay() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let west = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let east = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let instant = Date(timeIntervalSince1970: 3600)
        let log = DailyLog(defaults: defaults, now: instant, timeZone: west)
        log.record(at: instant, timeZone: west) { $0.drink() }
        XCTAssertFalse(log.isCurrent(at: instant, timeZone: east))
        log.record(at: instant, timeZone: east) { $0.finishBreathing() }
        XCTAssertEqual(log.counts, CheckIns(breaths: 1))
        log.load(at: instant, timeZone: west)
        XCTAssertEqual(log.counts?.cups, 1)
        XCTAssertEqual(log.counts?.breaths, 0)
        XCTAssertEqual(log.counts?.water().value, 250)
        log.load(at: instant, timeZone: east)
        XCTAssertEqual(log.counts, CheckIns(breaths: 1))
    }

    func testCounterSaturationAndCompletionAtLastFrame() {
        var full = CheckIns(cups: .max, breaths: .max)
        full.drink()
        full.finishBreathing()
        XCTAssertEqual(full.cups, Int.max)
        XCTAssertEqual(full.breaths, Int.max)
        XCTAssertEqual(full.water().fraction, 1)
        var session = BreathingSession()
        session.setActive(true, at: .nan)
        session.setActive(true, at: 100)
        session.setActive(false, at: 160)
        XCTAssertTrue(session.complete(at: 160))
        XCTAssertFalse(session.complete(at: 161))
        XCTAssertEqual(session.cycle(at: 99).remaining, 0)
    }

    func testWaterUndoAndOverGoal() {
        var counts = CheckIns()
        XCTAssertEqual(CheckIns(cups: -1, breaths: -2), counts)
        counts.undoDrink()
        XCTAssertEqual(counts.water().value, 0)
        counts.drink()
        XCTAssertEqual(counts.water().value, 250)
        XCTAssertEqual(counts.water().fraction, 0.125)
        for _ in 0..<8 { counts.drink() }
        XCTAssertEqual(counts.water().value, 2250)
        XCTAssertEqual(counts.water().fraction, 1)
        counts.undoDrink()
        XCTAssertEqual(counts.water().value, 2000)
        XCTAssertTrue(counts.water().achieved)
        XCTAssertEqual(counts.breaths, 0)
    }

    func testDayKeyUsesLocalMidnight() throws {
        let west = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let midnight = Date(timeIntervalSince1970: 8 * 3600)
        let today = CheckIns.dayKey(at: midnight, timeZone: west)
        XCTAssertNotEqual(today, CheckIns.dayKey(at: midnight.addingTimeInterval(-1), timeZone: west))
        XCTAssertEqual(today, CheckIns.dayKey(at: midnight.addingTimeInterval(86399), timeZone: west))
    }

    @MainActor
    func testPersistenceAcrossRelaunchAndDayChange() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let today = Date(timeIntervalSince1970: 123456)
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: today))
        let log = DailyLog(defaults: defaults, now: today)
        log.record(at: today) { $0.drink() }
        log.record(at: today) { $0.finishBreathing() }
        let restored = DailyLog(defaults: defaults, now: today)
        XCTAssertEqual(restored.counts?.cups, 1)
        XCTAssertEqual(restored.counts?.breaths, 1)
        restored.record(at: tomorrow) { $0.drink() }
        XCTAssertEqual(restored.counts?.cups, 1)
        XCTAssertEqual(restored.counts?.breaths, 0)
        restored.record(at: tomorrow) { $0.undoDrink() }
        log.load(at: tomorrow)
        XCTAssertEqual(log.counts, CheckIns())
        log.load(at: today)
        XCTAssertEqual(log.counts?.breaths, 1)
        XCTAssertEqual(log.counts?.cups, 1)
    }

    func testBreathTimingAndExpansion() {
        XCTAssertTrue(BreathingCycle(elapsed: 0).inhaling)
        XCTAssertEqual(BreathingCycle(elapsed: 0).remaining, 60)
        XCTAssertEqual(BreathingCycle(elapsed: 2.5).expansion, 0.5, accuracy: 0.0001)
        XCTAssertFalse(BreathingCycle(elapsed: 5).inhaling)
        XCTAssertEqual(BreathingCycle(elapsed: 5).expansion, 1, accuracy: 0.0001)
        XCTAssertTrue(BreathingCycle(elapsed: 10).inhaling)
        XCTAssertEqual(BreathingCycle(elapsed: 10).expansion, 0, accuracy: 0.0001)
        XCTAssertEqual(BreathingCycle(elapsed: 59.99).remaining, 1)
        XCTAssertEqual(BreathingCycle(elapsed: 60).remaining, 0)
        XCTAssertEqual(BreathingCycle(elapsed: .nan).remaining, 60)
    }

    func testOnlyOneCompletionAfterOneActiveMinute() {
        var session = BreathingSession()
        session.setActive(true, at: 100)
        session.setActive(true, at: 110)
        XCTAssertFalse(session.complete(at: 119))
        session.setActive(false, at: 120)
        XCTAssertEqual(session.cycle(at: 300).remaining, 40)
        XCTAssertFalse(session.complete(at: 300))
        session.setActive(true, at: 300)
        XCTAssertFalse(session.complete(at: 339.99))
        XCTAssertTrue(session.complete(at: 340))
        XCTAssertTrue(session.finished)
        XCTAssertFalse(session.complete(at: 341))
    }

    func testLeavingJustBeforeTheEndDoesNotCompleteDuringDismissal() {
        var session = BreathingSession()
        session.setActive(true, at: 0)
        session.setActive(false, at: 59.9)
        XCTAssertFalse(session.complete(at: 60.2))
        XCTAssertFalse(session.finished)
    }
}
