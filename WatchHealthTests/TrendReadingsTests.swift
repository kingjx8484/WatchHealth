import Foundation
import XCTest
@testable import WatchHealth

final class TrendReadingsTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private func day(_ offset: Int) -> Date { Date(timeIntervalSince1970: Double(offset) * 86400) }

    private func point(_ date: Date, _ value: Double) -> MetricTrend.Point {
        MetricTrend.Point(day: date, value: value, minimum: nil, maximum: nil, series: 0)
    }

    private func readings(_ points: [MetricTrend.Point], period: TrendPeriod = .week, goal: Int = 30,
                          metric: AnalysisMetric = .exercise) -> TrendReadings {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [metric: points])
        var selection = AnalysisSelection()
        selection.metric = metric
        selection.period = period
        let trend = AnalysisTrend(selection: selection, history: history, access: .requested,
                                  needsAccessGuide: false, at: day(0), calendar: calendar)
        var goals = DailyGoals()
        goals[.exercise] = goal
        return trend.readings(goals: goals)
    }

    func testCrossMidnightRecordingCountsStartDayWhileExportFiltersEndDay() throws {
        let start = day(0).addingTimeInterval(-10)
        let end = day(0).addingTimeInterval(20)
        let sample = SampleRecord(id: UUID(), startDate: start, endDate: end, value: .electrocardiogram(0), deviceName: "模拟设备")
        let days = [day(-1), day(0)]
        let points = DailyBuckets.recordingPoints(startDates: [sample.startDate], days: days, calendar: calendar)
        XCTAssertEqual(points.map(\.day), [day(-1)])
        XCTAssertEqual(points.map(\.value), [1])
        XCTAssertEqual(SampleProcessing.merge([], additions: [sample], deleted: [], since: day(0)).map(\.id), [sample.id])
        XCTAssertNotNil(MetricFormatter.recordingEndLabel(start: start, end: end, calendar: calendar))
        XCTAssertNil(MetricFormatter.recordingEndLabel(start: day(0), end: end, calendar: calendar))
        let rows = TrendReadings(days: days, points: points, unit: "次")
        XCTAssertEqual(try XCTUnwrap(rows.selection(day(0))).valueLabel, "无记录")
    }

    func testPointAndIntervalHitTestingSelectMissingDaysWithoutSnappingToSamples() throws {
        let rows = readings([point(day(-2), 20), point(day(0), 40)])
        let late = day(-2).addingTimeInterval(23 * 3600)
        XCTAssertEqual(rows.day(at: late, placement: .point), day(-1))
        XCTAssertEqual(rows.day(at: late, placement: .dayInterval), day(-2))
        XCTAssertEqual(rows.day(at: day(-1), placement: .dayInterval), day(-1))
        XCTAssertNil(rows.day(at: Date(timeIntervalSinceReferenceDate: .nan), placement: .point))
        let gap = try XCTUnwrap(rows.selection(day(-1)))
        XCTAssertEqual(gap.valueLabel, "无记录")
        XCTAssertNil(gap.difference)
        XCTAssertNil(gap.achieved)
        XCTAssertNil(gap.detail)
        XCTAssertEqual(rows.selection(nil)?.day, day(0))
        XCTAssertEqual(rows.selection(day(-10))?.day, day(0))
    }

    func testDetailReadingsIncludeDailyRangeAndSignedDifferenceOnlyForFinitePoints() throws {
        let first = MetricTrend.Point(day: day(-2), value: 60, minimum: 50, maximum: 78, series: 0)
        let rows = TrendReadings(days: [day(-2), day(-1), day(0)],
                                 points: [first, point(day(-1), .nan), point(day(0), 71), point(day(1), 1)], unit: "次/分")
        XCTAssertEqual(rows.recorded, 2)
        XCTAssertEqual(rows.median, 65.5)
        XCTAssertEqual(rows.rows.map(\.difference), [-5.5, nil, 5.5])
        let detail = try XCTUnwrap(rows.rows.first?.detail)
        XCTAssertTrue(detail.contains("低于本期中位数 5.5 次/分"))
        XCTAssertTrue(detail.contains("当日范围 50 至 78 次/分"))
        XCTAssertEqual(rows.rows.last?.detail, "高于本期中位数 5.5 次/分")
        XCTAssertNil(rows.exerciseSummary)
    }

    func testNoExerciseRecordsNeverProduceAnAchievementOrFakeZero() {
        let rows = readings([])
        XCTAssertEqual(rows.rows.count, 7)
        XCTAssertEqual(rows.recorded, 0)
        XCTAssertTrue(rows.rows.allSatisfy { $0.valueLabel == "无记录" && $0.achieved == nil })
        XCTAssertNil(rows.median)
        XCTAssertNil(rows.exerciseSummary)
    }

    func testEmptyExerciseListRequiresACompletedReadableQuery() {
        var selection = AnalysisSelection()
        selection.metric = .exercise
        selection.period = .month
        func listVisible(_ history: AnalysisHistory?, access: HealthAccess = .requested) -> Bool {
            AnalysisTrend(selection: selection, history: history, access: access, needsAccessGuide: false,
                          at: day(0), calendar: calendar).showsEmptyExerciseList
        }
        let empty = AnalysisHistory(at: day(0), calendar: calendar)
        XCTAssertTrue(listVisible(empty))
        XCTAssertFalse(listVisible(empty, access: .needsRequest))
        XCTAssertFalse(listVisible(nil))
        XCTAssertFalse(listVisible(AnalysisHistory(at: day(0), calendar: calendar, failed: [.exercise])))
        XCTAssertFalse(listVisible(AnalysisHistory(at: day(0), calendar: calendar, pending: [.exercise])))
        XCTAssertFalse(listVisible(AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: [point(day(0), 0)]])))
        selection.metric = .daylight
        XCTAssertFalse(listVisible(empty))
    }

    func testPositiveFractionOfAMinuteNeverDisplaysAsRecordedZero() {
        let rows = readings([point(day(-1), 0.001), point(day(0), 0)])
        XCTAssertEqual(rows.selection(day(-1))?.valueLabel, "不足 0.01 分钟 · 未达成")
        XCTAssertEqual(rows.selection(day(0))?.valueLabel, "0 分钟 · 未达成")
        XCTAssertEqual(MetricFormatter.trendNumber(rows.median), "不足 0.01")
        XCTAssertEqual(MetricFormatter.value(.quantity(0.001, .minutes)).main, "不足 0.01")
        XCTAssertEqual(MetricFormatter.progressValue(GoalProgress(0.001, goal: 30)), "不足1")
        XCTAssertEqual(MetricFormatter.trendNumber(-0.0), "0")
        XCTAssertEqual(rows.selection(day(0))?.detail, "低于本期中位数 不足 0.01 分钟")
    }

    func testProminentReadingKeepsTheSamePrecisionAndGoalStateAsTheDailyList() throws {
        let exercise = readings([point(day(-2), 0), point(day(-1), 29.999), point(day(0), 30)])
        XCTAssertNil(exercise.selection(day(-3))?.reading)
        XCTAssertEqual(exercise.selection(day(-2))?.reading?.number, "0")
        let below = try XCTUnwrap(exercise.selection(day(-1))?.reading)
        XCTAssertEqual(below.number, "不足 30")
        XCTAssertEqual(below.detail, "分钟 · 未达成")
        XCTAssertEqual(exercise.selection(day(0))?.reading?.detail, "分钟 · 达成")
        let resting = readings([point(day(0), 62.5)], metric: .resting)
        XCTAssertEqual(resting.selection(nil)?.reading?.number, "62.5")
        XCTAssertEqual(resting.selection(nil)?.reading?.detail, "次/分")
    }

    func testRealZeroGoalBoundaryAndCurrentPersonalGoalAreIndependentOfRings() {
        let input = [point(day(-4), 0), point(day(-2), 29.999), point(day(-1), 30), point(day(0), 45)]
        let initial = readings(input)
        XCTAssertEqual(initial.rows.map(\.achieved), [nil, nil, false, nil, false, true, true])
        XCTAssertEqual(initial.selection(day(-4))?.valueLabel, "0 分钟 · 未达成")
        XCTAssertEqual(initial.selection(day(-2))?.valueLabel, "不足 30 分钟 · 未达成")
        XCTAssertEqual(initial.exerciseSummary, "近 7 天有 4 天记录，2 天达成个人目标（每天 30 分钟）。")
        let changed = readings(input, goal: 45)
        XCTAssertEqual(changed.rows.map(\.value), initial.rows.map(\.value))
        XCTAssertEqual(changed.rows.map(\.achieved), [nil, nil, false, nil, false, false, true])
        let rings = ActivityReadings(minutes: 45, minuteGoal: 60).rings(energy: nil, exercise: nil)
        XCTAssertFalse(rings.exercise.achieved)
        XCTAssertEqual(changed.rows.last?.achieved, true)
        XCTAssertNil(readings(input, metric: .daylight).exerciseSummary)
    }

    func testExerciseFiltersKeepTrueZeroAndRoundingBoundarySeparateFromGaps() {
        let input = [point(day(-3), 0), point(day(-2), 29.999), point(day(-1), 30), point(day(0), 45)]
        let weekly = readings(input)
        XCTAssertEqual(weekly.rows(matching: .all).count, 7)
        XCTAssertEqual(weekly.rows(matching: .achieved).map(\.day), [day(-1), day(0)])
        XCTAssertEqual(weekly.rows(matching: .belowGoal).map(\.day), [day(-3), day(-2)])
        XCTAssertEqual(weekly.rows(matching: .missing).map(\.day), [day(-6), day(-5), day(-4)])
        XCTAssertEqual(weekly.selection(day(-1))?.value, 30)
        XCTAssertEqual(weekly.recorded, 4)
        XCTAssertEqual(weekly.median, (29.999 + 30) / 2)
        XCTAssertTrue(weekly.exerciseSummary?.contains("2 天达成") == true)
    }

    func testExerciseFiltersPartitionInvalidDaysAndAdjacentFloatingPointGoalValues() {
        let goal = 30.0
        let weekly = readings([point(day(-6), .nan), point(day(-5), .infinity), point(day(-4), -1),
                               point(day(-3), 0), point(day(-2), goal.nextDown), point(day(-1), goal),
                               point(day(0), goal.nextUp)])
        let missing = weekly.rows(matching: .missing)
        let below = weekly.rows(matching: .belowGoal)
        let achieved = weekly.rows(matching: .achieved)
        XCTAssertEqual(missing.map(\.day), [day(-6), day(-5), day(-4)])
        XCTAssertTrue(missing.allSatisfy { $0.achieved == nil && $0.difference == nil })
        XCTAssertEqual(below.compactMap(\.value), [0, goal.nextDown])
        XCTAssertEqual(achieved.compactMap(\.value), [goal, goal.nextUp])
        XCTAssertEqual(below.last?.valueLabel, "不足 30 分钟 · 未达成")
        XCTAssertEqual(weekly.recorded, 4)
        XCTAssertEqual(weekly.selection(day(-2))?.value, goal.nextDown)
        XCTAssertEqual((missing + below + achieved).map(\.day), weekly.rows(matching: .all).map(\.day))
    }

    func testExerciseFilterReevaluatesCurrentGoalWithoutChangingPeriodOrValues() {
        let input = [point(day(-29), 30), point(day(0), 45)]
        let original = readings(input, period: .month)
        let revised = readings(input, period: .month, goal: 45)
        XCTAssertEqual(original.rows(matching: .achieved).count, 2)
        XCTAssertEqual(revised.rows(matching: .achieved).map(\.day), [day(0)])
        XCTAssertEqual(revised.rows(matching: .belowGoal).map(\.day), [day(-29)])
        XCTAssertEqual(revised.rows(matching: .missing).count, 28)
        XCTAssertEqual(revised.rows.map(\.value), original.rows.map(\.value))
        XCTAssertEqual(revised.median, original.median)
    }

    func testExerciseFiltersHandleAllMissingAndNeverFilterNonExerciseRows() {
        let empty = readings([])
        XCTAssertTrue(empty.rows(matching: .belowGoal).isEmpty)
        XCTAssertTrue(empty.rows(matching: .achieved).isEmpty)
        XCTAssertEqual(empty.rows(matching: .missing).count, 7)
        let daylight = readings([point(day(0), 40)], metric: .daylight)
        XCTAssertEqual(daylight.rows(matching: .achieved).count, 7)
    }

    func testMonthIncludesSingleOlderDayAndRespectsMidnightAndWeekCutoff() {
        let input = [point(day(-30), 60), point(day(-6).addingTimeInterval(-1), 12)]
        XCTAssertEqual(readings(input).recorded, 0)
        let month = readings(input, period: .month)
        XCTAssertEqual(month.rows.count, 30)
        XCTAssertEqual(month.rows.first?.day, day(-29))
        XCTAssertEqual(month.recorded, 1)
        XCTAssertEqual(month.median, 12)
        XCTAssertEqual(month.selection(day(-7))?.detail, "与本期中位数相同")
        XCTAssertEqual(month.selection(nil)?.valueLabel, "无记录")
    }

    func testExerciseRowsUseLocalCalendarAcrossShortAndLongDays() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, date, hours) in [(3, 10, 23), (11, 3, 25)] {
            let start = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: date)))
            let next = start.addingTimeInterval(Double(hours) * 3600)
            let points = [point(next.addingTimeInterval(-1), 0), point(next, 35)]
            let history = AnalysisHistory(at: next, calendar: local, daily: [.exercise: points])
            let series = history.series(.exercise, in: .week)
            let rows = TrendReadings(days: history.dates(in: .week), points: series.points, unit: "分钟", exerciseGoal: 30)
            XCTAssertEqual(rows.rows.suffix(2).map(\.day), [start, next])
            XCTAssertEqual(rows.rows.suffix(2).map(\.achieved), [false, true])
            XCTAssertEqual(rows.day(at: next.addingTimeInterval(-1), placement: .dayInterval), start)
        }
    }
}
