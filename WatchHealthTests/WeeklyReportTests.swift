import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class WeeklyReportTests: XCTestCase {
    private var calendar: Calendar {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(secondsFromGMT: 0) ?? local.timeZone
        return local
    }
    private let now = Date(timeIntervalSince1970: 43200)

    private func point(_ offset: Int, _ value: Double) -> MetricTrend.Point {
        MetricTrend.Point(day: Date(timeIntervalSince1970: Double(offset) * 86400), value: value,
                          minimum: nil, maximum: nil, series: 0)
    }

    func testReportContainsOnlyChosenAggregatesIncludingRealZeroAcrossNewYear() throws {
        let history = AnalysisHistory(at: now, calendar: calendar, daily: [
            .exercise: [point(-7, 99), point(-6, 0), point(0, 40)], .resting: [point(-1, 75)]
        ])
        XCTAssertNil(WeeklyReport(history: history, selected: [], calendar: calendar))
        let report = try XCTUnwrap(WeeklyReport(history: history, selected: [.exercise], calendar: calendar))
        XCTAssertEqual(report.rangeLabel, "1969年12月26日 至 1970年1月1日")
        XCTAssertEqual(report.rows.map(\.metric), [.exercise])
        XCTAssertEqual(report.rows.first?.median, 20)
        XCTAssertEqual(report.rows.first?.days, 2)
        XCTAssertEqual(report.rows.first?.valueLabel, "20 分钟")
        XCTAssertFalse(report.accessibilityText.contains("静息心率"))
        XCTAssertFalse(report.accessibilityText.contains("40 分钟"))
        XCTAssertFalse(report.accessibilityText.contains("设备"))
        XCTAssertTrue(report.accessibilityText.contains("今天截至读取时"))
    }

    func testPartialFailureAndPendingNeverSilentlyRemoveAChosenMetric() throws {
        let history = AnalysisHistory(at: now, calendar: calendar, daily: [.daylight: [point(0, 0)]],
                                      failed: [.exercise], pending: [.resting])
        let report = try XCTUnwrap(WeeklyReport(history: history, selected: [.daylight], calendar: calendar))
        XCTAssertEqual(report.rows.first?.median, 0)
        for unavailable in [AnalysisMetric.exercise, .resting, .sleep] {
            XCTAssertNil(WeeklyReport(history: history, selected: [.daylight, unavailable], calendar: calendar))
        }
        XCTAssertNil(WeeklyReport(history: AnalysisHistory(at: now, calendar: calendar), selected: [.exercise], calendar: calendar))
    }

    func testWeeklyOptionsDistinguishMissingBaselineFromEmptyFailedAndPending() {
        let sparse = AnalysisHistory(at: now, calendar: calendar, daily: [.variability: [point(0, 40)]],
                                     failed: [.exercise], pending: [.resting])
        XCTAssertNil(WeeklyReport.unavailableReason(for: .variability, history: sparse))
        XCTAssertTrue(WeeklyReport.unavailableReason(for: .stress, history: sparse)?.contains("心率变异性记录不足") == true)
        XCTAssertEqual(WeeklyReport.unavailableReason(for: .exercise, history: sparse), "读取失败")
        XCTAssertEqual(WeeklyReport.unavailableReason(for: .resting, history: sparse), "待授权")
        XCTAssertEqual(WeeklyReport.unavailableReason(for: .daylight, history: sparse), "近 7 天无记录")
        let waiting = AnalysisHistory(at: now, calendar: calendar, pending: [.variability])
        XCTAssertEqual(WeeklyReport.unavailableReason(for: .stress, history: waiting), "待授权")
    }

    func testStressOnlyReportCountsRealZeroAtBaselineLimitWithoutSharingItsSource() throws {
        func history(oldest: Int, failed: Set<AnalysisMetric> = []) -> AnalysisHistory {
            let samples = [point(oldest, 40), point(-16, 40), point(-7, 40), point(0, 60)]
            return AnalysisHistory(at: now, calendar: calendar, daily: [.variability: samples], failed: failed)
        }
        let source = history(oldest: -28)
        let preview = try XCTUnwrap(WeeklyReport(history: source, selected: [.stress], calendar: calendar))
        XCTAssertEqual(preview.rows.map(\.metric), [.stress])
        XCTAssertEqual(preview.rows.first?.valueLabel, "0 分")
        XCTAssertEqual(preview.rows.first?.days, 1)
        XCTAssertFalse(preview.accessibilityText.contains("心率变异性"))
        XCTAssertFalse(preview.accessibilityText.contains("毫秒"))
        let tooOld = history(oldest: -29)
        XCTAssertNil(WeeklyReport(history: tooOld, selected: [.stress], calendar: calendar))
        XCTAssertFalse(preview.matches(tooOld, opened: now, at: now, calendar: calendar))
        let failed = history(oldest: -28, failed: [.variability])
        XCTAssertEqual(WeeklyReport.unavailableReason(for: .stress, history: failed), "读取失败")
        XCTAssertFalse(preview.matches(failed, opened: now, at: now, calendar: calendar))
    }

    func testWeeklySleepDropsUnfinishedNightInsteadOfUsingPartialDuration() throws {
        let early = now.addingTimeInterval(-8 * 3600)
        let nights = SleepSummary.windows(at: early, count: 2, calendar: calendar).map { window -> SleepSummary in
            let start = calendar.startOfDay(for: window.end)
            return SleepSummary(segments: [.init(stage: .asleepCore, start: start, end: start.addingTimeInterval(25200))],
                                within: window, asOf: early)
        }
        let history = AnalysisHistory(at: early, calendar: calendar, nights: nights)
        let report = try XCTUnwrap(WeeklyReport(history: history, selected: [.sleep], calendar: calendar))
        XCTAssertEqual(report.rows.first?.median, 7)
        XCTAssertEqual(report.rows.first?.days, 1)
        XCTAssertTrue(report.accessibilityText.contains("未结束"))
        let ongoingOnly = AnalysisHistory(at: early, calendar: calendar, nights: Array(nights.prefix(1)))
        XCTAssertNil(WeeklyReport(history: ongoingOnly, selected: [.sleep], calendar: calendar))
        XCTAssertEqual(WeeklyReport.unavailableReason(for: .sleep, history: ongoingOnly), "暂无已结束的夜间记录")
    }

    func testSevenLocalDaysIncludeDaylightSavingBoundaryWithoutTruncatingFirstDay() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let end = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 3, day: 12)))
        let first = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 3, day: 6)))
        let reading = MetricTrend.Point(day: first, value: 55, minimum: nil, maximum: nil, series: 0)
        let history = AnalysisHistory(at: end, calendar: local, daily: [.resting: [reading]])
        let report = try XCTUnwrap(WeeklyReport(history: history, selected: [.resting], calendar: local))
        XCTAssertEqual(report.rangeLabel, "2024年3月6日 至 2024年3月12日")
        XCTAssertEqual(report.rows.first?.days, 1)
    }

    func testCrossingLocalMidnightInvalidatesPreviewEvenOneSecondAfterOpening() throws {
        let midnight = Date(timeIntervalSince1970: 0)
        let before = midnight.addingTimeInterval(-1)
        let history = AnalysisHistory(at: before, calendar: calendar, daily: [.exercise: [point(-1, 15)]])
        let preview = try XCTUnwrap(WeeklyReport(history: history, selected: [.exercise], calendar: calendar))
        XCTAssertTrue(preview.matches(history, opened: before, at: before, calendar: calendar))
        XCTAssertFalse(preview.matches(history, opened: before, at: midnight, calendar: calendar))
        let next = AnalysisHistory(at: midnight, calendar: calendar, daily: [.exercise: [point(-1, 15)]])
        XCTAssertFalse(preview.matches(next, opened: before, at: midnight, calendar: calendar))
    }

    func testShareRejectsFutureReadCutoffAndSameDateTimeZoneChange() throws {
        let history = AnalysisHistory(at: now, calendar: calendar, daily: [.daylight: [point(0, 20)]])
        let report = try XCTUnwrap(WeeklyReport(history: history, selected: [.daylight], calendar: calendar))
        let rolledBack = now.addingTimeInterval(-60)
        XCTAssertFalse(report.matches(history, opened: rolledBack, at: rolledBack.addingTimeInterval(1), calendar: calendar))
        var changed = calendar
        changed.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        XCTAssertFalse(report.matches(history, opened: now, at: now, calendar: changed))
        XCTAssertTrue(report.matches(history, opened: now, at: now.addingTimeInterval(299.999), calendar: calendar))
        XCTAssertFalse(report.matches(history, opened: now, at: now.addingTimeInterval(300), calendar: calendar))
    }

    func testShareRejectsEqualAggregatesFromADifferentReadCutoff() throws {
        let input: [AnalysisMetric: [MetricTrend.Point]] = [.exercise: [point(0, 20)]]
        let original = AnalysisHistory(at: now, calendar: calendar, daily: input)
        let preview = try XCTUnwrap(WeeklyReport(history: original, selected: [.exercise], calendar: calendar))
        let opened = now.addingTimeInterval(60)
        for offset in [-1.0, 0, 1] {
            let other = AnalysisHistory(at: now.addingTimeInterval(offset), calendar: calendar, daily: input)
            XCTAssertEqual(WeeklyReport.row(for: .exercise, history: other), preview.rows.first)
            XCTAssertEqual(preview.matches(other, opened: opened, at: opened, calendar: calendar), offset == 0)
        }
    }

    func testShareComparesCoverageAndRejectsPartialLossOnlyForSelectedMetrics() throws {
        let input: [AnalysisMetric: [MetricTrend.Point]] = [.exercise: [point(-1, 0), point(0, 20)], .daylight: [point(0, 0)]]
        let history = AnalysisHistory(at: now, calendar: calendar, daily: input)
        let both = try XCTUnwrap(WeeklyReport(history: history, selected: [.exercise, .daylight], calendar: calendar))
        let exercise = try XCTUnwrap(WeeklyReport(history: history, selected: [.exercise], calendar: calendar))
        let lost = AnalysisHistory(at: now, calendar: calendar, daily: input, failed: [.daylight])
        XCTAssertFalse(both.matches(lost, opened: now, at: now, calendar: calendar))
        XCTAssertTrue(exercise.matches(lost, opened: now, at: now, calendar: calendar))
        let changed = AnalysisHistory(at: now, calendar: calendar, daily: [.exercise: [point(0, 10)]])
        XCTAssertEqual(changed.series(.exercise, in: .week).median, exercise.rows.first?.median)
        XCTAssertFalse(exercise.matches(changed, opened: now, at: now, calendar: calendar))
    }

    func testWeeklyRecheckUsesUnroundedSelectedMedianButIgnoresUnselectedChanges() throws {
        func history(exercise: Double, daylight: Double) -> AnalysisHistory {
            AnalysisHistory(at: now, calendar: calendar, daily: [
                .exercise: [point(0, exercise)], .daylight: [point(0, daylight)]
            ])
        }
        let original = history(exercise: 30.001, daylight: 20)
        let preview = try XCTUnwrap(WeeklyReport(history: original, selected: [.exercise], calendar: calendar))
        let changed = history(exercise: 30.002, daylight: 20)
        let row = try XCTUnwrap(WeeklyReport.row(for: .exercise, history: changed))
        XCTAssertEqual(preview.rows.first?.valueLabel, row.valueLabel)
        XCTAssertEqual(preview.rows.first?.days, row.days)
        XCTAssertNotEqual(preview.rows.first?.median, row.median)
        XCTAssertFalse(preview.matches(changed, opened: now, at: now, calendar: calendar))
        let unrelated = history(exercise: 30.001, daylight: 0)
        XCTAssertTrue(preview.matches(unrelated, opened: now, at: now, calendar: calendar))
    }

    func testSharingRequiresMatchingFreshPreviewAndSameDay() throws {
        let source = AnalysisHistory(at: now, calendar: calendar, daily: [.exercise: [point(0, 10)]])
        let preview = try XCTUnwrap(WeeklyReport(history: source, selected: [.exercise], calendar: calendar))
        let changed = AnalysisHistory(at: now, calendar: calendar, daily: [.exercise: [point(0, 20)]])
        let revoked = AnalysisHistory(at: now, calendar: calendar, pending: [.exercise])
        XCTAssertTrue(preview.matches(source, opened: now, at: now.addingTimeInterval(299), calendar: calendar))
        XCTAssertFalse(preview.matches(changed, opened: now, at: now, calendar: calendar))
        XCTAssertFalse(preview.matches(revoked, opened: now, at: now, calendar: calendar))
        XCTAssertFalse(preview.matches(source, opened: now, at: now.addingTimeInterval(300), calendar: calendar))
        XCTAssertFalse(preview.matches(source, opened: now, at: now.addingTimeInterval(-1), calendar: calendar))
        let tomorrow = now.addingTimeInterval(86400)
        XCTAssertFalse(preview.matches(source, opened: tomorrow, at: tomorrow, calendar: calendar))
    }
}
