import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class BedtimeSuggestionTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private let today = Date(timeIntervalSince1970: -86_400)

    private func date(_ minutes: Int) -> Date {
        today.addingTimeInterval(TimeInterval(minutes * 60))
    }

    private func suggestion(_ debt: SleepDebt?, wake: Int = 420) -> BedtimeSuggestion? {
        BedtimeSuggestion(debt: debt, through: today, at: date(720), wakeGoal: WakeGoal(minutes: wake), calendar: calendar)
    }

    func testZeroDebtUsesGoalAndDistinguishesMidnightFromTheEveningBefore() {
        let debt = SleepDebt(newestFirst: [25_200, 27_000, 28_800], goal: SleepGoal())
        XCTAssertEqual(debt?.missingMinutes, 0)
        XCTAssertEqual(suggestion(debt), .estimate(bedtime: date(1440), wake: date(1860)))
        XCTAssertEqual(suggestion(debt, wake: 375), .estimate(bedtime: date(1395), wake: date(1815)))
        XCTAssertEqual(suggestion(debt, wake: 450), .estimate(bedtime: date(1470), wake: date(1890)))
    }

    func testPartialWeekSubtractsOnlyRecordedDeficitsAcrossNewYear() {
        let debt = SleepDebt(newestFirst: [nil, 21_600, 25_200, nil, 23_400, nil, nil, 60], goal: SleepGoal())
        XCTAssertEqual(debt?.recordedNights, 3)
        XCTAssertEqual(debt?.missingMinutes, 90)
        XCTAssertEqual(suggestion(debt), .estimate(bedtime: date(1350), wake: date(1860)))
    }

    func testBedtimeRecomputesWhenSleepGoalChangesAndStopsAtNineHours() {
        let durations: [TimeInterval?] = [25_200, 25_200, 25_200]
        let shorter = SleepDebt(newestFirst: durations, goal: SleepGoal(minutes: 360))
        let longer = SleepDebt(newestFirst: durations, goal: SleepGoal(minutes: 480))
        XCTAssertEqual(suggestion(shorter), .estimate(bedtime: date(1500), wake: date(1860)))
        XCTAssertEqual(longer?.capped, true)
        XCTAssertEqual(suggestion(longer), .estimate(bedtime: date(1320), wake: date(1860)))
    }

    func testBedtimeUsesTheSameSubminuteRoundingAsSleepDebt() {
        for (seconds, expected) in [(29, 1440), (30, 1439), (59, 1439)] {
            let debt = SleepDebt(newestFirst: [25_200 - Double(seconds), 25_200, 25_200], goal: SleepGoal())
            XCTAssertEqual(suggestion(debt), .estimate(bedtime: date(expected), wake: date(1860)))
        }
    }

    func testMissingAndSparseNightsDoNotProduceABedtime() {
        XCTAssertNil(suggestion(nil))
        XCTAssertNil(suggestion(SleepDebt(newestFirst: [nil, 0, .nan, .infinity], goal: SleepGoal())))
        for count in 1...2 {
            let debt = SleepDebt(newestFirst: Array<TimeInterval?>(repeating: 25_200, count: count), goal: SleepGoal())
            XCTAssertEqual(suggestion(debt), .unavailable("近 7 晚至少要有 3 晚睡眠分期，才能估算入睡时间。"))
        }
    }

    func testSeventhNightQualifiesForBothEstimatesButEighthNightDoesNot() throws {
        let within = try XCTUnwrap(SleepDebt(newestFirst: [25_200, nil, 25_200, 0, .nan, nil, 21_600, 3_600],
                                             goal: SleepGoal()))
        let outside = try XCTUnwrap(SleepDebt(newestFirst: [25_200, nil, 25_200, 0, .nan, nil, nil, 21_600],
                                              goal: SleepGoal()))
        let eligible = SleepDebtSummary(debt: within, through: today, today: today, calendar: calendar)
        let sparse = SleepDebtSummary(debt: outside, through: today, today: today, calendar: calendar)
        XCTAssertEqual(within.recordedNights, 3)
        XCTAssertEqual(eligible.estimate, "8 小时")
        XCTAssertEqual(suggestion(within), .estimate(bedtime: date(1380), wake: date(1860)))
        XCTAssertEqual(outside.recordedNights, 2)
        XCTAssertEqual(outside.missingMinutes, 0)
        XCTAssertNil(sparse.estimate)
        XCTAssertEqual(suggestion(outside), .insufficient)
    }

    func testInvalidDatesCannotGenerateAnEstimateOrChangeTheDefaultWakeTime() {
        let debt = SleepDebt(newestFirst: [25_200, 25_200, 25_200], goal: SleepGoal())
        for seconds in [Double.nan, Double.infinity, -Double.infinity] {
            let invalid = Date(timeIntervalSinceReferenceDate: seconds)
            XCTAssertEqual(WakeGoal(pickerDate: invalid).minutes, 420)
            XCTAssertNil(BedtimeSuggestion(debt: debt, through: invalid, at: date(720), wakeGoal: WakeGoal(), calendar: calendar))
            XCTAssertNil(BedtimeSuggestion(debt: debt, through: today, at: invalid, wakeGoal: WakeGoal(), calendar: calendar))
        }
    }

    private func eveningHistory(including extra: [SleepSummary.Segment] = []) -> [SleepSummary] {
        let now = date(1290)
        let nights = (0..<3).map { offset in
            SleepSummary.Segment(stage: .asleepCore, start: date(-1440 * offset), end: date(420 - 1440 * offset))
        }
        return SleepMode.night.windows(for: today, at: now, calendar: calendar).map { window in
            SleepSummary(segments: nights + extra, within: window, asOf: now)
        }
    }

    func testEveningRecordingBlocksOnlyBedtimeNotLastNightOrSevenNightDebt() throws {
        let now = date(1290)
        let ongoing = SleepSummary.Segment(stage: .asleepCore, start: date(1260), end: date(1740))
        let baseline = SleepData(summaries: eveningHistory())
        var data = SleepData(summaries: eveningHistory(including: [ongoing]))
        let window = try XCTUnwrap(data.tonightWindow(through: today, at: now, calendar: calendar))
        XCTAssertEqual(window, DateInterval(start: date(1080), end: now))
        let tonight = SleepSummary(segments: [ongoing], within: window, asOf: now)
        XCTAssertTrue(tonight.isOngoing)
        XCTAssertEqual(tonight.asleepDuration, 1800)
        data.tonightOngoing = .value(tonight.isOngoing)
        let debt = try XCTUnwrap(data.debt(goal: SleepGoal()))
        XCTAssertEqual(debt.recordedNights, 3)
        XCTAssertEqual(debt.missingMinutes, 0)
        XCTAssertEqual(debt.suggestedMinutes, 420)
        XCTAssertEqual(data.nightSummaries.first?.endDate, date(720))
        XCTAssertEqual(data.debtDurations, baseline.debtDurations)
        XCTAssertEqual(data.vitalNights.map(\.endDate), baseline.vitalNights.map(\.endDate))
        let score = try XCTUnwrap(data.score(goal: SleepGoal(), calendar: calendar))
        XCTAssertEqual(score.total, baseline.score(goal: SleepGoal(), calendar: calendar)?.total)
        let blocked = BedtimeSuggestion(debt: debt, through: today, at: now, wakeGoal: WakeGoal(), calendar: calendar,
                                        tonightOngoing: data.tonightOngoing)
        XCTAssertEqual(blocked, .unavailable("今晚的睡眠仍在记录，暂不建议入睡时刻。"))
    }

    func testEveningCheckDistinguishesFailureFromEmptyFinishedInBedAndMaskedSleep() throws {
        let now = date(1290)
        let data = SleepData(summaries: eveningHistory())
        let debt = try XCTUnwrap(data.debt(goal: SleepGoal()))
        let window = try XCTUnwrap(data.tonightWindow(through: today, at: now, calendar: calendar))
        func estimate(_ state: QueryResult<Bool>) -> BedtimeSuggestion? {
            BedtimeSuggestion(debt: debt, through: today, at: now, wakeGoal: WakeGoal(), calendar: calendar,
                              tonightOngoing: state)
        }
        let expected = BedtimeSuggestion.estimate(bedtime: date(1440), wake: date(1860))
        XCTAssertEqual(estimate(.empty), expected)
        XCTAssertEqual(estimate(.failed), .unavailable("今晚的睡眠记录读取失败，请下拉刷新后再查看入睡建议。"))
        let cases: [[SleepSummary.Segment]] = [
            [], [.init(stage: .inBed, start: date(1230), end: date(1740))],
            [.init(stage: .asleepCore, start: date(1260), end: now)],
            [.init(stage: .asleepCore, start: date(1260), end: date(1740)),
             .init(stage: .awake, start: date(1250), end: date(1320))],
            [.init(stage: .asleepDeep, start: now, end: date(1740))]
        ]
        for segments in cases {
            let summary = SleepSummary(segments: segments, within: window, asOf: now)
            XCTAssertFalse(summary.isOngoing)
            XCTAssertEqual(estimate(.value(summary.isOngoing)), expected)
        }
    }

    func testEveningProbeClipsEarlierSleepAtSixAndRespectsAwakeCoverageFromTheFirstSecond() throws {
        let data = SleepData(summaries: eveningHistory())
        let start = date(1080)
        let now = start.addingTimeInterval(1)
        let window = try XCTUnwrap(data.tonightWindow(through: today, at: now, calendar: calendar))
        XCTAssertEqual(window, DateInterval(start: start, duration: 1))
        let sleep = SleepSummary.Segment(stage: .asleepCore, start: date(1075), end: date(1090))
        let awake = SleepSummary.Segment(stage: .awake, start: start, end: date(1085))
        let visible = SleepSummary(segments: [sleep], within: window, asOf: now)
        let masked = SleepSummary(segments: [sleep, awake], within: window, asOf: now)
        XCTAssertEqual(visible.asleepDuration, 1)
        XCTAssertTrue(visible.clippedStart && visible.isOngoing)
        XCTAssertNil(masked.recordedSleepDuration)
        XCTAssertFalse(masked.isOngoing)
        let debt = try XCTUnwrap(data.debt(goal: SleepGoal()))
        func estimate(_ summary: SleepSummary) -> BedtimeSuggestion? {
            BedtimeSuggestion(debt: debt, through: today, at: now, wakeGoal: WakeGoal(), calendar: calendar,
                              tonightOngoing: .value(summary.isOngoing))
        }
        XCTAssertEqual(estimate(visible), .unavailable("今晚的睡眠仍在记录，暂不建议入睡时刻。"))
        XCTAssertEqual(estimate(masked), .estimate(bedtime: date(1440), wake: date(1860)))
    }

    func testEveningProbeSkipsHistoryNapsAndSparseWeeksAndDoesNotReviveExpiredEstimate() throws {
        let nights = eveningHistory()
        let data = SleepData(summaries: nights)
        let nap = SleepData(summaries: nights, mode: .nap)
        let sparse = SleepData(summaries: Array(nights.prefix(2)))
        let now = date(1290)
        for minute in [360, 1079, 1080] {
            XCTAssertNil(data.tonightWindow(through: today, at: date(minute), calendar: calendar))
        }
        XCTAssertNil(data.tonightWindow(through: date(-1), at: now, calendar: calendar))
        XCTAssertNil(nap.tonightWindow(through: today, at: now, calendar: calendar))
        XCTAssertNil(sparse.tonightWindow(through: today, at: now, calendar: calendar))
        XCTAssertEqual(BedtimeSuggestion(debt: sparse.debt(goal: SleepGoal()), through: today, at: now,
                                         wakeGoal: WakeGoal(), calendar: calendar, tonightOngoing: .failed), .insufficient)
        let debt = try XCTUnwrap(data.debt(goal: SleepGoal()))
        let expired = BedtimeSuggestion(debt: debt, through: today, at: date(1381), wakeGoal: WakeGoal(minutes: 360),
                                        calendar: calendar, tonightOngoing: .value(true))
        XCTAssertEqual(expired, .unavailable("今晚估算的入睡时间已过。"))
    }

    func testNapsAndOngoingSleepDoNotBorrowThreeCompletedNightsForTonight() throws {
        let windows = SleepSummary.windows(at: date(360), count: 4, calendar: calendar)
        let nights = windows.map { window -> SleepSummary in
            let start = window.start.addingTimeInterval(4 * 3600)
            let segment = SleepSummary.Segment(stage: .asleepCore, start: start, end: start.addingTimeInterval(9 * 3600))
            return SleepSummary(segments: [segment], within: window, asOf: date(360))
        }
        XCTAssertTrue(try XCTUnwrap(nights.first).isOngoing)
        let completed = Array(nights.dropFirst())
        XCTAssertEqual(suggestion(SleepData(summaries: completed).debt(goal: SleepGoal())),
                       .estimate(bedtime: date(1440), wake: date(1860)))
        XCTAssertNil(suggestion(SleepData(summaries: nights).debt(goal: SleepGoal())))
        XCTAssertNil(suggestion(SleepData(summaries: completed, mode: .nap).debt(goal: SleepGoal())))
    }

    func testNoncurrentDaysAndPassedBedtimeNeverRollForwardToAnotherNight() {
        let debt = SleepDebt(newestFirst: [21_600, 25_200, 25_200], goal: SleepGoal())
        for day in [date(-1), date(1440)] {
            XCTAssertNil(BedtimeSuggestion(debt: debt, through: day, at: date(720), wakeGoal: WakeGoal(), calendar: calendar))
        }
        let late = BedtimeSuggestion(debt: debt, through: today, at: date(1381), wakeGoal: WakeGoal(), calendar: calendar)
        XCTAssertEqual(late, .unavailable("今晚估算的入睡时间已过。"))
    }

    func testProjectionExpiresAfterTheDisplayedMinuteOrAtTheLocalDayBoundary() throws {
        let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: today))
        let debt = SleepDebt(newestFirst: [25_200, 25_200, 25_200], goal: SleepGoal())
        let evening = try XCTUnwrap(suggestion(debt, wake: 360))
        XCTAssertEqual(evening.updates(in: day), [today, date(1381), date(1440)])
        XCTAssertEqual(evening.asOf(date(1381).addingTimeInterval(-1)), evening)
        XCTAssertEqual(evening.asOf(date(1381)), .unavailable("今晚估算的入睡时间已过。"))
        let afterMidnight = try XCTUnwrap(suggestion(debt, wake: 450))
        XCTAssertEqual(afterMidnight.updates(in: day), [today, date(1440)])
    }

    func testLastMinuteOfTheYearExpiresExactlyOnceAtMidnight() throws {
        let debt = SleepDebt(newestFirst: [25_200, 25_200, 25_200], goal: SleepGoal())
        let wake = WakeGoal(minutes: 419)
        let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: today))
        let lastSecond = date(1440).addingTimeInterval(-1)
        let result = try XCTUnwrap(BedtimeSuggestion(debt: debt, through: today, at: lastSecond, wakeGoal: wake, calendar: calendar))
        XCTAssertEqual(result, .estimate(bedtime: date(1439), wake: date(1859)))
        XCTAssertEqual(result.updates(in: interval), [today, date(1440)])
        XCTAssertEqual(result.asOf(date(1440)), .unavailable("今晚估算的入睡时间已过。"))
        XCTAssertNil(BedtimeSuggestion(debt: debt, through: today, at: date(1440), wakeGoal: wake, calendar: calendar))
    }

    func testQuarterHourTimeZoneUsesLocalWakeDayAndLocalRefreshBoundary() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 5 * 3600 + 45 * 60))
        let debt = SleepDebt(newestFirst: [25_200, 25_200, 25_200], goal: SleepGoal())
        let wake = WakeGoal(minutes: 390)
        let start = date(-345)
        let now = date(15)
        let result = try XCTUnwrap(BedtimeSuggestion(debt: debt, through: start, at: now, wakeGoal: wake, calendar: local))
        XCTAssertEqual(result, .estimate(bedtime: date(1065), wake: date(1485)))
        let interval = try XCTUnwrap(local.dateInterval(of: .day, for: now))
        XCTAssertEqual(result.updates(in: interval), [start, date(1066), date(1095)])
        XCTAssertNil(BedtimeSuggestion(debt: debt, through: start, at: now, wakeGoal: wake, calendar: calendar))
    }

    func testNightWindowIncludesSixPMAndNoonButNotDaytimeSchedules() {
        let debt = SleepDebt(newestFirst: [25_200, 25_200, 25_200], goal: SleepGoal())
        XCTAssertEqual(suggestion(debt, wake: 60), .estimate(bedtime: date(1080), wake: date(1500)))
        XCTAssertEqual(suggestion(debt, wake: 720), .estimate(bedtime: date(1740), wake: date(2160)))
        for wake in [59, 721, 1439] {
            XCTAssertEqual(suggestion(debt, wake: wake), .unavailable("仅估算今天 18:00 至明天 12:00 内的夜间睡眠，请检查起床目标。"))
        }
    }

    func testClockChangesPreserveElapsedTimeInsteadOfSubtractingWallClockHours() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day, expected) in [(3, 9, "22:00"), (11, 2, "00:00")] {
            let noon = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day, hour: 12)))
            let debt = SleepDebt(newestFirst: [28_800, 28_800, 28_800], goal: SleepGoal(minutes: 480))
            let result = BedtimeSuggestion(debt: debt, through: local.startOfDay(for: noon), at: noon,
                                           wakeGoal: WakeGoal(), calendar: local)
            guard case .estimate(let start, let wake) = try XCTUnwrap(result) else { return XCTFail("应能倒推入睡时刻") }
            XCTAssertEqual(MetricFormatter.clock(start, calendar: local), expected)
            XCTAssertEqual(MetricFormatter.clock(wake, calendar: local), "07:00")
            XCTAssertEqual(local.component(.day, from: wake), day + 1)
            XCTAssertEqual(wake.timeIntervalSince(start), 28_800)
        }
    }

    func testSkippedOrRepeatedLocalTimesAreNotSilentlyShifted() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let debt = SleepDebt(newestFirst: [25_200, 25_200, 25_200], goal: SleepGoal())
        for (month, day, minutes) in [(3, 9, 150), (11, 2, 90)] {
            let noon = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day, hour: 12)))
            let result = BedtimeSuggestion(debt: debt, through: noon, at: noon,
                                           wakeGoal: WakeGoal(minutes: minutes), calendar: local)
            XCTAssertEqual(result, .unavailable("明天调钟，起床目标对应的时刻不存在或重复，暂不估算入睡时间。"))
            if month == 11 {
                let repeated = BedtimeSuggestion(debt: debt, through: noon, at: noon, wakeGoal: WakeGoal(), calendar: local)
                XCTAssertEqual(repeated, .unavailable("调钟会让入睡时刻重复，今晚暂不估算。"))
            }
        }
    }

    @MainActor
    func testWakeGoalDefaultsToSevenAndPersistsLocalMinutesIncludingMidnight() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = GoalPreferences(defaults: defaults)
        XCTAssertEqual(preferences.wake.minutes, 420)
        for minutes in [0, 397, 1439] {
            let goal = WakeGoal(minutes: minutes)
            preferences.wake = WakeGoal(pickerDate: goal.pickerDate)
            XCTAssertEqual(GoalPreferences(defaults: defaults).wake.minutes, minutes)
            XCTAssertEqual(preferences.values.sleep.minutes, SleepGoal.defaultMinutes)
        }
        for invalid in [-1, 1440, Int.max] {
            defaults.set(invalid, forKey: WakeGoal.key)
            XCTAssertEqual(GoalPreferences(defaults: defaults).wake.minutes, 420)
        }
    }
}
