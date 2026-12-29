import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class AnalysisInsightsTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private func day(_ offset: Int) -> Date { Date(timeIntervalSince1970: Double(offset) * 86400) }

    private func point(_ offset: Int, _ value: Double) -> MetricTrend.Point {
        MetricTrend.Point(day: day(offset), value: value, minimum: nil, maximum: nil, series: 0)
    }

    private func insights(_ history: AnalysisHistory, period: TrendPeriod = .week) -> AnalysisInsights {
        AnalysisInsights(history: history, period: period, goal: SleepGoal(minutes: 420))
    }

    private func trend(_ history: AnalysisHistory, selection: AnalysisSelection,
                       access: HealthAccess = .requested) -> AnalysisTrend {
        AnalysisTrend(selection: selection, history: history, access: access, needsAccessGuide: false,
                      at: day(0), calendar: calendar)
    }

    func testEmptyAndOneOrTwoDaysProduceNoHighlightsOrNotices() {
        var selection = AnalysisSelection()
        selection.metric = .exercise
        for count in 0...2 {
            let input = Array([point(-1, 10), point(0, 90)].suffix(count))
            let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: input])
            let report = insights(history)
            XCTAssertTrue(report.highlights.isEmpty)
            XCTAssertTrue(report.emptyMessage?.contains("3 天") == true)
            XCTAssertNil(report.debt)
            XCTAssertNil(trend(history, selection: selection).notice)
        }
    }

    func testLargestRelativeDifferencesWinAcrossUnitsAndTiesUseMetricOrder() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .resting: [point(-6, 60), point(-3, 60), point(-1, 90)],
            .exercise: [point(-4, 20), point(-3, 20), point(0, 10)],
            .daylight: [point(-2, 80), point(-1, 80), point(0, 120)],
            .variability: [point(-2, 100), point(-1, 100), point(0, 110)]
        ])
        let report = insights(history)
        XCTAssertNil(report.emptyMessage)
        XCTAssertEqual(report.highlights.map(\.metric), [.resting, .exercise])
        XCTAssertEqual(report.highlights.map(\.day), [day(-1), day(0)])
        XCTAssertEqual(report.highlights.map(\.recorded), [3, 3])
        XCTAssertEqual(report.highlights.map(\.difference), [30, -10])
        XCTAssertEqual(report.highlights.map(\.relativeMagnitude), [0.5, 0.5])
        XCTAssertTrue(history.series(.stress, in: .week).points.isEmpty)
    }

    func testRealZeroCanBeLatestHighlightButZeroMedianIsNotRanked() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-6, 30), point(-4, 40), point(0, 0)],
            .daylight: [point(-2, 0), point(-1, 0), point(0, 60)]
        ])
        let report = insights(history)
        XCTAssertEqual(report.highlights.map(\.metric), [.exercise])
        XCTAssertEqual(report.highlights.first?.differenceLabel, "低于本期中位数 30 分钟")
        var selection = AnalysisSelection()
        for metric in [AnalysisMetric.exercise, .daylight] {
            selection.metric = metric
            XCTAssertNil(trend(history, selection: selection).notice)
        }
    }

    func testPeriodSwitchRecomputesRankingAndNoticeAgainstSelectedWindow() {
        let older = (-12 ... -8).map { point($0, 60) }
        let recent = [point(-6, 30), point(-2, 30), point(0, 60)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: older + recent])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        XCTAssertEqual(insights(history).highlights.first?.median, 30)
        XCTAssertEqual(trend(history, selection: selection).notice?.difference, 30)
        selection.period = .month
        XCTAssertNil(trend(history, selection: selection).notice)
        XCTAssertTrue(insights(history, period: .month).highlights.isEmpty)
        XCTAssertEqual(history.series(.exercise, in: .month).median, 60)
    }

    func testCompletenessCountsBlockedIndicatorsSeparatelyFromDailyGaps() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(0, 20)], .daylight: [point(0, 0)], .variability: [point(0, 60)]
        ], failed: [.variability, .exercise], pending: [.exercise, .sleep])
        let report = insights(history)
        XCTAssertEqual(report.failed, [.stress, .variability])
        XCTAssertEqual(report.pending, [.sleep, .exercise])
        var selection = AnalysisSelection()
        for metric in AnalysisMetric.allCases {
            selection.metric = metric
            let completeness = try XCTUnwrap(trend(history, selection: selection).completeness)
            XCTAssertEqual(completeness.failedCount, report.failed.count)
            XCTAssertEqual(completeness.pendingCount, report.pending.count)
            XCTAssertEqual(completeness.status, "全部 6 项分析指标：读取失败 2 项，待授权 2 项。")
            switch metric {
            case .stress, .variability:
                XCTAssertEqual(completeness.coverage, .failed)
                XCTAssertTrue(completeness.summary.contains("读取失败"))
            case .exercise, .sleep:
                XCTAssertEqual(completeness.coverage, .pending)
                XCTAssertTrue(completeness.summary.contains("待授权"))
            case .resting: XCTAssertEqual(completeness.coverage, .days(valid: 0, missing: 7))
            case .daylight: XCTAssertEqual(completeness.coverage, .days(valid: 1, missing: 6))
            }
        }
    }

    func testBlockedInsightsDoNotAttributeMissingComparisonsToTooFewDays() {
        let sources: Set<AnalysisMetric> = [.variability, .resting, .sleep, .exercise, .daylight]
        let failures: [Set<AnalysisMetric>] = [[], [.variability, .exercise], sources]
        for failed in failures {
            let history = AnalysisHistory(at: day(0), calendar: calendar, failed: failed, pending: sources.subtracting(failed))
            let report = insights(history)
            XCTAssertEqual(report.emptyMessage, "本次没有可读取的分析指标，暂时无法比较。")
            XCTAssertEqual(report.failed.count + report.pending.count, AnalysisMetric.allCases.count)
            XCTAssertTrue(report.highlights.isEmpty)
            XCTAssertNil(report.debt)
        }
    }

    func testOneReadableEmptyMetricIsNotAnAllBlockedPeriod() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, failed: [.variability, .resting],
                                      pending: [.sleep, .exercise])
        let report = insights(history)
        XCTAssertEqual(report.failed, [.stress, .variability, .resting])
        XCTAssertEqual(report.pending, [.sleep, .exercise])
        XCTAssertEqual(report.emptyMessage, "暂无可比较的指标，每项至少需要 3 天有效记录。")
        var selection = AnalysisSelection()
        selection.metric = .daylight
        let result = trend(history, selection: selection)
        let completeness = try XCTUnwrap(result.completeness)
        XCTAssertEqual(completeness.coverage, .days(valid: 0, missing: 7))
        XCTAssertEqual(completeness.status, "全部 6 项分析指标：读取失败 3 项，待授权 2 项。")
        XCTAssertEqual(result.message, "近 7 天暂无可读记录")
    }

    func testCompletenessNeverReusesPreviousDayOrBlockedHistory() {
        let previous = AnalysisHistory(at: day(-1), calendar: calendar, failed: [.sleep])
        let current = AnalysisHistory(at: day(0), calendar: calendar, pending: [.exercise])
        let selection = AnalysisSelection()
        XCTAssertNil(trend(previous, selection: selection).completeness)
        for access in [HealthAccess.checking, .unavailable, .failed, .needsRequest] {
            let result = trend(current, selection: selection, access: access)
            XCTAssertNil(result.completeness)
            if access == .failed { XCTAssertTrue(result.message?.contains("权限检查失败") == true) }
        }
    }

    func testDebtUsesSevenWakeDaysEvenInMonthAndRecalculatesWithoutCountingGaps() throws {
        func night(_ offset: Int, hours: Double) -> SleepSummary {
            let wake = day(offset).addingTimeInterval(5 * 3600)
            let interval = DateInterval(start: day(offset).addingTimeInterval(-6 * 3600), end: day(offset).addingTimeInterval(12 * 3600))
            let segment = SleepSummary.Segment(stage: .asleepCore, start: wake.addingTimeInterval(-hours * 3600), end: wake)
            return SleepSummary(segments: [segment], within: interval)
        }
        let nights = [night(-7, hours: 3), night(-6, hours: 6), night(0, hours: 8)]
        let now = day(0).addingTimeInterval(12 * 3600)
        let history = AnalysisHistory(at: now, calendar: calendar, nights: nights)
        for period in TrendPeriod.allCases {
            let debt = try XCTUnwrap(insights(history, period: period).debt)
            XCTAssertEqual(debt.recordedNights, 2)
            XCTAssertEqual(debt.missingLabel, "60 分钟")
            var selection = AnalysisSelection()
            selection.metric = .sleep
            selection.period = period
            let result = AnalysisTrend(selection: selection, history: history, access: .requested,
                                       needsAccessGuide: false, at: now, calendar: calendar)
            let completeness = try XCTUnwrap(result.completeness)
            let count = period == .week ? 2 : 3
            XCTAssertEqual(completeness.coverage, .days(valid: count, missing: period.rawValue - count))
        }
        XCTAssertEqual(history.debt(goal: SleepGoal(minutes: 480))?.missingMinutes, 120)
        XCTAssertEqual(history.series(.sleep, in: .week).points.map(\.day), [day(-6), day(0)])
        let failed = AnalysisHistory(at: now, calendar: calendar, nights: nights, failed: [.sleep])
        XCTAssertNil(insights(failed).debt)
    }

    func testOngoingSleepNeverTriggersEarlyDebtOrChangeNotice() {
        let now = day(0).addingTimeInterval(4 * 3600)
        let windows = SleepSummary.windows(at: now, count: 3, calendar: calendar)
        let nights = windows.map { interval -> SleepSummary in
            let start = calendar.startOfDay(for: interval.end)
            let segment = SleepSummary.Segment(stage: .asleepDeep, start: start, end: start.addingTimeInterval(7 * 3600))
            return SleepSummary(segments: [segment], within: interval, asOf: now)
        }
        let history = AnalysisHistory(at: now, calendar: calendar, nights: nights)
        var selection = AnalysisSelection()
        selection.metric = .sleep
        XCTAssertTrue(history.sleepOngoing)
        XCTAssertEqual(history.series(.sleep, in: .week).points.map(\.value), [7, 7, 4])
        XCTAssertNil(insights(history).debt)
        XCTAssertTrue(insights(history).highlights.isEmpty)
        XCTAssertTrue(insights(history).emptyMessage?.contains("仍在记录") == true)
        XCTAssertFalse(insights(history).emptyMessage?.contains("至少需要") == true)
        XCTAssertNil(trend(history, selection: selection).notice)
    }

    func testDeferredSleepReasonUsesSelectedPeriodAndNeverSuppressesOtherHighlights() {
        let now = day(0).addingTimeInterval(4 * 3600)
        let windows = SleepSummary.windows(at: now, count: 8, calendar: calendar)
        let nights = windows.enumerated().compactMap { index, window -> SleepSummary? in
            guard index == 0 || index == 1 || index == 7 else { return nil }
            let start = calendar.startOfDay(for: window.end)
            let segment = SleepSummary.Segment(stage: .asleepCore, start: start, end: start.addingTimeInterval(7 * 3600))
            return SleepSummary(segments: [segment], within: window, asOf: now)
        }
        let sleepOnly = AnalysisHistory(at: now, calendar: calendar, nights: nights)
        XCTAssertEqual(sleepOnly.series(.sleep, in: .week).points.map(\.value), [7, 4])
        XCTAssertEqual(sleepOnly.series(.sleep, in: .month).points.map(\.value), [7, 7, 4])
        XCTAssertTrue(insights(sleepOnly).emptyMessage?.contains("至少需要 3 天") == true)
        XCTAssertTrue(insights(sleepOnly, period: .month).emptyMessage?.contains("暂不参与排名") == true)
        let exercise = [point(-2, 30), point(-1, 30), point(0, 60)]
        let mixed = AnalysisHistory(at: now, calendar: calendar, daily: [.exercise: exercise], nights: nights)
        for period in [TrendPeriod.week, .month] {
            let report = insights(mixed, period: period)
            XCTAssertNil(report.emptyMessage)
            XCTAssertNil(report.debt)
            XCTAssertEqual(report.highlights.map(\.metric), [.exercise])
            XCTAssertEqual(report.highlights.first?.difference, 30)
        }
    }

    func testOngoingSleepOnlyDefersCurrentRowComparisonInBothPeriods() throws {
        let now = day(0).addingTimeInterval(4 * 3600)
        for ongoing in [true, false] {
            let windows = SleepSummary.windows(at: now, count: 3, calendar: calendar)
            let nights = windows.map { interval -> SleepSummary in
                let start = calendar.startOfDay(for: interval.end)
                let end = !ongoing && start == day(0) ? now : start.addingTimeInterval(7 * 3600)
                return SleepSummary(segments: [.init(stage: .asleepDeep, start: start, end: end)], within: interval, asOf: now)
            }
            let history = AnalysisHistory(at: now, calendar: calendar, nights: nights)
            for period in [TrendPeriod.week, .month] {
                var selection = AnalysisSelection()
                selection.metric = .sleep
                selection.period = period
                let readings = trend(history, selection: selection).readings(goals: DailyGoals())
                XCTAssertEqual(readings.recorded, 3)
                XCTAssertEqual(readings.median, 7)
                XCTAssertEqual(readings.selection(day(-1))?.difference, 0)
                for row in [readings.selection(nil), readings.rows.last] {
                    let today = try XCTUnwrap(row)
                    XCTAssertEqual(today.value, 4)
                    XCTAssertEqual(today.difference, ongoing ? nil : -3)
                    XCTAssertEqual(today.detail?.contains("暂不比较"), ongoing)
                }
            }
        }
    }

    func testUnfinishedSleepSpanningTwoWakeDaysIsProvisionalOnBothAndExcludedFromSharing() throws {
        let now = day(0).addingTimeInterval(4 * 3600)
        let windows = SleepSummary.windows(at: now, count: 4, calendar: calendar)
        let segments: [SleepSummary.Segment] = [
            .init(stage: .asleepCore, start: day(-1).addingTimeInterval(4 * 3600), end: now.addingTimeInterval(60)),
            .init(stage: .asleepCore, start: day(-2), end: day(-2).addingTimeInterval(6 * 3600)),
            .init(stage: .asleepCore, start: day(-3), end: day(-3).addingTimeInterval(6 * 3600))
        ]
        let nights = windows.map { SleepSummary(segments: segments, within: $0, asOf: now) }
        let history = AnalysisHistory(at: now, calendar: calendar, daily: [.exercise: [point(-1, 0)]], nights: nights)
        var selection = AnalysisSelection()
        selection.metric = .sleep
        let readings = trend(history, selection: selection).readings(goals: DailyGoals())
        XCTAssertEqual(readings.rows.compactMap(\.value), [6, 6, 8, 10])
        for offset in [-1, 0] {
            let row = try XCTUnwrap(readings.selection(day(offset)))
            XCTAssertEqual(row.day, day(offset))
            XCTAssertNil(row.difference)
            XCTAssertTrue(row.detail?.contains("暂不比较") == true)
        }
        let weekly = try XCTUnwrap(WeeklyReport.row(for: .sleep, history: history))
        XCTAssertEqual(weekly.days, 2)
        XCTAssertEqual(weekly.median, 6)
        XCTAssertEqual(WeeklyReport.row(for: .exercise, history: history)?.median, 0)

        let current = try XCTUnwrap(windows.first)
        let masked = segments + [SleepSummary.Segment(stage: .awake, start: current.start, end: now)]
        let maskedNights = windows.map { SleepSummary(segments: masked, within: $0, asOf: now) }
        let earlier = AnalysisHistory(at: now, calendar: calendar, nights: maskedNights)
        XCTAssertFalse(earlier.sleepOngoing)
        XCTAssertEqual(earlier.series(.sleep, in: .week).points.map(\.value), [6, 6, 8])
        XCTAssertTrue(insights(earlier).highlights.isEmpty)
        XCTAssertTrue(insights(earlier).emptyMessage?.contains("暂不参与排名") == true)
        XCTAssertTrue(insights(earlier, period: .month).emptyMessage?.contains("暂不参与排名") == true)
        XCTAssertEqual(WeeklyReport.row(for: .sleep, history: earlier), weekly)
    }

    func testShortNoticesKeepDirectionPrecisionAndRelativeThresholds() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .variability: [point(-2, 50), point(-1, 50), point(0, 39.75)],
            .resting: [point(-2, 60), point(-1, 60), point(0, 66.5)]
        ])
        var selection = AnalysisSelection()
        selection.metric = .variability
        let lower = try XCTUnwrap(trend(history, selection: selection).noticeSummary)
        XCTAssertEqual(lower, "今日低于本期中位数 10.25 毫秒，已达阈值（20%）。")
        selection.metric = .resting
        let higher = try XCTUnwrap(trend(history, selection: selection).noticeSummary)
        XCTAssertEqual(higher, "今日高于本期中位数 6.5 次/分，已达阈值（10%）。")
        XCTAssertLessThanOrEqual(max(lower.count, higher.count), 32)
    }

    func testShortNoticesKeepScoreAndMinuteThresholdsSeparateFromRules() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .variability: (-5 ... -1).map { point($0, 50) } + [point(0, 40)],
            .exercise: [point(-2, 30), point(-1, 30), point(0, 75)],
            .daylight: [point(-2, 80), point(-1, 80), point(0, 40)]
        ])
        let cases: [(AnalysisMetric, String)] = [
            (.stress, "今日高于本期中位数 20 分，已达阈值（10 分）。"),
            (.exercise, "今日高于本期中位数 45 分钟，已达阈值（30 分钟）。"),
            (.daylight, "今日低于本期中位数 40 分钟，已达阈值（30 分钟）。")
        ]
        var selection = AnalysisSelection()
        selection.period = .month
        for (metric, expected) in cases {
            selection.metric = metric
            let report = trend(history, selection: selection)
            let summary = try XCTUnwrap(report.noticeSummary)
            XCTAssertEqual(summary, expected)
            XCTAssertLessThanOrEqual(summary.count, 32)
            XCTAssertTrue(report.noticeRule.contains("近 30 天（含今天）至少 3 天有效"))
            XCTAssertTrue(report.noticeRule.contains("零值计入统计，不触发提示"))
            XCTAssertTrue(report.noticeRule.contains("仅供个人趋势参考"))
        }
    }

    func testShortNoticeNeverReusesDismissedOrEarlierReadings() {
        let input = [point(-3, 30), point(-2, 30), point(0, 60)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: input])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        XCTAssertNotNil(trend(history, selection: selection).noticeSummary)
        selection.dismissedNoticeDay = day(0)
        XCTAssertNil(trend(history, selection: selection).noticeSummary)
        selection.dismissedNoticeDay = nil
        let earlier = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-3, 30), point(-2, 30), point(-1, 60)]
        ])
        XCTAssertNil(trend(earlier, selection: selection).noticeSummary)
        XCTAssertEqual(insights(earlier).highlights.first?.differenceLabel, "高于本期中位数 30 分钟")
    }

    func testNoticeExplanationDescribesTodayAndPositiveValuesEvenWithoutNotice() {
        let note = AnalysisComparison.noticeRule(for: .exercise)
        for term in ["今日值", "中位数", "均为正", "30 分钟", "零值", "3 天"] {
            XCTAssertTrue(note.contains(term))
        }
        XCTAssertTrue(AnalysisComparison.noticeRule(for: .sleep).contains("仍在记录"))
        XCTAssertTrue(AnalysisComparison.noticeRule(for: .variability).contains("20%"))
    }

    func testNoticeReasonsSeparateAbsentTodayFromTooFewDaysAndUnavailableHistory() {
        var selection = AnalysisSelection()
        selection.metric = .exercise
        let partial = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: [point(-1, 40), point(0, 90)]])
        let missing = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: [point(-3, 40), point(-2, 40), point(-1, 90)]])
        XCTAssertTrue(trend(partial, selection: selection).noticeReason?.contains("只有 2 天") == true)
        XCTAssertTrue(trend(missing, selection: selection).noticeReason?.contains("今天无有效读数") == true)
        for history in [AnalysisHistory(at: day(0), calendar: calendar),
                        AnalysisHistory(at: day(0), calendar: calendar, pending: [.exercise]),
                        AnalysisHistory(at: day(0), calendar: calendar, failed: [.exercise])] {
            let report = trend(history, selection: selection)
            XCTAssertNotNil(report.message)
            XCTAssertNil(report.noticeReason)
            XCTAssertNil(report.notice)
        }
        XCTAssertNil(trend(partial, selection: selection, access: .failed).noticeReason)
    }

    func testZeroMedianAndZeroTodayExplainDifferentReasonsWhileCountingBothAsRecords() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-2, 40), point(-1, 40), point(0, 0)],
            .daylight: [point(-2, 0), point(-1, 0), point(0, 40)]
        ], failed: [.resting])
        var selection = AnalysisSelection()
        for metric in [AnalysisMetric.exercise, .daylight] {
            selection.metric = metric
            let report = trend(history, selection: selection)
            XCTAssertEqual(report.series.points.count, 3)
            XCTAssertNil(report.notice)
            let reason = metric == .exercise ? "今日值为零" : "中位数为零"
            XCTAssertTrue(report.noticeReason?.contains(reason) == true)
        }
    }

    func testNoticeUsesRawMinutesNearThresholdAndExplainsDismissalWithoutChangingHighlights() {
        var selection = AnalysisSelection()
        selection.metric = .exercise
        func history(_ today: Double) -> AnalysisHistory {
            AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: [point(-2, 45), point(-1, 45), point(0, today)]])
        }
        let almost = trend(history(74.999), selection: selection)
        XCTAssertEqual(MetricFormatter.trendNumber(almost.series.points.last?.value), "75")
        XCTAssertNil(almost.notice)
        XCTAssertTrue(almost.noticeReason?.contains("未达到 30 分钟") == true)
        let exact = trend(history(75), selection: selection)
        XCTAssertEqual(exact.notice?.difference, 30)
        XCTAssertNil(exact.noticeReason)
        selection.dismissedNoticeDay = day(0)
        let dismissed = trend(history(75), selection: selection)
        XCTAssertNil(dismissed.notice)
        XCTAssertTrue(dismissed.noticeReason?.contains("已关闭") == true)
        XCTAssertEqual(insights(history(75)).highlights.first?.difference, 30)
        XCTAssertTrue(dismissed.noticeRule.contains("近 7 天"))
        selection.period = .month
        XCTAssertTrue(trend(history(75), selection: selection).noticeRule.contains("近 30 天"))
        XCTAssertNotNil(trend(history(75), selection: selection).notice)
    }

    func testOneSecondAtCrossMidnightSleepThresholdAndOngoingAwakeTail() throws {
        let now = day(0).addingTimeInterval(5 * 3600)
        let windows = SleepSummary.windows(at: now, count: 3, calendar: calendar)
        func history(seconds: TimeInterval, ongoing: Bool) -> AnalysisHistory {
            let nights = windows.enumerated().map { index, window -> SleepSummary in
                let end = calendar.startOfDay(for: window.end).addingTimeInterval(5 * 3600)
                let current = index == 0
                let start = end.addingTimeInterval(current ? -seconds : -7 * 3600)
                var segments = [SleepSummary.Segment(stage: .asleepCore, start: start,
                                                     end: current && ongoing ? end.addingTimeInterval(120) : end)]
                if current && ongoing {
                    segments.append(.init(stage: .awake, start: end.addingTimeInterval(-60), end: end.addingTimeInterval(60)))
                }
                return SleepSummary(segments: segments, within: window, asOf: now)
            }
            return AnalysisHistory(at: now, calendar: calendar, nights: nights)
        }
        var selection = AnalysisSelection()
        selection.metric = .sleep
        let justInside = trend(history(seconds: 21601, ongoing: false), selection: selection)
        XCTAssertNil(justInside.notice)
        XCTAssertTrue(justInside.noticeReason?.contains("60 分钟") == true)
        let exact = trend(history(seconds: 21600, ongoing: false), selection: selection)
        XCTAssertEqual(exact.notice?.difference, -1)
        XCTAssertEqual(exact.noticeSummary, "今日低于本期中位数 1 小时，已达阈值（60 分钟）。")
        let active = history(seconds: 21600, ongoing: true)
        let report = trend(active, selection: selection)
        XCTAssertNil(report.notice)
        XCTAssertNil(report.noticeSummary)
        XCTAssertTrue(report.noticeReason?.contains("仍在记录") == true)
        XCTAssertEqual(report.series.points.count, 3)
        XCTAssertNil(report.readings(goals: DailyGoals()).rows.last?.difference)
        let weekly = try XCTUnwrap(WeeklyReport(history: active, selected: [.sleep], calendar: calendar))
        XCTAssertEqual(weekly.rows.first?.days, 2)
        XCTAssertEqual(weekly.rows.first?.median, 7)
    }

    func testNoticeThresholdsIncludeBothDirectionsAtBoundaryButNotJustInside() throws {
        let cases: [(AnalysisMetric, Double, Double, String)] = [
            (.stress, 50, 10, "10 分"), (.variability, 50, 10, "20%"), (.resting, 60, 6, "10%"),
            (.sleep, 7, 1, "60 分钟"), (.exercise, 45, 30, "30 分钟"), (.daylight, 60, 30, "30 分钟")
        ]
        for (metric, middle, threshold, label) in cases {
            func comparison(_ delta: Double) throws -> AnalysisComparison {
                let series = AnalysisSeries(metric: metric, days: [day(-3), day(-2), day(-1), day(0)],
                                            values: [day(-3): middle, day(-2): middle, day(0): middle + delta])
                return try XCTUnwrap(AnalysisComparison(metric: metric, series: series))
            }
            for sign in [-1.0, 1.0] {
                XCTAssertFalse(try comparison(sign * (threshold - 0.01)).meetsThreshold, metric.rawValue)
                let exact = try comparison(sign * threshold)
                XCTAssertTrue(exact.meetsThreshold, metric.rawValue)
                XCTAssertEqual(exact.thresholdLabel, label)
                XCTAssertTrue(try comparison(sign * (threshold + 0.01)).meetsThreshold, metric.rawValue)
            }
        }
    }

    func testStaleLatestDayIsDatedInInsightsButNotPresentedAsToday() {
        let input = [point(-5, 30), point(-2, 30), point(-1, 90)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: input])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        XCTAssertEqual(insights(history).highlights.first?.day, day(-1))
        XCTAssertNil(trend(history, selection: selection).notice)
    }

    func testFractionalThresholdsAllowOnlyRepresentationalRounding() throws {
        let cases: [(AnalysisMetric, Double, Double)] = [(.resting, 60.2, 66.22), (.sleep, 7.2, 8.2), (.sleep, 8.2, 7.2)]
        for (metric, middle, boundary) in cases {
            func comparison(_ value: Double) throws -> AnalysisComparison {
                let series = AnalysisSeries(metric: metric, days: [day(-2), day(-1), day(0)],
                                            values: [day(-2): middle, day(-1): middle, day(0): value])
                return try XCTUnwrap(AnalysisComparison(metric: metric, series: series))
            }
            let step = boundary > middle ? 0.0001 : -0.0001
            XCTAssertTrue(try comparison(boundary).meetsThreshold)
            XCTAssertFalse(try comparison(boundary - step).meetsThreshold)
            XCTAssertTrue(try comparison(boundary + step).meetsThreshold)
        }
    }

    func testOldWindowCannotFeedChartGridInsightsOrEmptyExerciseList() throws {
        var selection = AnalysisSelection()
        selection.metric = .exercise
        let input = [point(-3, 10), point(-1, 10), point(0, 60)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: input])
        var shifted = calendar
        shifted.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 3600))
        XCTAssertNotNil(trend(history, selection: selection).notice)
        for (now, local) in [(day(1), calendar), (day(0), shifted)] {
            let result = AnalysisTrend(selection: selection, history: history, access: .requested,
                                       needsAccessGuide: false, at: now, calendar: local)
            XCTAssertNil(result.visibleHistory)
            XCTAssertEqual(result.message, "正在读取近期记录…")
            XCTAssertNil(result.notice)
            XCTAssertFalse(result.showsEmptyExerciseList)
            XCTAssertTrue(result.series.points.isEmpty)
            XCTAssertEqual(result.days.last, local.startOfDay(for: now))
        }
        for access in [HealthAccess.needsRequest, .unavailable, .checking, .failed] {
            XCTAssertNil(trend(history, selection: selection, access: access).visibleHistory)
        }
    }

    func testMedianAndRangeUseSamePrecisionAsDailyReadingsAndHighlights() throws {
        let input = [point(-3, 10.12), point(-1, 10.12), point(0, 20.24)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: input])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        let result = trend(history, selection: selection)
        let highlight = try XCTUnwrap(insights(history).highlights.first)
        XCTAssertEqual(result.rangeLabel, "本期范围 10.12 – 20.24 分钟")
        XCTAssertEqual(MetricFormatter.trendNumber(result.series.median), "10.12")
        XCTAssertEqual(highlight.differenceLabel, "高于本期中位数 10.12 分钟")
        XCTAssertEqual(result.readings(goals: DailyGoals()).rows.last?.detail, highlight.differenceLabel)
    }

    func testDismissalSurvivesRefreshButResetsOnPeriodMetricOrDayChange() {
        let input = [point(-3, 60), point(-2, 60), point(0, 70)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.resting: input])
        var selection = AnalysisSelection()
        selection.metric = .resting
        XCTAssertEqual(trend(history, selection: selection).notice?.day, day(0))
        selection.dismissedNoticeDay = day(0)
        for _ in 0..<2 { XCTAssertNil(trend(history, selection: selection).notice) }
        selection.period = .month
        XCTAssertNotNil(trend(history, selection: selection).notice)
        selection.dismissedNoticeDay = day(0)
        selection.selectFromGrid(.daylight)
        XCTAssertNil(selection.dismissedNoticeDay)
        XCTAssertNil(trend(history, selection: selection).notice)
        selection.metric = .resting
        selection.dismissedNoticeDay = day(-1)
        XCTAssertNotNil(trend(history, selection: selection).notice)
        XCTAssertNil(trend(history, selection: selection, access: .failed).notice)
    }

    func testPendingReadTypesHideOldExerciseStressAndDebtWithoutHidingOtherMetrics() {
        let input = [point(-3, 50), point(-2, 50), point(0, 90)]
        let interval = DateInterval(start: day(0).addingTimeInterval(-3600), end: day(0))
        let segment = SleepSummary.Segment(stage: .asleepCore, start: interval.start, end: interval.end)
        let night = SleepSummary(segments: [segment], within: interval)
        let history = AnalysisHistory(at: day(0), calendar: calendar,
                                      daily: [.exercise: input, .variability: input, .daylight: input], nights: [night],
                                      pending: [.exercise, .variability, .sleep])
        let report = insights(history)
        XCTAssertEqual(report.pending, [.stress, .variability, .sleep, .exercise])
        XCTAssertTrue(report.failed.isEmpty)
        XCTAssertEqual(report.highlights.map(\.metric), [.daylight])
        XCTAssertNil(report.debt)
        for metric in report.pending {
            var selection = AnalysisSelection()
            selection.metric = metric
            let pending = trend(history, selection: selection)
            XCTAssertTrue(pending.showsAccessGuide)
            XCTAssertTrue(pending.message?.contains("待授权") == true)
            XCTAssertTrue(pending.series.points.isEmpty)
            XCTAssertNil(pending.notice)
            XCTAssertNil(pending.readings(goals: DailyGoals()).exerciseSummary)
        }
    }

    func testFailureRemovesStaleReadingsAndDerivedStressFromInsights() {
        let input = [point(-3, 50), point(-2, 50), point(0, 90)]
        let history = AnalysisHistory(at: day(0), calendar: calendar,
                                      daily: [.exercise: input, .variability: input], failed: [.variability, .exercise])
        let report = insights(history)
        XCTAssertEqual(report.failed, [.stress, .variability, .exercise])
        XCTAssertTrue(report.highlights.isEmpty)
        var selection = AnalysisSelection()
        selection.metric = .exercise
        let failed = trend(history, selection: selection)
        XCTAssertNil(failed.notice)
        XCTAssertTrue(failed.message?.contains("失败") == true)
        XCTAssertNil(failed.readings(goals: DailyGoals()).exerciseSummary)
    }
}
