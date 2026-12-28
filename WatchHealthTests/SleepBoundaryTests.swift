import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class SleepBoundaryTests: XCTestCase {
    private var calendar: Calendar {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(secondsFromGMT: 0) ?? local.timeZone
        return local
    }

    private func date(_ minute: Int) -> Date { Date(timeIntervalSince1970: Double(minute) * 60) }

    private func night(_ segments: [(HKCategoryValueSleepAnalysis, Int, Int)], daysAgo: Int = 0) -> SleepSummary {
        let offset = -1440 * daysAgo
        let records = segments.map { stage, start, end in
            SleepSummary.Segment(stage: stage, start: date(offset + start), end: date(offset + end))
        }
        return SleepSummary(segments: records, within: DateInterval(start: date(offset - 360), end: date(offset + 720)))
    }

    func testEarliestSleepSkipsInvalidIntervalsButIncludesUnstagedSleep() {
        let invalid: [SleepSummary.Segment] = [
            .init(stage: .asleepCore, start: date(-90000), end: date(-90000)),
            .init(stage: .asleepDeep, start: date(-85000), end: date(-86000)),
            .init(stage: .asleepREM, start: date(-5000), end: Date(timeIntervalSince1970: .infinity)),
            .init(stage: .awake, start: date(-4800), end: date(-4700)),
            .init(stage: .inBed, start: date(-4500), end: date(-4200)),
            .init(stage: .asleepCore, start: date(900), end: date(950))
        ]
        XCTAssertNil(SleepSummary.firstSleepStart(in: invalid, before: date(900)))
        let recent = SleepSummary.Segment(stage: .asleepCore, start: date(-90), end: date(420))
        XCTAssertEqual(SleepSummary.firstSleepStart(in: invalid + [recent], before: date(900)), recent.start)
        let older = SleepSummary.Segment(stage: .asleepUnspecified, start: date(-3000), end: date(-2900))
        XCTAssertEqual(SleepSummary.firstSleepStart(in: invalid + [recent, older], before: date(900)), older.start)
    }

    func testNoonAndEveningClipsUseWindowLabelsWithoutLosingSleep() throws {
        for boundary in [720, 1080] {
            let sample = SleepSummary.Segment(stage: .asleepCore, start: date(boundary - 10), end: date(boundary + 20))
            let before = DateInterval(start: date(boundary - 360), end: date(boundary))
            let after = DateInterval(start: date(boundary), end: date(boundary + 360))
            let left = SleepSummary(segments: [sample], within: before, forNap: boundary == 1080, asOf: date(1500))
            let right = SleepSummary(segments: [sample], within: after, forNap: boundary == 720, asOf: date(1500))
            let first = try XCTUnwrap(SleepStages(newestFirst: [left]))
            let second = try XCTUnwrap(SleepStages(newestFirst: [right]))
            XCTAssertEqual(first.startLabel, "入睡")
            XCTAssertEqual(first.endLabel, "截至")
            XCTAssertEqual(second.startLabel, "统计起点")
            XCTAssertEqual(second.endLabel, "醒来")
            XCTAssertEqual(left.recordedSleepDuration, 600)
            XCTAssertEqual(right.recordedSleepDuration, 1200)
            XCTAssertNotNil(left.boundaryNote)
            XCTAssertNotNil(right.boundaryNote)
            XCTAssertFalse(left.isOngoing)
            XCTAssertFalse(right.isOngoing)
        }
    }

    func testUnfinishedSleepAtMidnightOrAcrossNoonDefersScoresAndDebt() throws {
        for minute in [10, 730] {
            let now = date(minute)
            let window = try XCTUnwrap(SleepMode.night.windows(for: now, at: now, calendar: calendar).first)
            let sample = SleepSummary.Segment(stage: .asleepDeep, start: date(minute - 20), end: date(minute + 10))
            let summary = SleepSummary(segments: [sample], within: window, asOf: now)
            XCTAssertTrue(summary.isOngoing)
            XCTAssertTrue(summary.boundaryNote?.contains("暂算") == true)
            let nights = [summary, night([(.asleepCore, -60, 300)], daysAgo: 1)]
            let data = SleepData(summaries: nights)
            XCTAssertEqual(data.stages?.endLabel, "截至")
            XCTAssertNil(data.score(goal: SleepGoal(), calendar: calendar))
            XCTAssertNil(data.debt(goal: SleepGoal()))
            let report = RecoveryReport(newestFirst: NightReading.aggregate(nights: nights, hrv: [], heartRate: []))
            XCTAssertNotNil(report.night.seconds)
            XCTAssertNil(report.score)
            XCTAssertNil(report.sleepDifferenceMinutes)
            XCTAssertNil(Dashboard(recovery: report).state(restingRate: 60))
        }
    }

    func testAwakeTailDoesNotFinalizeAnOverlappingNightOrWatchScore() throws {
        let now = date(420)
        let window = DateInterval(start: date(-360), end: now)
        let summary = SleepSummary(segments: [
            .init(stage: .asleepCore, start: date(-60), end: date(435)),
            .init(stage: .awake, start: date(418), end: date(423))
        ], within: window, asOf: now)
        XCTAssertTrue(summary.isOngoing)
        XCTAssertFalse(summary.clippedEnd)
        XCTAssertEqual(summary.asleepDuration, 478 * 60)
        XCTAssertEqual(summary.duration(for: .awake), 120)
        let nights = [summary, night([(.asleepCore, 0, 360)], daysAgo: 1)]
        let data = SleepData(summaries: nights)
        XCTAssertNil(data.score(goal: SleepGoal(), calendar: calendar))
        XCTAssertNil(data.debt(goal: SleepGoal()))
        let report = RecoveryReport(newestFirst: NightReading.aggregate(nights: nights, hrv: [], heartRate: []))
        XCTAssertNil(report.score)
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now, calendar: calendar), access: .requested)
        readings.dashboard = Dashboard(recovery: report)
        for identifier in [HKQuantityTypeIdentifier.stepCount, .restingHeartRate] {
            readings.snapshots[identifier.rawValue] = MetricSnapshot(latest: .empty, today: .empty)
        }
        let snapshot = try XCTUnwrap(WatchSnapshot(readings: readings, access: .requested, at: now, calendar: calendar))
        XCTAssertEqual(snapshot.sleepMinutes, 478)
        XCTAssertNil(snapshot.recoveryScore)
        XCTAssertNil(snapshot.state)
    }

    func testOneVisibleSecondBeforeAwakeTailDefersScoresOnlyWhileSampleIsUnfinished() {
        let now = date(420)
        let window = DateInterval(start: date(-360), end: now)
        let cases: [(visible: TimeInterval, extensionSeconds: TimeInterval, ongoing: Bool)] = [
            (0, 1, false), (1, 0, false), (1, 1, true)
        ]
        for scenario in cases {
            let summary = SleepSummary(segments: [
                .init(stage: .asleepCore, start: date(0), end: date(300)),
                .init(stage: .asleepDeep, start: date(410).addingTimeInterval(-scenario.visible),
                      end: now.addingTimeInterval(scenario.extensionSeconds)),
                .init(stage: .awake, start: date(410), end: date(430))
            ], within: window, asOf: now)
            let data = SleepData(summaries: [summary])
            let (report, _) = Dashboard.aggregateRecovery(sleep: .value([summary]))
            XCTAssertEqual(summary.asleepDuration, 18000 + scenario.visible)
            XCTAssertEqual(summary.duration(for: .awake), 600)
            XCTAssertEqual(summary.isOngoing, scenario.ongoing)
            XCTAssertEqual(data.score(goal: SleepGoal(), calendar: calendar) == nil, scenario.ongoing)
            XCTAssertEqual(data.debt(goal: SleepGoal()) == nil, scenario.ongoing)
            XCTAssertEqual(report.score == nil, scenario.ongoing)
        }
    }

    func testFinishedOrFullyMaskedSleepDoesNotDeferEarlierSleep() {
        let window = DateInterval(start: date(-360), end: date(720))
        let awake = SleepSummary.Segment(stage: .awake, start: date(410), end: date(800))
        let earlier = SleepSummary.Segment(stage: .asleepCore, start: date(-60), end: date(400))
        let covered = SleepSummary.Segment(stage: .asleepCore, start: date(411), end: date(830))
        for segments in [[awake], [awake, covered], [earlier, awake, covered]] {
            XCTAssertFalse(SleepSummary(segments: segments, within: window, asOf: date(730)).isOngoing)
        }
        for end in [720, 725, 730] {
            let segment = SleepSummary.Segment(stage: .asleepDeep, start: date(410), end: date(end))
            XCTAssertFalse(SleepSummary(segments: [segment], within: window, asOf: date(730)).isOngoing)
        }
    }

    func testBedtimeExplanationOnlyUsesWindowStartForClippedOnset() throws {
        let clipped = try XCTUnwrap(SleepData(summaries: [night([(.asleepCore, -380, -330)])]).score(goal: SleepGoal(), calendar: calendar))
        let exact = try XCTUnwrap(SleepData(summaries: [night([(.asleepCore, -360, -330)])]).score(goal: SleepGoal(), calendar: calendar))
        let endOnly = try XCTUnwrap(SleepData(summaries: [night([(.asleepCore, 690, 750)])]).score(goal: SleepGoal(), calendar: calendar))
        XCTAssertEqual(exact.total, clipped.total)
        XCTAssertTrue(clipped.bedtimeBasis.contains("统计起点"))
        XCTAssertEqual(exact.bedtimeBasis, endOnly.bedtimeBasis)
        XCTAssertFalse(exact.bedtimeBasis.contains("代算"))
    }

    func testClippedBedtimeUsesOneExplanationForScorePreviewAndComparison() throws {
        let change = GoalChange(setting: .sleep, goals: DailyGoals())
        let reference = SleepData(summaries: [night([(.asleepCore, -360, -330)], daysAgo: 1)])
        for start in [-380, -360] {
            let selected = SleepData(summaries: [night([(.asleepCore, start, -330)])])
            let score = try XCTUnwrap(selected.score(goal: SleepGoal(), calendar: calendar))
            let preview = change.sleepImpact(data: selected, through: date(0), today: date(0), calendar: calendar)
            let comparison = SleepComparison(selected: .value(selected), reference: .value(reference),
                                             goal: SleepGoal(), calendar: calendar)
            XCTAssertEqual(preview.contains(score.bedtimeBasis), start < -360)
            XCTAssertEqual(comparison.selectedNote, start < -360 ? score.bedtimeBasis : nil)
            XCTAssertNil(comparison.referenceNote)
            XCTAssertEqual(comparison.rows.last?.difference, 0)
        }
    }

    func testPagingStopsAtEarliestWakeDayAndAtTodayEvenAfterRepeatedTaps() {
        let now = date(900)
        var page = SleepSelection(firstSleepStart: date(-4 * 1440 + 1080))
        XCTAssertEqual(page.earliestDay(at: now, calendar: calendar), date(-3 * 1440))
        for _ in 0..<10 { page.move(.previous, at: now, calendar: calendar) }
        XCTAssertEqual(page.day(at: now, calendar: calendar), date(-3 * 1440))
        XCTAssertFalse(page.canMove(.previous, at: now, calendar: calendar))
        XCTAssertTrue(page.canMove(.next, at: now, calendar: calendar))
        for _ in 0..<10 { page.move(.next, at: now, calendar: calendar) }
        XCTAssertEqual(page.day(at: now, calendar: calendar), date(0))
        XCTAssertFalse(page.canMove(.next, at: now, calendar: calendar))
        XCTAssertTrue(page.canMove(.previous, at: now, calendar: calendar))
    }

    func testHistoryStartIncludesDaytimeAndIsNotLimitedByThirtyDayCache() {
        let now = date(900)
        let firstDay = -45 * 1440
        var page = SleepSelection(firstSleepStart: date(firstDay + 1079))
        XCTAssertEqual(page.earliestDay(at: now, calendar: calendar), date(firstDay))
        for _ in 0..<45 { page.move(.previous, at: now, calendar: calendar) }
        XCTAssertEqual(page.day(at: now, calendar: calendar), date(firstDay))
        page.updateHistory(firstSleepStart: date(-1440 + 720), at: now, calendar: calendar)
        XCTAssertEqual(page.day(at: now, calendar: calendar), date(-1440))
        XCTAssertFalse(page.canMove(.previous, at: now, calendar: calendar))
        page.returnToToday()
        XCTAssertEqual(page.day(at: now, calendar: calendar), date(0))
        XCTAssertTrue(page.canMove(.previous, at: now, calendar: calendar))
        XCTAssertEqual(page.day(at: date(1500), calendar: calendar), date(1440))
    }

    func testNoHistoryOnlyLastNightOrInvalidStartDisablesBothDirections() {
        let starts: [Date?] = [nil, date(-360), date(-1), date(0), date(3000), Date(timeIntervalSince1970: .nan)]
        for first in starts {
            var page = SleepSelection(firstSleepStart: first)
            for direction in [SleepSelection.Direction.previous, .next] {
                XCTAssertFalse(page.canMove(direction, at: date(900), calendar: calendar))
                page.move(direction, at: date(900), calendar: calendar)
                XCTAssertEqual(page.day(at: date(900), calendar: calendar), date(0))
            }
        }
    }

    func testMissingNapDoesNotBorrowAnOlderNapOrProduceNightlyMetrics() throws {
        let windows = SleepMode.nap.windows(for: date(0), at: date(1080), calendar: calendar)
        let current = try XCTUnwrap(windows.first)
        let prior = try XCTUnwrap(windows.dropFirst().first)
        let oldNap = SleepSummary(segments: [.init(stage: .asleepCore, start: prior.start, end: prior.end)],
                                  within: prior, forNap: true)
        let empty = SleepSummary(segments: [.init(stage: .inBed, start: current.start, end: current.end),
                                            .init(stage: .awake, start: current.start, end: current.end)],
                                 within: current, forNap: true)
        let absent = SleepData(summaries: [empty, oldNap], mode: .nap)
        XCTAssertNil(absent.stages)
        XCTAssertFalse(absent.hasUnstagedSleep)
        let reason = SleepEmptyState(result: .value(absent), mode: .nap, day: date(0), at: date(1080), calendar: calendar)
        XCTAssertEqual(reason, .awakeOnly)
        XCTAssertFalse(reason.suggestsAccessCheck)
        XCTAssertEqual(SleepEmptyState.noRecords.message(mode: .nap), "这一天暂无可读的小憩记录。")
        let present = SleepData(summaries: [oldNap], mode: .nap)
        XCTAssertNotNil(present.stages)
        for data in [absent, present, SleepData(summaries: [], mode: .nap)] {
            XCTAssertNil(data.score(goal: SleepGoal(), calendar: calendar))
            XCTAssertNil(SleepDebt(newestFirst: data.debtDurations, goal: SleepGoal()))
        }
        XCTAssertTrue(SleepMode.nap.emptyMessage(hasUnstagedSleep: true).contains("没有分期"))
    }

    func testNoSleepProducesNoStageSharesScoreOrDebt() {
        let empty = night([])
        let ignored = night([(.inBed, -120, 420), (.awake, 0, 30), (.asleepUnspecified, 30, 420)])
        let cases: [[SleepSummary]] = [[], [empty], [ignored], Array(repeating: empty, count: 7)]
        for summaries in cases {
            let data = SleepData(summaries: summaries)
            XCTAssertNil(data.stages)
            XCTAssertNil(data.score(goal: SleepGoal(), calendar: calendar))
            XCTAssertNil(SleepDebt(newestFirst: data.debtDurations, goal: SleepGoal()))
        }
    }

    func testMissingCurrentNightLeavesOnlyHistoricalDebtAndTrend() throws {
        let prior = night([(.asleepCore, -60, 300)], daysAgo: 1)
        for current in [night([]), night([(.awake, 0, 10)]), night([(.inBed, -60, 420), (.asleepUnspecified, 0, 360)])] {
            let nights = [current, prior]
            XCTAssertNil(current.recordedSleepDuration)
            let data = SleepData(summaries: nights)
            XCTAssertNil(data.stages)
            XCTAssertNil(data.score(goal: SleepGoal(), calendar: calendar))
            let debt = try XCTUnwrap(SleepDebt(newestFirst: data.debtDurations, goal: SleepGoal()))
            XCTAssertEqual(debt.recordedNights, 1)
            XCTAssertEqual(debt.missingMinutes, 60)
            let readings = NightReading.aggregate(nights: nights, hrv: [.init(date: date(0), value: 55)], heartRate: [])
            XCTAssertNil(RecoveryReport(newestFirst: readings).score)
            let history = AnalysisHistory(at: date(900), calendar: calendar, nights: nights)
            XCTAssertEqual(history.series(.sleep, in: .week).dailyValues, [nil, nil, nil, nil, nil, 6, nil])
        }
    }

    func testSharedSleepAndDistinctNightlyAndDailyVariabilityInputs() throws {
        let current = night([(.asleepCore, -120, 300), (.asleepDeep, -90, -30), (.asleepREM, 0, 60),
                             (.awake, 120, 150), (.asleepUnspecified, 300, 420)])
        let prior = (1...3).map { night([(.asleepCore, -120, 300)], daysAgo: $0) }
        let nights = [current] + prior
        let days = (0...3).map { date(-1440 * $0) }
        let variability = days.map { TimedReading(date: $0, value: $0 == days[0] ? 55 : 50) }
        let pulse = days.map { TimedReading(date: $0, value: $0 == days[0] ? 58 : 60) }
        let ignored = [TimedReading(date: date(120), value: 999), TimedReading(date: date(300), value: 999)]
        let records = NightReading.aggregate(nights: nights, hrv: variability + ignored, heartRate: pulse + ignored)
        let report = RecoveryReport(newestFirst: records)
        XCTAssertEqual(report.night.seconds, 23_400)
        XCTAssertEqual(report.score, 82)
        XCTAssertEqual(DailyState(hrvChange: report.hrvChange, restingRate: 60, baseline: 60), .great)
        let data = SleepData(summaries: nights)
        XCTAssertEqual(data.score(goal: SleepGoal(), calendar: calendar)?.total, 88)
        XCTAssertEqual(SleepDebt(newestFirst: data.debtDurations, goal: SleepGoal())?.missingMinutes, 30)
        let daily = days.map { day in
            MetricTrend.Point(day: day, value: day == days[0] ? 45 : 50, minimum: nil, maximum: nil, series: 0)
        }
        let history = AnalysisHistory(at: date(900), calendar: calendar, daily: [.variability: daily], nights: nights)
        XCTAssertEqual(history.series(.sleep, in: .week).points.map(\.value), [7, 7, 7, 6.5])
        XCTAssertEqual(history.series(.stress, in: .week).points.map(\.value), [60])
    }

    func testOneCrossMidnightNightUsesSameDurationsForSharesScoreAndDebt() throws {
        let summary = night([(.asleepCore, -120, 0), (.asleepREM, 0, 30), (.awake, 30, 60),
                             (.asleepDeep, 60, 180), (.asleepCore, 180, 300)])
        let data = SleepData(summaries: [summary])
        let stages = try XCTUnwrap(data.stages)
        XCTAssertEqual(stages.span, DateInterval(start: date(-120), end: date(300)))
        XCTAssertEqual(stages.summary.asleepDuration, 390 * 60)
        for (portion, minutes) in zip(stages.portions, [30.0, 30, 240, 120]) {
            XCTAssertEqual(portion.share, minutes / 420, accuracy: 1e-12)
            XCTAssertNil(portion.meanSeconds)
            XCTAssertNil(portion.differenceMinutes)
        }
        XCTAssertEqual(stages.portions.map(\.displayPercent), [7, 7, 57, 29])
        let score = try XCTUnwrap(data.score(goal: SleepGoal(), calendar: calendar))
        XCTAssertEqual([score.duration, score.bedtime, score.interruptions, score.total], [46, 30, 12, 88])
        let debt = try XCTUnwrap(SleepDebt(newestFirst: data.debtDurations, goal: SleepGoal()))
        XCTAssertEqual(debt.recordedNights, 1)
        XCTAssertEqual(debt.missingMinutes, 30)
        XCTAssertEqual(debt.suggestedMinutes, 450)
        XCTAssertEqual(debt.completion, 390.0 / 420, accuracy: 1e-12)
    }

    func testWholePercentagesSumToOneHundredWithoutAssigningTimeToMissingStages() throws {
        let thirds = night([(.asleepREM, 0, 1), (.asleepCore, 2, 3), (.asleepDeep, 4, 5)])
        let cases: [(SleepSummary, [Int])] = [
            (thirds, [0, 34, 33, 33]),
            (night([(.asleepCore, 0, 1)]), [0, 0, 100, 0]),
            (night([(.awake, 0, 1), (.asleepREM, 1, 2), (.asleepCore, 2, 8)]), [13, 12, 75, 0]),
            (night([(.awake, -360, 719), (.asleepDeep, 719, 720)]), [100, 0, 0, 0])
        ]
        for (summary, expected) in cases {
            let portions = try XCTUnwrap(SleepStages(newestFirst: [summary])).portions
            XCTAssertEqual(portions.map(\.displayPercent), expected)
            XCTAssertEqual(portions.reduce(0) { $0 + $1.displayPercent }, 100)
            XCTAssertEqual(portions.reduce(0) { $0 + $1.share }, 1, accuracy: 1e-12)
            XCTAssertTrue(portions.allSatisfy { $0.share.isFinite && (0...1).contains($0.share) })
        }
    }

    func testSevenPriorNightsHaveEqualWeightAndIgnoreTheEighthNight() throws {
        let current = night([(.asleepCore, -60, 10), (.asleepDeep, 10, 17)])
        var summaries = [current]
        for index in 1...7 {
            var segments: [(HKCategoryValueSleepAnalysis, Int, Int)] = [(.asleepCore, 0, 10 * index)]
            if index == 1 || index == 7 { segments.append((.asleepDeep, 100, 107)) }
            summaries.append(night(segments, daysAgo: index))
        }
        summaries.append(night([(.asleepDeep, -360, 720)], daysAgo: 8))
        let stages = try XCTUnwrap(SleepStages(newestFirst: summaries))
        XCTAssertEqual(stages.portions.map(\.meanSeconds), [0, 0, 2400, 120])
        XCTAssertEqual(stages.portions.map(\.differenceMinutes), [0, 0, 30, 5])
    }

    func testOnlyOneValidHistoricalNightIsNotDividedBySeven() throws {
        let current = night([(.asleepCore, -60, 0)])
        let prior = night([(.asleepCore, 0, 120), (.asleepREM, 120, 135)], daysAgo: 7)
        let summaries = [current] + Array(repeating: night([]), count: 6) + [prior]
        let stages = try XCTUnwrap(SleepStages(newestFirst: summaries))
        XCTAssertEqual(stages.portions.map(\.differenceMinutes), [0, -15, -60, 0])
        let data = SleepData(summaries: summaries)
        let debt = try XCTUnwrap(SleepDebt(newestFirst: data.debtDurations, goal: SleepGoal()))
        XCTAssertEqual(debt.recordedNights, 1)
        XCTAssertEqual(debt.missingMinutes, 360)
    }

    func testScoreLimitsAndInterruptionsAtFiveMinuteBoundary() throws {
        let full = night([(.asleepCore, -120, 420)])
        let perfect = try XCTUnwrap(SleepData(summaries: [full]).score(goal: SleepGoal(), calendar: calendar))
        XCTAssertEqual(perfect.total, 100)
        let cases: [(TimeInterval, Int)] = [(299, 18), (300, 17), (5400, 0), (7200, 0)]
        for (seconds, expected) in cases {
            let awake = SleepSummary.Segment(stage: .awake, start: date(0), end: date(0).addingTimeInterval(seconds))
            let summary = SleepSummary(segments: full.segments + [awake], within: DateInterval(start: date(-120), end: date(420)))
            let score = try XCTUnwrap(SleepData(summaries: [summary]).score(goal: SleepGoal(), calendar: calendar))
            XCTAssertEqual(score.interruptions, expected)
            XCTAssertEqual(score.total, score.duration + score.bedtime + expected)
            XCTAssertTrue((0...100).contains(score.total))
        }
    }

    func testAllGoalsBoundSevenNightDebtAndPreserveTinyAmountsOfSleep() throws {
        for minutes in SleepGoal.choices {
            let goal = SleepGoal(minutes: minutes)
            let tiny = try XCTUnwrap(SleepDebt(newestFirst: [1e-13], goal: goal))
            XCTAssertGreaterThan(tiny.completion, 0)
            let debt = try XCTUnwrap(SleepDebt(newestFirst: Array(repeating: 1, count: 7), goal: goal))
            XCTAssertEqual(debt.recordedNights, 7)
            XCTAssertEqual(debt.missingMinutes, 7 * minutes)
            XCTAssertEqual(debt.suggestedMinutes, 540)
            XCTAssertTrue(debt.capped)
            XCTAssertTrue((0...1).contains(debt.completion))
            let over = try XCTUnwrap(SleepDebt(newestFirst: [.greatestFiniteMagnitude], goal: goal))
            XCTAssertEqual(over.suggestedMinutes, minutes)
            XCTAssertEqual(over.completion, 1)
            XCTAssertFalse(over.hasDeficit)
        }
    }
}
