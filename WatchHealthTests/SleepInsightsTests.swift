import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class SleepInsightsTests: XCTestCase {
    private let midnight = Date(timeIntervalSince1970: 0)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private func date(_ minutes: Int) -> Date {
        midnight.addingTimeInterval(Double(minutes) * 60)
    }

    private func segment(_ stage: HKCategoryValueSleepAnalysis, _ start: Int, _ end: Int) -> SleepSummary.Segment {
        .init(stage: stage, start: date(start), end: date(end))
    }

    private func night(_ segments: [SleepSummary.Segment]) -> SleepSummary {
        SleepSummary(segments: segments, within: DateInterval(start: date(-360), end: date(720)))
    }

    func testPendingSleepDoesNotOpenTheEmptyHistoryOrHideUnrelatedReadableSleep() {
        let sleep = HealthMetric.sleep.id
        XCTAssertEqual(SleepAccess(access: .requested, pendingReadIDs: [sleep]), .pending)
        XCTAssertEqual(SleepAccess(access: .requested, pendingReadIDs: [HealthMetric.ecg.id]), .readable)
        for access in [HealthAccess.checking, .unavailable, .failed, .needsRequest] {
            XCTAssertEqual(SleepAccess(access: access, pendingReadIDs: []), .hidden)
            XCTAssertEqual(SleepAccess(access: access, pendingReadIDs: [sleep]), .hidden)
        }
    }

    func testDatePickerRequiresVerifiedHistoryAndCommitsOnlyConfirmedDay() {
        let now = date(900)
        var selection = SleepSelection(firstSleepStart: date(-60 * 1440 + 1080))
        XCTAssertNil(selection.pickerRange(historyReady: false, at: now, calendar: calendar))
        XCTAssertNil(SleepSelection().pickerRange(historyReady: true, at: now, calendar: calendar))
        let range = selection.pickerRange(historyReady: true, at: now, calendar: calendar)
        XCTAssertEqual(range, date(-59 * 1440)...midnight)
        selection.select(date(-90 * 1440), at: now, calendar: calendar)
        XCTAssertEqual(selection.day(at: now, calendar: calendar), range?.lowerBound)
        let confirmed = selection
        selection.select(nil, at: now, calendar: calendar)
        selection.select(Date(timeIntervalSinceReferenceDate: .nan), at: now, calendar: calendar)
        XCTAssertEqual(selection, confirmed)
        selection.select(date(-1440 + 800), at: now, calendar: calendar)
        XCTAssertEqual(selection.day(at: now, calendar: calendar), date(-1440))
        selection.select(date(1440), at: now, calendar: calendar)
        XCTAssertEqual(selection.day(at: date(1500), calendar: calendar), date(1440))
    }

    func testPickerRevalidatesPinnedDayAtEveningCutoffAndAfterHistoryDisappears() throws {
        let now = date(900)
        let evening = date(-3 * 1440 + 1080)
        var selection = SleepSelection(firstSleepStart: evening.addingTimeInterval(-1))
        let range = try XCTUnwrap(selection.pickerRange(historyReady: true, at: now, calendar: calendar))
        XCTAssertEqual(range.lowerBound, date(-3 * 1440))
        selection.select(range.lowerBound, at: now, calendar: calendar)
        selection.updateHistory(firstSleepStart: evening, at: now, calendar: calendar)
        XCTAssertEqual(selection.day(at: now, calendar: calendar), date(-2 * 1440))
        XCTAssertFalse(selection.canMove(.previous, at: now, calendar: calendar))
        selection.updateHistory(firstSleepStart: nil, at: now, calendar: calendar)
        XCTAssertNil(selection.pickerRange(historyReady: true, at: now, calendar: calendar))
        XCTAssertEqual(selection.day(at: now, calendar: calendar), midnight)
        selection.updateHistory(firstSleepStart: evening, at: date(1500), calendar: calendar)
        XCTAssertEqual(selection.day(at: date(1500), calendar: calendar), date(1440))
    }

    func testDirectSelectionPreservesLeapDayAcrossTimeZonesThenClampsToNewHistory() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let oldest = try XCTUnwrap(calendar.date(from: DateComponents(year: 2023, month: 12, day: 31, hour: 17, minute: 59)))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 11, hour: 15)))
        var selection = SleepSelection(firstSleepStart: oldest)
        let leap = DateComponents(year: 2024, month: 2, day: 29)
        selection.select(try XCTUnwrap(calendar.date(from: leap)), at: now, calendar: calendar)
        XCTAssertEqual(selection.day(at: now, calendar: local), local.date(from: leap))
        let spring = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 3, day: 10)))
        selection.updateHistory(firstSleepStart: spring, at: now, calendar: local)
        XCTAssertEqual(selection.day(at: now, calendar: local), spring)
        XCTAssertEqual(local.startOfDay(for: now).timeIntervalSince(spring), 23 * 3600)
        selection.select(now, at: now, calendar: local)
        XCTAssertEqual(selection.day(at: now, calendar: local), local.startOfDay(for: now))
    }

    func testSleepRequestRejectsLateResponsesOnDateModeVersionOrAccessChanges() throws {
        let day = DashboardDay(at: midnight, calendar: calendar)
        let report = try XCTUnwrap(ReportRequest(at: midnight, calendar: calendar, loadedDay: day,
                                                 access: .requested, active: true, revision: 1))
        let refreshed = ReportRequest(at: midnight, calendar: calendar, loadedDay: day,
                                      access: .requested, active: true, revision: 2)
        let request = SleepRequest(report: report, day: midnight, mode: .night)
        XCTAssertTrue(request.accepts(current: request, cancelled: false))
        XCTAssertFalse(request.accepts(current: request, cancelled: true))
        for current in [SleepRequest(report: report, day: date(-1440), mode: .night),
                        SleepRequest(report: report, day: midnight, mode: .nap),
                        SleepRequest(report: refreshed, day: midnight, mode: .night),
                        SleepRequest(report: nil, day: midnight, mode: .night)] {
            XCTAssertFalse(request.accepts(current: current, cancelled: false))
        }
    }

    func testNapNotStartedIncludesNoonButNotHistoryOrOneMinuteLater() {
        for minute in [719, 720, 721] {
            let status = SleepEmptyState(result: .empty, mode: .nap, day: midnight, at: date(minute), calendar: calendar)
            XCTAssertEqual(status, minute <= 720 ? .beforeNap : .noRecords)
            XCTAssertEqual(status.suggestsAccessCheck, minute > 720)
            XCTAssertEqual(SleepEmptyState(result: .empty, mode: .nap, day: date(-1440), at: date(minute), calendar: calendar), .noRecords)
        }
    }

    func testNapAtNoonPreservesReadStatusUntilFirstQueryableSecond() throws {
        let noon = date(720)
        let after = noon.addingTimeInterval(1)
        func state(_ result: QueryResult<SleepData>?, at cutoff: Date) -> SleepEmptyState {
            SleepEmptyState(result: result, mode: .nap, day: midnight, at: cutoff, calendar: calendar)
        }
        XCTAssertTrue(SleepMode.nap.windows(for: midnight, at: noon, calendar: calendar).isEmpty)
        XCTAssertEqual(state(nil, at: noon), .loading)
        XCTAssertEqual(state(.failed, at: noon), .failed)
        XCTAssertEqual(state(.empty, at: noon), .beforeNap)
        let window = try XCTUnwrap(SleepMode.nap.windows(for: midnight, at: after, calendar: calendar).first)
        XCTAssertEqual(window.start, noon)
        XCTAssertEqual(window.duration, 1)
        let empty = SleepData(summaries: [SleepSummary(segments: [], within: window, forNap: true)], mode: .nap)
        XCTAssertEqual(state(.value(empty), at: after), .noRecords)
        XCTAssertTrue(state(.value(empty), at: after).suggestsAccessCheck)
        XCTAssertFalse(state(.failed, at: after).suggestsAccessCheck)
    }

    func testSleepEmptyReasonsDoNotTreatAwakeUnstagedOrFailureAsEmptyRead() {
        func reason(_ result: QueryResult<SleepData>?) -> SleepEmptyState {
            SleepEmptyState(result: result, mode: .night, day: midnight, at: date(800), calendar: calendar)
        }
        let awake = SleepData(summaries: [night([segment(.awake, 0, 30)])])
        let unstaged = SleepData(summaries: [night([segment(.asleepUnspecified, 0, 30)])])
        XCTAssertEqual(reason(nil), .loading)
        XCTAssertEqual(reason(.failed), .failed)
        XCTAssertEqual(reason(.value(awake)), .awakeOnly)
        XCTAssertEqual(reason(.value(unstaged)), .unstaged)
        XCTAssertEqual(reason(.value(SleepData(summaries: [night([])]))), .noRecords)
        XCTAssertFalse(reason(.value(awake)).suggestsAccessCheck)
        XCTAssertNil(awake.stages)
        XCTAssertNil(awake.score(goal: SleepGoal(), calendar: calendar))
    }

    func testAwakeOnlyNapKeepsItsReasonWithoutCountingIsolatedAwakeTime() {
        let window = DateInterval(start: date(720), end: date(840))
        let awake = segment(.awake, 730, 745)
        func nap(_ segments: [SleepSummary.Segment]) -> SleepData {
            let summary = SleepSummary(segments: segments, within: window, forNap: true, asOf: window.end)
            return SleepData(summaries: [summary], mode: .nap)
        }
        func state(_ data: SleepData) -> SleepEmptyState {
            SleepEmptyState(result: .value(data), mode: .nap, day: midnight, at: window.end, calendar: calendar)
        }
        let data = nap([awake])
        XCTAssertNil(data.stages)
        XCTAssertTrue(data.awakeOnly)
        XCTAssertEqual(state(data), .awakeOnly)
        XCTAssertTrue(state(data).message(mode: .nap).contains("小憩时段仅有清醒分期"))
        XCTAssertFalse(state(data).suggestsAccessCheck)
        XCTAssertEqual(state(nap([segment(.awake, 710, 720)])), .noRecords)
        let unstaged = nap([awake, segment(.asleepUnspecified, 750, 760)])
        XCTAssertFalse(unstaged.awakeOnly)
        XCTAssertEqual(state(unstaged), .unstaged)
        let mixed = nap([awake, segment(.asleepCore, 750, 760)])
        XCTAssertFalse(mixed.awakeOnly)
        XCTAssertEqual(mixed.stages?.summary.totalDuration, 600)
        XCTAssertEqual(mixed.stages?.summary.duration(for: .awake), 0)
    }

    func testEmptyWindowCopyMatchesNoonAndEveningCutoffs() {
        func message(_ mode: SleepMode, hour: Int, day: Date) -> String {
            mode.windowDescription(for: day, at: date(hour * 60), calendar: calendar)
        }
        XCTAssertEqual(message(.night, hour: 8, day: midnight), "统计前一天 18:00 至目前的记录。")
        for hour in [12, 18] {
            XCTAssertEqual(message(.night, hour: hour, day: midnight), "统计前一天 18:00 至当天 12:00 的记录。")
        }
        XCTAssertEqual(message(.night, hour: 8, day: date(-1440)), "统计前一天 18:00 至当天 12:00 的记录。")
        XCTAssertTrue(message(.nap, hour: 8, day: midnight).contains("开始"))
        XCTAssertTrue(message(.nap, hour: 14, day: midnight).contains("目前"))
        XCTAssertTrue(message(.nap, hour: 18, day: midnight).contains("18:00"))
    }

    func testAwakeDifferencesRemainNeutralAndOtherStagesUseDisplayedSign() {
        for stage in SleepSummary.stages {
            func tone(_ seconds: Double?) -> SleepStages.Portion.Tone {
                SleepStages.Portion(stage: stage, seconds: 120, share: 0.5, displayPercent: 50,
                                    meanSeconds: seconds).differenceTone
            }
            XCTAssertEqual(tone(nil), .neutral)
            XCTAssertEqual(tone(120), .neutral)
            XCTAssertEqual(tone(119), .neutral)
            XCTAssertEqual(tone(60), stage == .awake ? .neutral : .increased)
            XCTAssertEqual(tone(180), stage == .awake ? .neutral : .decreased)
        }
    }

    func testSleepHeaderOffersOnlyAvailableEvidenceForCurrentMode() {
        XCTAssertEqual(SleepEvidence.links(mode: .nap, hasScore: true, conclusion: .stable), [])
        XCTAssertEqual(SleepEvidence.links(mode: .night, hasScore: false, conclusion: nil), [])
        XCTAssertEqual(SleepEvidence.links(mode: .night, hasScore: true, conclusion: nil), [.score])
        XCTAssertEqual(SleepEvidence.links(mode: .night, hasScore: false, conclusion: .insufficient), [.vitals])
        XCTAssertEqual(SleepEvidence.links(mode: .night, hasScore: true, conclusion: .deviation), [.score, .vitals])
    }

    func testNightAndNapPartitionAtNoonAndNeverReadFutureDays() throws {
        let now = date(850)
        let nights = SleepMode.night.windows(for: midnight, at: now, calendar: calendar)
        let naps = SleepMode.nap.windows(for: midnight, at: now, calendar: calendar)
        XCTAssertEqual(nights.count, 29)
        XCTAssertEqual(naps.count, 8)
        XCTAssertEqual(nights.first?.start, date(-360))
        XCTAssertEqual(nights.first?.end, date(720))
        XCTAssertEqual(naps.first?.start, nights.first?.end)
        XCTAssertEqual(naps.first?.end, now)
        XCTAssertEqual(naps[1].end, date(-360))
        let segments = [segment(.asleepCore, 710, 740), segment(.asleepDeep, 820, 900)]
        let nap = SleepSummary(segments: segments, within: try XCTUnwrap(naps.first))
        XCTAssertEqual(nap.asleepDuration, 50 * 60)
        XCTAssertEqual(night(segments).asleepDuration, 10 * 60)
        XCTAssertTrue(SleepMode.nap.windows(for: midnight, at: date(720), calendar: calendar).isEmpty)
        for mode in SleepMode.allCases {
            XCTAssertTrue(mode.windows(for: date(1440), at: now, calendar: calendar).isEmpty)
        }
        let older = SleepMode.night.windows(for: date(-1440), at: date(60), calendar: calendar)
        XCTAssertEqual(older.first?.end, date(-720))
    }

    func testUnstagedOnlyAndAwakeOnlyHaveNoScoreOrActualSleep() {
        let missing = night([segment(.asleepUnspecified, -30, 60), segment(.inBed, -40, 65)])
        XCTAssertTrue(missing.hasUnstagedSleep)
        XCTAssertFalse(night([segment(.asleepUnspecified, 720, 820)]).hasUnstagedSleep)
        let valid = night([segment(.asleepCore, 0, 420)])
        XCTAssertNil(SleepStages(newestFirst: [missing, valid]))
        XCTAssertNil(SleepStages(newestFirst: [night([segment(.awake, 1, 5)])]))
        XCTAssertNil(SleepStages(newestFirst: []))
    }

    func testAwakeningsExcludeEdgesMergeOverlapsAndLeaveGapsDisconnected() throws {
        let summary = night([
            segment(.awake, -65, -60), segment(.asleepCore, -60, 60), segment(.awake, -20, -12),
            segment(.awake, -15, -10), segment(.asleepREM, 90, 150), segment(.awake, 150, 155)
        ])
        let stages = try XCTUnwrap(SleepStages(newestFirst: [summary]))
        XCTAssertEqual(stages.span.start, date(-60))
        XCTAssertEqual(stages.span.end, date(150))
        XCTAssertEqual(stages.awakenings, 1)
        XCTAssertEqual(stages.interruptedSeconds, 600)
        XCTAssertEqual(stages.summary.asleepDuration, 170 * 60)
        XCTAssertEqual(stages.portions.map(\.stage), SleepSummary.stages)
        XCTAssertEqual(stages.portions[0].share, 20.0 / 190, accuracy: 0.0001)
        XCTAssertEqual(stages.portions.reduce(0) { $0 + $1.share }, 1, accuracy: 0.0001)
        XCTAssertTrue(stages.portions.allSatisfy { $0.differenceMinutes == nil })
        XCTAssertEqual(stages.bars.map(\.previousRow), [nil, 0, 2, 0, nil, 1])
        XCTAssertEqual(stages.bars.first?.start, 0)
        XCTAssertEqual(stages.bars.last?.end, 1)
        XCTAssertEqual(stages.ticks.first, date(-65))
        XCTAssertEqual(stages.ticks.last, date(155))
        let score = SleepScore(stages: stages, goal: SleepGoal(), calendar: calendar)
        XCTAssertEqual(score.duration, 20)
        XCTAssertEqual(score.bedtime, 30)
        XCTAssertEqual(score.interruptions, 16)
        XCTAssertEqual(score.total, 66)
    }

    func testStageMeansUsePriorSevenSlotsIncludingZeroStagesButNotMissingNights() throws {
        let current = night([segment(.asleepCore, 0, 180), segment(.asleepDeep, 180, 200)])
        let previous = night([segment(.asleepCore, 0, 60), segment(.asleepDeep, 60, 120)])
        let seventh = night([segment(.asleepCore, 0, 120)])
        let history = [current, previous] + Array(repeating: night([]), count: 5) + [seventh, current]
        let stages = try XCTUnwrap(SleepStages(newestFirst: history))
        XCTAssertEqual(stages.portions.map(\.differenceMinutes), [0, 0, 90, -10])
    }

    func testScoreBedtimeAcrossMidnightAndGoalLimits() throws {
        for (onset, points) in [(-300, 0), (-180, 20), (-126, 29), (-120, 30), (-1, 30),
                                (0, 30), (5, 30), (6, 29), (60, 20), (180, 0)] {
            let summary = night([segment(.asleepDeep, onset, onset + 450)])
            let stages = try XCTUnwrap(SleepStages(newestFirst: [summary]))
            let score = SleepScore(stages: stages, goal: SleepGoal(), calendar: calendar)
            XCTAssertEqual(score.duration, 50)
            XCTAssertEqual(score.bedtime, points)
            XCTAssertEqual(score.interruptions, 20)
            XCTAssertEqual(score.total, 70 + points)
        }
        let interrupted = night([segment(.asleepCore, 200, 201), segment(.awake, 201, 401), segment(.asleepREM, 401, 402)])
        let stages = try XCTUnwrap(SleepStages(newestFirst: [interrupted]))
        XCTAssertEqual(SleepScore(stages: stages, goal: SleepGoal(), calendar: calendar).total, 0)
        let half = try XCTUnwrap(SleepStages(newestFirst: [night([segment(.asleepCore, -60, 165)])]))
        XCTAssertEqual(SleepScore(stages: half, goal: SleepGoal(minutes: 450), calendar: calendar).duration, 25)
    }

    func testSleepGoalPreviewDoesNotInventDebtOrScoreForMissingStagesNapsOrOngoingSleep() {
        var change = GoalChange(setting: .sleep, goals: DailyGoals())
        change.proposed = 480
        let empty = SleepData(summaries: [night([]), night([segment(.asleepUnspecified, 0, 120)])])
        let cases: [SleepData?] = [nil, empty]
        for data in cases {
            let lines = change.sleepImpact(data: data, through: midnight, today: midnight, calendar: calendar)
            XCTAssertEqual(lines.first, "截至1月1日 · 近 7 晚有 0 晚记录")
            XCTAssertTrue(lines.contains { $0.contains("无法估算睡眠债") })
            XCTAssertTrue(lines.contains { $0.contains("暂无可评分") })
            XCTAssertFalse(lines.contains { $0.contains("→") })
        }
        let nap = SleepData(summaries: [night([segment(.asleepCore, 0, 30)])], mode: .nap)
        XCTAssertEqual(change.sleepImpact(data: nap, through: midnight, today: midnight, calendar: calendar),
                       ["小憩不计入夜间睡眠债和参考分。"])
        let interval = DateInterval(start: date(-360), end: date(60))
        let ongoing = SleepSummary(segments: [segment(.asleepCore, -60, 120)], within: interval, asOf: date(60))
        let data = SleepData(summaries: [ongoing, night([segment(.asleepDeep, 0, 120)])])
        XCTAssertEqual(change.sleepImpact(data: data, through: midnight, today: midnight, calendar: calendar),
                       ["睡眠仍在记录，结束后再计算睡眠债和参考分。"])
    }

    func testSettingsSleepPreviewUsesSevenCalendarSlotsAndDoesNotBorrowAnOlderScore() {
        let now = date(720)
        let windows = SleepSummary.windows(at: now, count: 8, calendar: calendar)
        let hours: [Int: Int] = [1: 6, 6: 8, 7: 2]
        let nights = windows.enumerated().map { index, window -> SleepSummary in
            guard let duration = hours[index] else { return SleepSummary(segments: [], within: window) }
            let start = window.start.addingTimeInterval(5 * 3600)
            let sample = SleepSummary.Segment(stage: .asleepCore, start: start,
                                              end: start.addingTimeInterval(Double(duration) * 3600))
            return SleepSummary(segments: [sample], within: window)
        }
        let (report, failed) = Dashboard.aggregateRecovery(sleep: .value(nights), hrv: .failed)
        XCTAssertEqual(report.recentSleep.count, 7)
        let (reordered, _) = Dashboard.aggregateRecovery(sleep: .value(Array(nights.reversed())))
        XCTAssertEqual(reordered.recentSleep.map(\.endDate), Array(windows.prefix(7)).map(\.end))
        XCTAssertNil(reordered.recentSleep.first?.recordedSleepDuration)
        XCTAssertNil(report.night.seconds)
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now, calendar: calendar), access: .requested)
        readings.dashboard = Dashboard(recovery: report, failedRecovery: failed)
        var change = GoalChange(setting: .sleep, goals: DailyGoals())
        change.proposed = 480
        let lines = change.healthImpact(readings: readings, access: .requested, pending: [], at: now, calendar: calendar)
        XCTAssertEqual(lines, ["截至1月1日 · 近 7 晚有 2 晚记录", "其余 5 晚未计入",
                               "待补时长：60 分钟 → 120 分钟", "该起床日暂无可评分的睡眠分期。"])
    }

    @MainActor
    func testConfirmSleepGoalRecalculatesCrossMidnightDebtAndScoreWithoutChangingSamples() async throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = GoalPreferences(defaults: defaults)
        let sample = night([segment(.asleepCore, -60, 360)])
        let data = SleepData(summaries: [sample])
        var change = GoalChange(setting: .sleep, goals: preferences.values)
        change.proposed = 480
        let lines = change.sleepImpact(data: data, through: midnight, today: midnight, calendar: calendar)
        XCTAssertTrue(lines.contains("待补时长：0 分钟 → 60 分钟"))
        XCTAssertTrue(lines.contains("该起床日的睡眠参考分：100 → 94 分"))
        XCTAssertEqual(data.debt(goal: preferences.values.sleep)?.missingMinutes, 0)
        let before = try XCTUnwrap(data.score(goal: preferences.values.sleep, calendar: calendar))
        XCTAssertEqual(before.total, 100)
        XCTAssertNil(defaults.object(forKey: SleepGoal.key))
        preferences.confirm(change)
        let after = try XCTUnwrap(data.score(goal: preferences.values.sleep, calendar: calendar))
        XCTAssertEqual(after.total, 94)
        XCTAssertEqual(after.bedtime, before.bedtime)
        XCTAssertEqual(after.interruptions, before.interruptions)
        XCTAssertEqual(data.debt(goal: preferences.values.sleep)?.missingMinutes, 60)
        XCTAssertEqual(data.stages?.summary.asleepDuration, 25_200)
        XCTAssertEqual(data.stages?.span.start, date(-60))
        XCTAssertEqual(data.stages?.span.end, date(360))
        XCTAssertEqual(GoalPreferences(defaults: defaults).values.sleep.minutes, 480)
    }

    func testHistoricalSleepPreviewUsesSelectedWakeDayInsteadOfTodaysReport() {
        let today = night([segment(.asleepDeep, -60, 420)])
        let prior = SleepSummary(segments: [segment(.asleepCore, -1500, -1140)],
                                 within: DateInterval(start: date(-1800), end: date(-720)))
        let (report, _) = Dashboard.aggregateRecovery(sleep: .value([today, prior]))
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: midnight, calendar: calendar), access: .requested)
        readings.dashboard = Dashboard(recovery: report)
        var change = GoalChange(setting: .sleep, goals: DailyGoals())
        change.proposed = 480
        let lines = change.healthImpact(readings: readings, access: .requested, pending: [], at: date(720), calendar: calendar,
                                        selectedNight: (day: date(-1440), data: SleepData(summaries: [prior])))
        XCTAssertEqual(lines.first, "截至1969年12月31日 · 近 7 晚有 1 晚记录")
        XCTAssertTrue(lines.contains("待补时长：60 分钟 → 120 分钟"))
        XCTAssertTrue(lines.contains("该起床日的睡眠参考分：93 → 88 分"))
        XCTAssertTrue(change.explanation.contains("按当前目标回算"))
        let current = change.healthImpact(readings: readings, access: .requested, pending: [], at: date(720), calendar: calendar)
        XCTAssertEqual(current.first, "截至1月1日 · 近 7 晚有 2 晚记录")
        XCTAssertTrue(current.contains("该起床日的睡眠参考分：100 → 100 分"))
    }

    func testEmptySelectedNightDoesNotFallBackToTodaysScoredSleep() {
        let today = night([segment(.asleepCore, 0, 360)])
        let (report, _) = Dashboard.aggregateRecovery(sleep: .value([today]))
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: midnight, calendar: calendar), access: .requested)
        readings.dashboard = Dashboard(recovery: report)
        var change = GoalChange(setting: .sleep, goals: DailyGoals())
        change.proposed = 480
        let current = change.healthImpact(readings: readings, access: .requested, pending: [], at: date(720), calendar: calendar)
        XCTAssertTrue(current.contains("待补时长：60 分钟 → 120 分钟"))
        let empty = change.healthImpact(readings: readings, access: .requested, pending: [], at: date(720), calendar: calendar,
                                        selectedNight: (day: date(-1440), data: nil))
        XCTAssertEqual(empty, ["截至1969年12月31日 · 近 7 晚有 0 晚记录", "近 7 晚暂无可计入的分期，无法估算睡眠债。",
                               "该起床日暂无可评分的睡眠分期。"])
        let blocked = change.healthImpact(readings: readings, access: .requested, pending: [HealthMetric.sleep.id],
                                          at: date(720), calendar: calendar,
                                          selectedNight: (day: midnight, data: SleepData(summaries: [today])))
        XCTAssertEqual(blocked, ["睡眠记录待授权，暂时无法预览。"])
    }

    func testSleepGoalPreviewPreservesExactMinuteAndSubminuteDebtThresholds() {
        var change = GoalChange(setting: .sleep, goals: DailyGoals())
        change.proposed = 390
        for (shortfall, label) in [(0, "0 分钟"), (1, "不足 1 分钟"), (59, "不足 1 分钟"), (60, "1 分钟")] {
            let sample = SleepSummary.Segment(stage: .asleepCore, start: date(-60),
                                              end: date(360).addingTimeInterval(-Double(shortfall)))
            let data = SleepData(summaries: [night([sample])])
            let lines = change.sleepImpact(data: data, through: midnight, today: midnight, calendar: calendar)
            XCTAssertTrue(lines.contains("待补时长：\(label) → 0 分钟"))
        }
    }

    func testSleepPreviewRejectsStaleDayAndDistinguishesPendingFailureAndLoading() {
        var change = GoalChange(setting: .sleep, goals: DailyGoals())
        change.proposed = 480
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: midnight, calendar: calendar), access: .requested)
        func preview(_ access: HealthAccess, pending: Set<String> = [], at now: Date) -> [String] {
            change.healthImpact(readings: readings, access: access, pending: pending, at: now, calendar: calendar)
        }
        XCTAssertEqual(preview(.requested, at: midnight), ["正在读取夜间睡眠记录…"])
        readings.dashboard = Dashboard(failedRecovery: [HealthMetric.sleep.id])
        XCTAssertEqual(preview(.requested, at: midnight), ["夜间睡眠读取失败，请返回后下拉重试。"])
        let (report, _) = Dashboard.aggregateRecovery(sleep: .value([night([segment(.asleepCore, -60, 360)])]))
        readings.dashboard = Dashboard(recovery: report)
        XCTAssertEqual(preview(.requested, pending: [HealthMetric.sleep.id], at: midnight), ["睡眠记录待授权，暂时无法预览。"])
        XCTAssertEqual(preview(.requested, at: date(1440)), ["正在更新今天的记录…"])
        for access in [HealthAccess.checking, .failed, .unavailable, .needsRequest] {
            let lines = preview(access, at: midnight)
            XCTAssertEqual(lines.count, 1)
            XCTAssertFalse(lines.contains { $0.contains("→") })
        }
    }

    func testDebtSummaryShowsSelectedCutoffAndOnlyTwoRecordedNights() {
        let debt = SleepDebt(newestFirst: [nil, 21_600, nil, nil, 25_200, nil, nil, 3_600], goal: SleepGoal())
        let summary = SleepDebtSummary(debt: debt, through: midnight, today: date(600), calendar: calendar)
        XCTAssertEqual(summary.coverage, "截至1月1日 · 近 7 晚有 2 晚记录")
        XCTAssertEqual(summary.missing, "60 分钟")
        XCTAssertEqual(summary.excluded, "其余 5 晚未计入")
        XCTAssertNil(summary.estimate)
        XCTAssertEqual(debt?.suggestedMinutes, 480)
        XCTAssertEqual(summary.completion, debt?.completion)
    }

    func testDebtCardOnlyExplainsTheCapWhenItDisplaysTheEstimate() throws {
        let sparse = try XCTUnwrap(SleepDebt(newestFirst: [14_400], goal: SleepGoal()))
        let current = SleepDebtSummary(debt: sparse, through: midnight, today: midnight, calendar: calendar)
        XCTAssertEqual(current.missing, "180 分钟")
        XCTAssertNil(current.estimate)
        XCTAssertFalse(current.message.contains("9 小时"))
        let historical = SleepDebtSummary(debt: sparse, through: date(-1440), today: midnight, calendar: calendar)
        XCTAssertEqual(historical.estimateTitle, "按当前目标回算")
        XCTAssertEqual(historical.estimate, "9 小时")
        let enough = SleepDebt(newestFirst: [14_400, 25_200, 25_200], goal: SleepGoal())
        let tonight = SleepDebtSummary(debt: enough, through: midnight, today: midnight, calendar: calendar)
        XCTAssertEqual(tonight.estimateTitle, "估算时长")
        XCTAssertEqual(tonight.estimate, "9 小时")
        XCTAssertTrue(tonight.message.contains("最多为 9 小时"))
    }

    func testFullWeekHasNoExcludedNoticeAndHistoricalDayUsesCurrentGoal() {
        let durations = Array<TimeInterval?>(repeating: 25_200, count: 7)
        let debt = SleepDebt(newestFirst: durations, goal: SleepGoal(minutes: 450))
        let summary = SleepDebtSummary(debt: debt, through: date(-1440), today: midnight, calendar: calendar)
        XCTAssertEqual(summary.coverage, "截至1969年12月31日 · 近 7 晚有 7 晚记录")
        XCTAssertEqual(summary.missing, "210 分钟")
        XCTAssertNil(summary.excluded)
        XCTAssertEqual(summary.estimateTitle, "按当前目标回算")
        XCTAssertEqual(summary.estimate, "9 小时")
        XCTAssertFalse(summary.message.contains("缺失"))
    }

    func testDebtWithoutStagedNightsHasNoEstimateOrProgress() {
        let data = SleepData(summaries: [night([]), night([segment(.asleepUnspecified, 0, 60)]),
                                         night([segment(.awake, 30, 40)])])
        let summary = SleepDebtSummary(debt: data.debt(goal: SleepGoal()), through: midnight,
                                       today: midnight, calendar: calendar)
        XCTAssertEqual(summary.coverage, "截至1月1日 · 近 7 晚有 0 晚记录")
        XCTAssertEqual(summary.missing, "—")
        XCTAssertNil(summary.excluded)
        XCTAssertNil(summary.estimate)
        XCTAssertNil(summary.completion)
        XCTAssertEqual(summary.message, "有夜间睡眠分期后才能估算")
    }

    func testDebtDistinguishesExactZeroFromAnyPositiveSubminuteShortfall() {
        let goal = SleepGoal()
        for (seconds, expected) in [(0, "0 分钟"), (1, "不足 1 分钟"), (30, "不足 1 分钟"),
                                    (59, "不足 1 分钟"), (60, "1 分钟")] {
            let debt = SleepDebt(newestFirst: [goal.seconds - Double(seconds)], goal: goal)
            let summary = SleepDebtSummary(debt: debt, through: midnight, today: midnight, calendar: calendar)
            XCTAssertEqual(summary.missing, expected)
            XCTAssertEqual(summary.completion == 1, seconds == 0)
        }
    }

    func testSleepReferenceCaptionExplainsScoredNightButNotNapsOrMissingStages() {
        let data = SleepData(summaries: [night([segment(.asleepCore, -60, 360)])])
        XCTAssertNotNil(data.score(goal: SleepGoal(), calendar: calendar))
        XCTAssertEqual(SleepScore.caption(for: .value(data), mode: .night), "依据：时长、就寝时间与中断")
        XCTAssertNil(SleepScore.caption(for: .value(data), mode: .nap))
        XCTAssertNil(SleepScore.caption(for: nil, mode: .night))
        XCTAssertEqual(SleepScore.caption(for: .failed, mode: .night), "睡眠记录读取失败")
        let unstaged = SleepData(summaries: [night([segment(.asleepUnspecified, 0, 60)])])
        XCTAssertEqual(SleepScore.caption(for: .value(unstaged), mode: .night), "暂无可评分的睡眠分期")
        XCTAssertEqual(SleepScore.caption(for: .empty, mode: .night), "暂无可评分的睡眠分期")
    }

    func testOngoingNightShowsRecordingStatusInsteadOfScoreBasis() {
        let window = DateInterval(start: date(-360), end: date(60))
        let summary = SleepSummary(segments: [segment(.asleepCore, 0, 120)], within: window, asOf: date(60))
        let data = SleepData(summaries: [summary])
        XCTAssertNil(data.score(goal: SleepGoal(), calendar: calendar))
        XCTAssertEqual(SleepScore.caption(for: .value(data), mode: .night), "睡眠仍在记录，结束后再评分")
    }

    func testDebtOnlyCountsShortfallsInSevenCalendarSlotsAndCapsSuggestion() throws {
        let goal = SleepGoal()
        XCTAssertEqual(goal.minutes, 420)
        XCTAssertEqual(SleepGoal(minutes: -1).minutes, 420)
        let seconds: [Double?] = [21600, 28800, nil, 0, .nan, -1, 23400, 600]
        let debt = try XCTUnwrap(SleepDebt(newestFirst: seconds, goal: goal))
        XCTAssertEqual(debt.recordedNights, 3)
        XCTAssertEqual(debt.missingMinutes, 90)
        XCTAssertEqual(debt.suggestedMinutes, 510)
        XCTAssertFalse(debt.capped)
        XCTAssertEqual(debt.completion, 1 - 90.0 / 1260, accuracy: 0.0001)
        let capped = try XCTUnwrap(SleepDebt(newestFirst: [3600, 3600], goal: SleepGoal(minutes: 450)))
        XCTAssertEqual(capped.missingMinutes, 780)
        XCTAssertTrue(capped.capped)
        XCTAssertEqual(capped.suggestedMinutes, 540)
        let met = try XCTUnwrap(SleepDebt(newestFirst: [25200, 30000], goal: goal))
        XCTAssertEqual(met.completion, 1)
        XCTAssertEqual(met.missingMinutes, 0)
        XCTAssertEqual(met.suggestedMinutes, 420)
        XCTAssertNil(SleepDebt(newestFirst: [nil, .infinity, .nan, 0, -1], goal: goal))
    }

    func testMidnightBelongsToOneWakeDayAndEveningBelongsToNextNight() throws {
        let windows = SleepMode.night.windows(for: date(1440), at: date(1560), calendar: calendar)
        let samples = [segment(.asleepCore, -120, 30), segment(.awake, -5, 5),
                       segment(.asleepREM, 720, 1080), segment(.asleepDeep, 1080, 1650)]
        let newest = SleepSummary(segments: samples, within: try XCTUnwrap(windows.first))
        let prior = SleepSummary(segments: samples, within: try XCTUnwrap(windows.dropFirst().first))
        XCTAssertEqual(newest.endDate, date(1560))
        XCTAssertEqual(newest.asleepDuration, 480 * 60)
        XCTAssertEqual(prior.endDate, date(720))
        XCTAssertEqual(prior.asleepDuration, 140 * 60)
        XCTAssertEqual(prior.duration(for: .awake), 10 * 60)
        let napWindow = try XCTUnwrap(SleepMode.nap.windows(for: midnight, at: date(1560), calendar: calendar).first)
        let nap = SleepSummary(segments: samples, within: napWindow, forNap: true)
        XCTAssertEqual(nap.segments.map(\.stage), [.asleepREM])
        XCTAssertEqual(nap.asleepDuration, 360 * 60)
    }

    func testNapKeepsOnlyInternalAwakeningsAndSeparatesUnrecordedGaps() throws {
        let window = try XCTUnwrap(SleepMode.nap.windows(for: midnight, at: date(1200), calendar: calendar).first)
        let summary = SleepSummary(segments: [
            segment(.awake, 720, 735), segment(.asleepCore, 750, 790), segment(.awake, 765, 770),
            segment(.awake, 790, 820), segment(.awake, 850, 865), segment(.asleepDeep, 900, 920),
            segment(.asleepUnspecified, 1000, 1015), segment(.inBed, 720, 1080)
        ], within: window, forNap: true)
        let stages = try XCTUnwrap(SleepStages(newestFirst: [summary]))
        XCTAssertTrue(summary.hasUnstagedSleep)
        XCTAssertEqual(summary.asleepDuration, 55 * 60)
        XCTAssertEqual(summary.duration(for: .awake), 5 * 60)
        XCTAssertEqual(stages.awakenings, 1)
        XCTAssertEqual(stages.sessions, [DateInterval(start: date(750), end: date(790)), DateInterval(start: date(900), end: date(920))])
        XCTAssertNil(stages.bars.last?.previousRow)
        let unstaged = SleepSummary(segments: [segment(.asleepUnspecified, 750, 790)], within: window, forNap: true)
        XCTAssertTrue(unstaged.hasUnstagedSleep)
        XCTAssertNil(SleepStages(newestFirst: [unstaged]))
    }

    func testPagingFollowsLocalDatesAcrossDSTAndReturningToTodayUnpins() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day, hours) in [(3, 11, 23), (11, 4, 25)] {
            let now = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day, hour: 14)))
            let today = local.startOfDay(for: now)
            var page = SleepSelection(firstSleepStart: today.addingTimeInterval(-7 * 86400))
            page.move(.next, at: now, calendar: local)
            XCTAssertEqual(page.day(at: now, calendar: local), today)
            page.move(.previous, at: now, calendar: local)
            let yesterday = page.day(at: now, calendar: local)
            XCTAssertEqual(today.timeIntervalSince(yesterday), Double(hours) * 3600)
            let windows = SleepMode.night.windows(for: yesterday, at: now, calendar: local)
            XCTAssertEqual(try XCTUnwrap(windows.first).duration, Double(hours - 6) * 3600)
            page.move(.next, at: now, calendar: local)
            let tomorrow = try XCTUnwrap(local.date(byAdding: .day, value: 1, to: today))
            XCTAssertEqual(page.day(at: tomorrow, calendar: local), tomorrow)
        }
    }

    func testPinnedCalendarDateSurvivesTimeZoneChangeAndYearBoundary() throws {
        var page = SleepSelection(firstSleepStart: date(-7 * 1440))
        let now = date(900)
        page.move(.previous, at: now, calendar: calendar)
        var west = calendar
        west.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 3600))
        let selected = page.day(at: now, calendar: west)
        XCTAssertEqual(west.component(.year, from: selected), 1969)
        XCTAssertEqual(west.component(.day, from: selected), 31)
        XCTAssertEqual(west.component(.hour, from: selected), 0)
        XCTAssertEqual(page.day(at: date(-2880), calendar: calendar), date(-2880))
    }

    func testSleepLaneHidesInteriorLabelsOnlyBelowTheSpacingBoundary() throws {
        let stages = try XCTUnwrap(SleepStages(newestFirst: [night([segment(.asleepCore, 0, 180)])]))
        XCTAssertEqual(stages.tickLabelIndices(width: 198, labelWidth: 40), [0, 1, 2, 3])
        XCTAssertEqual(stages.tickLabelIndices(width: 197, labelWidth: 40), [0, 3])
        XCTAssertEqual(stages.tickLabelIndices(width: 198, labelWidth: 41), [0, 3])
        XCTAssertEqual(stages.tickLabelIndices(width: 420, labelWidth: 80), [0, 1, 2, 3])
        XCTAssertEqual(stages.ticks.count, 4)
    }

    func testSleepLaneRetainsExactEndpointsWhenLabelsGetLarger() throws {
        let stages = try XCTUnwrap(SleepStages(newestFirst: [night([segment(.asleepDeep, -30, 90)])]))
        let indices = stages.tickLabelIndices(width: 260, labelWidth: 75)
        XCTAssertEqual(indices.map { stages.ticks[$0] }, [date(-30), date(90)])
        XCTAssertEqual(indices.compactMap { stages.tickOffset($0, width: 260) }, [0, 260])
        let short = try XCTUnwrap(SleepStages(newestFirst: [night([segment(.asleepCore, 0, 1)])]))
        XCTAssertEqual(short.tickLabelIndices(width: 160, labelWidth: 68), [0, 1])
        XCTAssertEqual(short.ticks, [date(0), date(1)])
    }

    func testSleepLaneSkipsLabelsWhenCanvasOrTextHasNoValidWidth() throws {
        let stages = try XCTUnwrap(SleepStages(newestFirst: [night([segment(.asleepCore, 0, 30)])]))
        let invalid: [CGFloat] = [0, -1, .nan, .infinity]
        for width in invalid {
            XCTAssertTrue(stages.tickLabelIndices(width: width, labelWidth: 42).isEmpty)
            XCTAssertTrue(stages.tickLabelIndices(width: 280, labelWidth: width).isEmpty)
        }
    }

    func testLaneCoordinatesUseElapsedTimeWithoutExpandingTinyBarsIntoGaps() throws {
        let short = SleepSummary.Segment(stage: .asleepCore, start: midnight, end: midnight.addingTimeInterval(1))
        let stages = try XCTUnwrap(SleepStages(newestFirst: [night([short, segment(.asleepDeep, 30, 60)])]))
        let first = try XCTUnwrap(stages.bars.first)
        let last = try XCTUnwrap(stages.bars.last)
        let firstRange = try XCTUnwrap(first.horizontalRange(width: 180))
        XCTAssertEqual(firstRange.lowerBound, 0)
        XCTAssertEqual(firstRange.upperBound, 0.05, accuracy: 0.000001)
        XCTAssertEqual(last.horizontalRange(width: 180), 90...180)
        XCTAssertNil(last.previousRow)
        XCTAssertNil(first.horizontalRange(width: .nan))
        XCTAssertNil(first.horizontalRange(width: 0))
        XCTAssertEqual(stages.ticks.indices.compactMap { stages.tickOffset($0, width: 180) }, [0, 60, 120, 180])
        XCTAssertNil(stages.tickOffset(4, width: 180))
        let tiny = try XCTUnwrap(SleepStages(newestFirst: [night([short])]))
        XCTAssertEqual(tiny.ticks, [midnight, midnight.addingTimeInterval(1)])
        XCTAssertEqual(MetricFormatter.clock(short.end, calendar: calendar, includingSeconds: true), "00:00:01")
    }

    func testBedtimeUsesCompleteSixMinuteIntervalsOnBothSides() throws {
        for (seconds, points) in [(-7561, 29), (-7560, 29), (-7559, 30), (359, 30), (360, 29), (361, 29)] {
            let start = midnight.addingTimeInterval(Double(seconds))
            let summary = night([.init(stage: .asleepCore, start: start, end: start.addingTimeInterval(7308))])
            let stages = try XCTUnwrap(SleepStages(newestFirst: [summary]))
            let score = SleepScore(stages: stages, goal: SleepGoal(), calendar: calendar)
            XCTAssertEqual(score.bedtime, points)
            XCTAssertEqual(score.duration, 15)
        }
    }

    func testSingleNightDebtRoundsOnceAndDistinguishesSmallDeficitsFromMeetingGoal() throws {
        let goal = SleepGoal()
        XCTAssertNil(SleepDebt(newestFirst: [], goal: goal))
        let slight = try XCTUnwrap(SleepDebt(newestFirst: [goal.seconds - 29], goal: goal))
        XCTAssertTrue(slight.hasDeficit)
        XCTAssertEqual(slight.missingMinutes, 0)
        XCTAssertLessThan(slight.completion, 1)
        let combined = try XCTUnwrap(SleepDebt(newestFirst: [goal.seconds - 15, goal.seconds - 15], goal: goal))
        XCTAssertEqual(combined.missingMinutes, 1)
        let exact = try XCTUnwrap(SleepDebt(newestFirst: [goal.seconds - 7200], goal: goal))
        XCTAssertFalse(exact.capped)
        XCTAssertEqual(exact.suggestedMinutes, 540)
        let extreme = try XCTUnwrap(SleepDebt(newestFirst: [.greatestFiniteMagnitude, .leastNonzeroMagnitude], goal: goal))
        XCTAssertEqual(extreme.missingMinutes, 420)
        XCTAssertEqual(extreme.completion, 0.5)
        XCTAssertEqual(SleepGoal(minutes: Int.max).minutes, 420)
    }

    func testSelectedNightCannotBorrowStagesOrAverageFromOutsideWindow() throws {
        let valid = night([segment(.asleepCore, 0, 180)])
        let missing = Array(repeating: night([]), count: 7)
        let data = SleepData(summaries: missing + [valid])
        XCTAssertNil(data.stages)
        XCTAssertNil(SleepDebt(newestFirst: data.debtDurations, goal: SleepGoal()))
        let stages = try XCTUnwrap(SleepStages(newestFirst: [valid] + missing + [valid]))
        XCTAssertTrue(stages.portions.allSatisfy { $0.meanSeconds == nil })
    }
}
