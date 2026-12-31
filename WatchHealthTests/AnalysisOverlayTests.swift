import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class AnalysisOverlayTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private func day(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: Double(offset) * 86_400)
    }

    private func point(_ offset: Int, _ value: Double) -> MetricTrend.Point {
        MetricTrend.Point(day: day(offset), value: value, minimum: nil, maximum: nil, series: 0)
    }

    private func overlay(_ history: AnalysisHistory, primary: AnalysisMetric = .exercise,
                         secondary: AnalysisMetric = .resting, period: TrendPeriod = .week) throws -> AnalysisOverlay {
        var selection = AnalysisSelection()
        selection.metric = primary
        selection.comparisonMetric = secondary
        selection.period = period
        return try XCTUnwrap(AnalysisOverlay(selection: selection, history: history))
    }

    func testOverlayScalesEachUnitSeparatelyAndPreservesDailyReadings() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-2, 0), point(-1, 10), point(0, 40)],
            .resting: [point(-2, 70), point(-1, 60), point(0, 80)]
        ])
        let result = try overlay(history)
        XCTAssertEqual(result.primary.points.map(\.position), [0, 25, 100])
        XCTAssertEqual(result.secondary.points.map(\.position), [50, 0, 100])
        XCTAssertEqual(result.primary.value(on: day(-1)), 10)
        XCTAssertEqual(result.secondary.value(on: day(-1)), 60)
        XCTAssertEqual(result.sharedDays, 3)
        XCTAssertTrue(result.accessibilitySummary.contains("实线：运动分钟，有效 3 天 · 0 至 40 分钟"))
        XCTAssertTrue(result.accessibilitySummary.contains("虚线：静息心率，有效 3 天 · 60 至 80 次/分"))
        XCTAssertTrue(result.accessibilitySummary.contains("两项同日有记录 3 天"))
        XCTAssertTrue(result.accessibilitySummary.contains("相对位置"))
        XCTAssertTrue(result.accessibilitySummary.contains("缺日断线"))
    }

    func testNormalizationUsesUnroundedValuesEvenWhenAllDisplayedNumbersMatch() throws {
        let middle = 1.0 + 1.0 / 1024.0
        let high = 1.0 + 4.0 / 1024.0
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-2, 1), point(-1, middle), point(0, high)],
            .resting: [point(-2, 80), point(-1, 70), point(0, 60)]
        ])
        let result = try overlay(history)
        XCTAssertEqual(result.primary.points.map { MetricFormatter.trendNumber($0.value) }, ["1", "1", "1"])
        XCTAssertEqual(result.primary.points.map { result.primary.reading($0.value) }, ["1", "1.001", "1.004"])
        XCTAssertTrue(result.accessibilitySummary.contains("1 至 1.004 分钟"))
        XCTAssertEqual(result.primary.points.map(\.position), [0, 25, 100])
        XCTAssertEqual(result.primary.value(on: day(-1)), middle)
        XCTAssertEqual(result.secondary.points.map(\.position), [100, 50, 0])
    }

    func testOverlayPrecisionFollowsMetricAcrossSwapsAndExplainsUnresolvableRange() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-1, 29.999), point(0, 30)],
            .resting: [point(-1, 60), point(0, Double(60).nextUp)]
        ])
        let normal = try overlay(history)
        let swapped = try overlay(history, primary: .resting, secondary: .exercise)
        for line in [normal.primary, swapped.secondary] {
            XCTAssertEqual(line.summary, "有效 2 天 · 29.999 至 30 分钟")
            XCTAssertEqual(line.reading(try XCTUnwrap(line.value(on: day(-1)))), "29.999")
            XCTAssertEqual(line.points.map(\.position), [0, 100])
        }
        for result in [normal, swapped] {
            XCTAssertTrue(result.accessibilitySummary.contains("29.999 至 30 分钟"))
            XCTAssertFalse(result.accessibilitySummary.contains("60 至 60"))
            XCTAssertTrue(result.accessibilitySummary.contains("差异小于显示精度，按原值绘图"))
        }
    }

    func testSixDigitOverlayRecomputesPrecisionWhenWiderWindowIncludesRealZero() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-7, 0), point(-2, 0.000001), point(0, 0.000002)],
            .resting: [point(-2, 60), point(0, 60)]
        ])
        let week = try overlay(history)
        XCTAssertEqual(week.primary.summary, "有效 2 天 · 0.000001 至 0.000002 分钟")
        XCTAssertEqual(week.primary.points.map { week.primary.reading($0.value) }, ["0.000001", "0.000002"])
        XCTAssertEqual(week.primary.points.map(\.position), [0, 100])
        XCTAssertNil(week.primary.value(on: day(-1)))
        XCTAssertNotEqual(week.primary.points.first?.segment, week.primary.points.last?.segment)
        XCTAssertTrue(week.accessibilitySummary.contains(week.primary.summary))
        let month = try overlay(history, period: .month)
        XCTAssertEqual(month.primary.points.map(\.position), [0, 50, 100])
        XCTAssertEqual(month.primary.points.map { month.primary.reading($0.value) }, ["0", "不足 0.01", "不足 0.01"])
        XCTAssertTrue(month.accessibilitySummary.contains("0 至 不足 0.01 分钟"))
        XCTAssertEqual(month.secondary.summary, week.secondary.summary)
        XCTAssertEqual(month.secondary.points.map(\.position), [50, 50])
    }

    func testMonthBoundsIgnoreFutureAndExpiredExtremesAndCountEachDayOnce() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(1, 5000), point(-1, 70), point(-16, 90), point(-30, 0),
                        point(-29, 10), point(-16, 40), point(-16, .nan)],
            .resting: [point(-16, 95), point(-1, 50), point(-29, 110), point(1, 200), point(-30, 1)]
        ])
        let result = try overlay(history, period: .month)
        XCTAssertEqual(result.primary.points.map(\.day), [day(-29), day(-16), day(-1)])
        XCTAssertEqual(result.primary.points.map(\.value), [10, 40, 70])
        XCTAssertEqual(result.primary.points.map(\.position), [0, 50, 100])
        XCTAssertEqual(result.secondary.points.map(\.position), [100, 75, 0])
        XCTAssertEqual(result.sharedDays, 3)
        XCTAssertEqual(result.defaultDay, day(-1))
    }

    func testMissingDaysSplitOnlyTheAffectedLineAndNeverLinkTheTwoMetrics() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-6, 5), point(-5, 0), point(-3, 10), point(0, 15)],
            .resting: [point(-6, 60), point(-5, 62), point(-4, 65), point(-3, 63), point(-2, 61)]
        ])
        let result = try overlay(history)
        let first = result.primary.points
        let second = result.secondary.points
        XCTAssertEqual(first.map(\.day), [day(-6), day(-5), day(-3), day(0)])
        XCTAssertEqual(Set(first.prefix(2).map(\.segment)).count, 1)
        XCTAssertEqual(Set(first.map(\.segment)).count, 3)
        XCTAssertEqual(Set(second.map(\.segment)).count, 1)
        XCTAssertTrue(Set(first.map(\.segment)).isDisjoint(with: second.map(\.segment)))
        XCTAssertEqual(result.primary.value(on: day(-5)), 0)
        XCTAssertNil(result.primary.value(on: day(-4)))
        XCTAssertEqual(result.secondary.value(on: day(-4)), 65)
        XCTAssertNil(result.secondary.value(on: day(0)))
        XCTAssertEqual(result.sharedDays, 3)
    }

    func testDefaultDatePrefersLatestCommonDayIncludingZeroThenLatestSingleReading() throws {
        let paired = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-5, 10), point(-3, 0), point(-2, 20)],
            .resting: [point(-5, 65), point(-3, 60), point(-1, 62)]
        ])
        XCTAssertEqual(try overlay(paired).defaultDay, day(-3))
        let separate = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-4, 5)], .resting: [point(-2, 70)]
        ])
        XCTAssertEqual(try overlay(separate).defaultDay, day(-2))
        XCTAssertEqual(try overlay(separate, primary: .resting, secondary: .exercise).defaultDay, day(-2))
        XCTAssertEqual(try overlay(separate, primary: .sleep).defaultDay, day(-2))
        XCTAssertNil(try overlay(AnalysisHistory(at: day(0), calendar: calendar)).defaultDay)
    }

    func testFlatAndIsolatedReadingsStayAtTheMidpointEvenForRealZero() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-3, 0), point(-2, 0), point(-1, 0)], .resting: [point(0, 61)]
        ])
        let result = try overlay(history)
        XCTAssertEqual(result.primary.points.map(\.position), [50, 50, 50])
        XCTAssertEqual(result.secondary.points.map(\.position), [50])
        XCTAssertEqual(result.primary.summary, "有效 3 天 · 0 分钟")
        XCTAssertTrue(result.hasPoints)
        XCTAssertEqual(result.sharedDays, 0)
    }

    func testInvalidNumbersAndNonpositiveHeartRatesCannotDistortOverlayBounds() throws {
        let largest = Double.greatestFiniteMagnitude
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-5, .nan), point(-4, -1), point(-3, .infinity), point(-2, 0), point(-1, largest / 2), point(0, largest)],
            .resting: [point(-3, 0), point(-2, 55), point(-1, -Double.infinity), point(0, 65)]
        ])
        let result = try overlay(history)
        XCTAssertEqual(result.primary.points.map(\.position), [0, 50, 100])
        XCTAssertEqual(result.secondary.points.map(\.value), [55, 65])
        XCTAssertEqual(result.secondary.points.map(\.position), [0, 100])
        XCTAssertEqual(Set(result.secondary.points.map(\.segment)).count, 2)
    }

    func testWindowChangesRecomputeBothScalesWithoutChangingRawValues() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-7, 100), point(-1, 0), point(0, 25)],
            .resting: [point(-8, 40), point(-1, 60), point(0, 80)]
        ])
        let week = try overlay(history)
        let month = try overlay(history, period: .month)
        XCTAssertEqual(week.primary.points.map(\.position), [0, 100])
        XCTAssertEqual(week.secondary.points.map(\.position), [0, 100])
        XCTAssertEqual(month.primary.points.map(\.position), [100, 0, 25])
        XCTAssertEqual(month.secondary.points.map(\.position), [0, 50, 100])
        XCTAssertEqual(week.primary.value(on: day(0)), month.primary.value(on: day(0)))
        XCTAssertTrue(month.accessibilitySummary.contains("近 30 天"))
    }

    func testOverlaySelectionIsOptionalAndSwapsWhenTheGridChoosesTheOtherMetric() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar)
        var selection = AnalysisSelection()
        XCTAssertNil(AnalysisOverlay(selection: selection, history: history))
        selection.comparisonMetric = .stress
        XCTAssertNil(selection.comparisonMetric)
        selection.comparisonMetric = .daylight
        selection.period = .month
        selection.selectFromGrid(.daylight)
        let result = try XCTUnwrap(AnalysisOverlay(selection: selection, history: history))
        XCTAssertEqual(result.primary.metric, .daylight)
        XCTAssertEqual(result.secondary.metric, .stress)
        XCTAssertEqual(result.period, .month)
        selection.comparisonMetric = nil
        XCTAssertNil(AnalysisOverlay(selection: selection, history: history))
        XCTAssertEqual(selection.metric, .daylight)
    }

    func testSwappingPopulatedLinesPreservesFlatValuesGapsAndCommonDate() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-4, 10), point(-3, 20), point(-1, 50)],
            .resting: [point(-4, 65), point(-1, 65), point(0, 65)]
        ])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        selection.comparisonMetric = .resting
        let before = try XCTUnwrap(AnalysisOverlay(selection: selection, history: history))
        selection.selectFromGrid(.resting)
        let after = try XCTUnwrap(AnalysisOverlay(selection: selection, history: history))
        XCTAssertEqual(after.primary.points.map(\.position), [50, 50, 50])
        XCTAssertEqual(after.secondary.points.map(\.position), [0, 25, 100])
        XCTAssertEqual(after.primary.points.map(\.segment), before.secondary.points.map(\.segment))
        XCTAssertEqual(after.secondary.points.map(\.segment), before.primary.points.map(\.segment))
        XCTAssertNil(after.primary.value(on: day(-3)))
        XCTAssertNil(after.secondary.value(on: day(0)))
        XCTAssertEqual(after.sharedDays, 2)
        XCTAssertEqual(after.defaultDay, day(-1))
    }

    func testPendingFailedAndEmptySeriesDoNotCreateOrEraseOtherReadings() throws {
        let daily: [AnalysisMetric: [MetricTrend.Point]] = [.exercise: [point(0, 0)], .resting: [point(0, 70)]]
        let pending = AnalysisHistory(at: day(0), calendar: calendar, daily: daily, pending: [.resting])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        selection.comparisonMetric = .resting
        let trend = AnalysisTrend(selection: selection, history: pending, access: .requested, needsAccessGuide: false,
                                  at: day(0), calendar: calendar)
        XCTAssertTrue(trend.showsAccessGuide)
        let result = try XCTUnwrap(trend.overlay)
        XCTAssertEqual(result.primary.value(on: day(0)), 0)
        XCTAssertTrue(result.secondary.points.isEmpty)
        XCTAssertEqual(result.secondary.summary, "待授权")
        XCTAssertFalse(result.accessibilitySummary.contains("同日有记录"))
        let failed = AnalysisHistory(at: day(0), calendar: calendar, daily: daily, failed: [.exercise])
        let partial = try overlay(failed)
        XCTAssertTrue(partial.primary.points.isEmpty)
        XCTAssertTrue(partial.primary.summary.contains("读取失败"))
        XCTAssertEqual(partial.secondary.value(on: day(0)), 70)
        let empty = try overlay(AnalysisHistory(at: day(0), calendar: calendar))
        XCTAssertFalse(empty.hasPoints)
        XCTAssertEqual(empty.primary.summary, "本期无记录")
    }

    func testAccessLossOrDayChangeInvalidatesBothOverlayLines() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.daylight: [point(0, 12)]])
        var selection = AnalysisSelection()
        selection.comparisonMetric = .daylight
        for access in [HealthAccess.checking, .needsRequest, .failed, .unavailable, .requested] {
            let now = access == .requested ? day(1) : day(0)
            let trend = AnalysisTrend(selection: selection, history: history, access: access, needsAccessGuide: false,
                                      at: now, calendar: calendar)
            XCTAssertNil(trend.overlay)
            XCTAssertNil(trend.visibleHistory)
        }
    }

    func testStressZeroIsAReadingButMissingBaselineIsNot() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .variability: [point(-3, 40), point(-2, 40), point(-1, 40), point(0, 80)]
        ])
        let result = try overlay(history, primary: .stress, secondary: .variability)
        XCTAssertEqual(result.primary.points.map(\.value), [0])
        XCTAssertNil(result.primary.value(on: day(-1)))
        XCTAssertEqual(result.primary.missingLabel(on: day(-1)), "当日无法计算压力分")
        XCTAssertEqual(result.secondary.points.map(\.value), [40, 40, 40, 80])
        XCTAssertEqual(result.sharedDays, 1)
    }

    func testStressUsesObservedBoundsInsteadOfItsFullScoreScale() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .variability: [point(-5, 100), point(-4, 100), point(-3, 100), point(-2, 110), point(-1, 100), point(0, 90)]
        ])
        let result = try overlay(history, primary: .stress, secondary: .variability)
        XCTAssertEqual(result.primary.points.map(\.value), [40, 50, 60])
        XCTAssertEqual(result.primary.points.map(\.position), [0, 50, 100])
        XCTAssertEqual(result.secondary.points.map(\.position), [50, 50, 50, 100, 50, 0])
        XCTAssertEqual(result.sharedDays, 3)
        XCTAssertEqual(result.primary.value(on: day(0)), 60)
    }

    func testOngoingOnlySleepCannotSupplyAComparisonDateOrPlaceholderPoint() throws {
        let now = day(0).addingTimeInterval(4 * 3600)
        let window = try XCTUnwrap(SleepSummary.windows(at: now, count: 1, calendar: calendar).first)
        let segment = SleepSummary.Segment(stage: .asleepCore, start: day(0).addingTimeInterval(-3600),
                                           end: now.addingTimeInterval(3 * 3600))
        let night = SleepSummary(segments: [segment], within: window, asOf: now)
        let history = AnalysisHistory(at: now, calendar: calendar, daily: [.exercise: [point(-1, 0)]], nights: [night])
        let result = try overlay(history, primary: .sleep, secondary: .exercise)
        XCTAssertEqual(history.series(.sleep, in: .week).points.map(\.value), [5])
        XCTAssertTrue(result.primary.points.isEmpty)
        XCTAssertEqual(result.primary.summary, "睡眠仍在记录，暂不比较")
        XCTAssertEqual(result.secondary.value(on: day(-1)), 0)
        XCTAssertEqual(result.secondary.points.map(\.position), [50])
        XCTAssertEqual(result.sharedDays, 0)
        XCTAssertEqual(result.defaultDay, day(-1))
    }

    func testOngoingSleepIsExcludedOnlyFromComparisonAndItsRange() throws {
        let now = day(0).addingTimeInterval(4 * 3600)
        let windows = SleepSummary.windows(at: now, count: 3, calendar: calendar)
        let nights = windows.map { window -> SleepSummary in
            let start = window.start.addingTimeInterval(6 * 3600)
            let segment = SleepSummary.Segment(stage: .asleepCore, start: start, end: start.addingTimeInterval(7 * 3600))
            return SleepSummary(segments: [segment], within: window, asOf: now)
        }
        let history = AnalysisHistory(at: now, calendar: calendar, daily: [.exercise: [point(0, 10)]], nights: nights)
        let result = try overlay(history, secondary: .sleep)
        XCTAssertEqual(history.series(.sleep, in: .week).points.map(\.value), [7, 7, 4])
        let grid = AnalysisGridReading(metric: .sleep, period: .week, history: history, access: .requested)
        XCTAssertEqual(grid.note, "含仍在记录的睡眠，时长暂计")
        XCTAssertEqual(grid.accessibilityValue, "本期中位数 7 小时，含仍在记录的睡眠，时长暂计")
        XCTAssertNil(AnalysisGridReading(metric: .exercise, period: .week, history: history, access: .requested).note)
        XCTAssertNil(AnalysisGridReading(metric: .sleep, period: .week, history: history, access: .failed).note)
        XCTAssertNil(history.series(.sleep, in: .week, excludingOngoingSleep: true).provisionalNote)
        XCTAssertEqual(WeeklyReport.row(for: .sleep, history: history)?.days, result.secondary.points.count)
        XCTAssertEqual(result.secondary.points.map(\.position), [50, 50])
        XCTAssertNil(result.secondary.value(on: day(0)))
        XCTAssertEqual(result.secondary.missingLabel(on: day(0)), "记录中，暂不比较")
        XCTAssertEqual(result.primary.value(on: day(0)), 10)
    }

    func testAdjacentLocalDaysStayConnectedAcrossShortAndLongDays() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, dayOfMonth, hours) in [(3, 11, 23), (11, 4, 25)] {
            let now = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: dayOfMonth)))
            let previous = try XCTUnwrap(local.date(byAdding: .day, value: -1, to: now))
            XCTAssertEqual(now.timeIntervalSince(previous), Double(hours) * 3600)
            let input = [previous, now].map { MetricTrend.Point(day: $0, value: 20, minimum: nil, maximum: nil, series: 0) }
            let history = AnalysisHistory(at: now, calendar: local, daily: [.exercise: input, .resting: input])
            let result = try overlay(history)
            XCTAssertEqual(result.sharedDays, 2)
            XCTAssertEqual(Set(result.primary.points.map(\.segment)).count, 1)
            XCTAssertEqual(Set(result.secondary.points.map(\.segment)).count, 1)
        }
    }
}
