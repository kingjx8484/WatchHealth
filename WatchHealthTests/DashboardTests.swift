import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class DashboardTests: XCTestCase {
    func testNightSeriesUsesChildTimesAndKeepsWristSamplesWhole() {
        func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }
        let night = SleepSummary(segments: [
            .init(stage: .asleepCore, start: date(0), end: date(300)),
            .init(stage: .awake, start: date(100), end: date(200))
        ], within: DateInterval(start: date(0), end: date(300)))
        let identifier = UUID()
        var batch = NightSampleBatch(wrist: false)
        func aggregate() -> TimedReading {
            XCTFail("序列不应读取外层均值")
            return TimedReading(date: date(-10), value: 60)
        }
        batch.collect(id: identifier, count: 6, point: aggregate())
        batch.collect(id: UUID(), count: 1, point: TimedReading(date: date(25), value: 54))
        XCTAssertEqual(batch.seriesIDs, [identifier])
        XCTAssertEqual(batch.points.map(\.value), [54])
        let children = [TimedReading(date: date(-10), value: 120), TimedReading(date: date(0), value: 50),
                        TimedReading(date: date(50), value: 50), TimedReading(date: date(100), value: 150),
                        TimedReading(date: date(200), value: 80), TimedReading(date: date(300), value: 100)]
        let points = batch.points + children
        let report = RecoveryReport(newestFirst: NightReading.aggregate(nights: [night], hrv: points, heartRate: points))
        XCTAssertEqual(report.night.hrv, 52)
        XCTAssertEqual(report.night.heartRate, 52)
        var wrist = NightSampleBatch(wrist: true)
        wrist.collect(id: identifier, count: 6, point: TimedReading(date: date(-10), value: 36, endDate: date(310)))
        XCTAssertTrue(wrist.seriesIDs.isEmpty)
        XCTAssertEqual(wrist.points.count, 1)
        let vitals = SleepVitals(newestFirst: [night], results: [
            .pulse: .value(points), .variability: .failed, .oxygen: .empty, .wrist: .value(wrist.points)
        ])
        XCTAssertEqual(vitals.comparisons[.pulse]?.value, 52)
        XCTAssertEqual(vitals.comparisons[.wrist]?.value, 36)
        XCTAssertEqual(vitals.failed, [.variability])
        XCTAssertEqual(vitals.conclusion, .failed)
        XCTAssertEqual(vitals.status(for: .variability), "读取失败")
        XCTAssertEqual(vitals.status(for: .oxygen), "暂无")
    }

    func testSummaryMoveModeSelectsMatchingMeasurementAndGoal() {
        let summary = HKActivitySummary()
        summary.activeEnergyBurned = HKQuantity(unit: .kilocalorie(), doubleValue: 210)
        summary.activeEnergyBurnedGoal = HKQuantity(unit: .kilocalorie(), doubleValue: 420)
        summary.appleMoveTime = HKQuantity(unit: .minute(), doubleValue: 15)
        summary.appleMoveTimeGoal = HKQuantity(unit: .minute(), doubleValue: 60)
        summary.activityMoveMode = .appleMoveTime
        let timed = ActivityReadings(summary: summary).rings(energy: 99, exercise: nil)
        XCTAssertEqual(timed.moveTitle, "活动时间")
        XCTAssertEqual(timed.moveUnit, "分钟")
        XCTAssertEqual(timed.move.value, 15)
        XCTAssertEqual(timed.move.goal, 60)
        XCTAssertEqual(timed.move.fraction, 0.25)
        summary.activityMoveMode = .activeEnergy
        let energy = ActivityReadings(summary: summary).rings(energy: 99, exercise: nil)
        XCTAssertEqual(energy.moveTitle, "活动能量")
        XCTAssertEqual(energy.moveUnit, "千卡")
        XCTAssertEqual(energy.move.value, 210)
        XCTAssertEqual(energy.move.fraction, 0.5)
        let missing = ActivityReadings(usesMoveTime: true).rings(energy: 210, exercise: nil)
        XCTAssertNil(missing.move.value)
        XCTAssertNil(missing.move.fraction)
        XCTAssertEqual(missing.moveTitle, "活动时间")
        let fallback = ActivityReadings().rings(energy: 210, exercise: nil)
        XCTAssertEqual(fallback.moveTitle, "活动能量（替代值）")
        XCTAssertEqual(fallback.move.value, 210)
        XCTAssertEqual(fallback.moveUnit, "千卡")
        XCTAssertTrue(fallback.move.isReference)
    }

    func testActivityReferenceGoalsAreNotPresentedAsSystemMeasurements() {
        let fallback = ActivityReadings(hours: 0).rings(energy: nil, exercise: 10)
        XCTAssertEqual(MetricFormatter.activityGoal(fallback.move, unit: "千卡"), "千卡 · 目标 —")
        XCTAssertTrue(MetricFormatter.activityGoal(fallback.exercise, unit: "分钟").contains("参考目标"))
        XCTAssertTrue(MetricFormatter.activityGoal(fallback.stand, unit: "小时").contains("参考目标"))
        let system = ActivityReadings(minutes: 10, minuteGoal: 30).rings(energy: nil, exercise: nil)
        XCTAssertEqual(MetricFormatter.activityGoal(system.exercise, unit: "分钟"), "/ 系统目标 30 分钟")
        XCTAssertEqual(MetricFormatter.habitGoal(GoalProgress(10, goal: 45), unit: "分", personal: true), "个人目标 45分")
        XCTAssertEqual(MetricFormatter.habitGoal(GoalProgress(0, goal: 1), unit: "分", personal: false), "固定目标 1分")
        let timed = ActivityReadings(usesMoveTime: true, moveMinutes: 10).rings(energy: 300, exercise: nil)
        XCTAssertNil(timed.move.fraction)
        XCTAssertEqual(MetricFormatter.activityGoal(timed.move, unit: "分钟"), "分钟 · 目标 —")
    }

    func testStatisticsAnchorSkipsMissingMidnightAndWrongBucketFallsBackToOneLocalDay() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        let date = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 9, day: 8, hour: 12)))
        let first = try XCTUnwrap(local.dateInterval(of: .day, for: date))
        XCTAssertEqual(local.component(.hour, from: first.start), 1)
        XCTAssertEqual(first.duration, 23 * 3600)
        for period in TrendPeriod.allCases {
            let now = try XCTUnwrap(local.date(byAdding: .day, value: period.rawValue - 1, to: date))
            let days = period.dates(endingAt: now, calendar: local)
            XCTAssertEqual(days.first, first.start)
            XCTAssertEqual(DailyBuckets.anchor(in: days, calendar: local), first.end)
            XCTAssertNil(DailyBuckets.fallback(day: first.start, now: now, calendar: local, bucket: first))
            let shifted = DateInterval(start: first.start, duration: 86400)
            XCTAssertEqual(DailyBuckets.fallback(day: first.start, now: now, calendar: local, bucket: shifted), first)
            let next = try XCTUnwrap(local.dateInterval(of: .day, for: first.end))
            XCTAssertEqual(DailyBuckets.fallback(day: first.end, now: now, calendar: local, bucket: shifted), next)
            let today = local.startOfDay(for: now)
            XCTAssertEqual(DailyBuckets.fallback(day: today, now: now, calendar: local, bucket: shifted)?.end, now)
        }
    }

    func testChartPositionForFlatAndExtremeDomains() {
        let huge = Double.greatestFiniteMagnitude
        XCTAssertEqual(DashboardMath.position(0, in: (-huge)...huge), 0.5)
        XCTAssertEqual(DashboardMath.position(huge / 2, in: (-huge)...huge), 0.75, accuracy: 0.00001)
        XCTAssertEqual(DashboardMath.position(1, in: 1...1), 0.5)
        XCTAssertEqual(DashboardMath.position(.nan, in: 85...100), 0.5)
        XCTAssertEqual(DashboardMath.position(70, in: 85...100), 0)
        XCTAssertEqual(DashboardMath.position(105, in: 85...100), 1)
        XCTAssertEqual(DashboardMath.position(92.5, in: 85...100), 0.5)
    }

    func testInvalidGoalsAndMalformedSummaryUseNoProgressOrFallback() {
        for goal in [Double.nan, .infinity, 0, -1] {
            let progress = GoalProgress(30, goal: goal)
            XCTAssertNil(progress.fraction)
            XCTAssertFalse(progress.achieved)
        }
        let summary = ActivityReadings(calories: -1, minutes: .nan, hours: .infinity, calorieGoal: 0, minuteGoal: -5)
        let rings = summary.rings(energy: 125, exercise: 0)
        XCTAssertEqual(rings.move.fraction, 0.25)
        XCTAssertEqual(rings.exercise.fraction, 0)
        XCTAssertNil(rings.stand.value)
        XCTAssertEqual(DashboardMath.fraction(.greatestFiniteMagnitude, of: .leastNonzeroMagnitude), 1)
    }

    func testDashboardDayRejectsOldTimezoneAndMidnightButNotRepeatedHour() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let midnight = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 11, day: 3)))
        let first = DashboardDay(at: midnight.addingTimeInterval(5400), calendar: local)
        XCTAssertEqual(first, DashboardDay(at: midnight.addingTimeInterval(9000), calendar: local))
        XCTAssertNotEqual(first, DashboardDay(at: midnight.addingTimeInterval(-1), calendar: local))
        var other = local
        other.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        XCTAssertNotEqual(first, DashboardDay(at: midnight.addingTimeInterval(43200), calendar: other))
    }

    func testQueuedAuthorizationSurvivesOrdinaryRefreshesAndIsConsumedOnce() {
        var queue = RefreshQueue()
        XCTAssertNil(queue.take())
        let selection: Set<String> = [HealthMetric.sleep.id]
        queue.enqueue(requesting: [])
        queue.enqueue(requesting: selection)
        queue.enqueue(requesting: [])
        XCTAssertEqual(queue.take(), selection)
        XCTAssertNil(queue.take())
        queue.enqueue(requesting: [])
        queue.enqueue(requesting: [])
        XCTAssertEqual(queue.take(), Set<String>())
        XCTAssertNil(queue.take())
    }

    func testRoutesCoverAllMetricsWithoutMixingSleepAndECG() {
        let routes = HealthMetric.all.map { DashboardRoute(metric: $0) }
        XCTAssertEqual(Set(routes).count, HealthMetric.all.count)
        XCTAssertEqual(DashboardRoute(metric: .sleep), .sleep)
        XCTAssertEqual(DashboardRoute(metric: .ecg), .metric(HealthMetric.ecg.id))
        for metric in HealthMetric.bodyMetrics {
            XCTAssertEqual(DashboardRoute(metric: metric), .metric(metric.id))
        }
    }
    func testWeekPreservesMissingDaysAndBaselineExcludesToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 5, hour: 15)))
        func point(_ offset: Int, _ value: Double) throws -> MetricTrend.Point {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: now))
            return MetricTrend.Point(day: date, value: value, minimum: nil, maximum: nil, series: 0)
        }
        let points = try [point(0, 100), point(-2, 60), point(-6, 50), point(-3, .nan), point(-28, 40), point(-29, 2)]
        let history = MetricHistory(points: points, at: now, calendar: calendar)
        XCTAssertEqual(history.week, [50, nil, nil, nil, 60, nil, 100])
        XCTAssertEqual(history.baseline, 50)
        let empty = MetricHistory(points: [], at: now, calendar: calendar)
        XCTAssertNil(empty.baseline)
        XCTAssertEqual(empty.week, Array(repeating: nil, count: 7))
    }

    func testGoalProgressClipsWithoutInventingValues() {
        XCTAssertNil(GoalProgress(nil, goal: 30).fraction)
        XCTAssertNil(GoalProgress(-1, goal: 30).value)
        XCTAssertNil(GoalProgress(.nan, goal: 30).value)
        XCTAssertEqual(GoalProgress(0, goal: 30).fraction, 0)
        XCTAssertEqual(GoalProgress(15, goal: 30).fraction, 0.5)
        XCTAssertFalse(GoalProgress(10, goal: 0).achieved)
        let above = GoalProgress(31, goal: 30)
        XCTAssertEqual(above.value, 31)
        XCTAssertEqual(above.fraction, 1)
        XCTAssertTrue(above.achieved)
    }

    func testHabitSummaryDoesNotCountMissingOrInvalidProgressAsUnmet() {
        let empty = DailyHabits(sleepSeconds: nil, steps: nil, daylight: nil, exercise: nil, breaths: nil)
        XCTAssertEqual(empty.completionLabel, "暂无可评估项")
        let partial = DailyHabits(sleepSeconds: nil, steps: 8000, daylight: 0, exercise: nil, breaths: nil)
        XCTAssertEqual(partial.completionLabel, "可评估 2 项，达成 1 项")
        let invalid = DailyHabits(sleepSeconds: nil, steps: 500, daylight: .nan, exercise: -1, breaths: nil,
                                  goals: HabitGoals(steps: 0))
        XCTAssertEqual(invalid.completionLabel, "暂无可评估项")
    }

    func testHabitSummaryKeepsRecordedZeroAndCompleteFiveItemCounts() {
        let recorded = DailyHabits(sleepSeconds: nil, steps: nil, daylight: nil, exercise: nil, breaths: 0)
        XCTAssertEqual(recorded.completionLabel, "可评估 1 项，达成 0 项")
        let noneMet = DailyHabits(sleepSeconds: 3600, steps: 0, daylight: 0, exercise: 0, breaths: 0)
        XCTAssertEqual(noneMet.completionLabel, "0/5 达成")
        let allMet = DailyHabits(sleepSeconds: 25200, steps: 8000, daylight: 30, exercise: 30, breaths: 1)
        XCTAssertEqual(allMet.completionLabel, "5/5 达成")
    }

    func testFiveHabitsUseSeparateGoalsAndSkipMissingValues() {
        let all = DailyHabits(sleepSeconds: 25200, steps: 8000, daylight: 30, exercise: 30, breaths: 1)
        XCTAssertEqual(all.completed, 5)
        XCTAssertEqual(all.sleep.value, 7)
        let partial = DailyHabits(sleepSeconds: 25199, steps: 8001, daylight: nil, exercise: 31, breaths: 0)
        XCTAssertEqual(partial.completed, 2)
        XCTAssertNil(partial.daylight.fraction)
        let custom = HabitGoals(sleepHours: 8, steps: 10000, daylightMinutes: 15, exerciseMinutes: 40, breathingMinutes: 2)
        let adjusted = DailyHabits(sleepSeconds: 25200, steps: 8000, daylight: 30, exercise: 30, breaths: 1, goals: custom)
        XCTAssertEqual(adjusted.completed, 1)
        XCTAssertEqual(adjusted.breathing.fraction, 0.5)
    }

    func testRingsPreferSummaryAndFallBackPerField() {
        let summary = ActivityReadings(calories: 240, minutes: 0, hours: 6, calorieGoal: 600, minuteGoal: 45, hourGoal: 10)
        let rings = summary.rings(energy: 99, exercise: 10)
        XCTAssertEqual(rings.move.value, 240)
        XCTAssertEqual(rings.move.goal, 600)
        XCTAssertEqual(rings.exercise.value, 0)
        XCTAssertEqual(rings.exercise.goal, 45)
        XCTAssertEqual(rings.stand.fraction, 0.6)
        let fallback = ActivityReadings(minuteGoal: 0, hourGoal: .nan).rings(energy: 120, exercise: 15)
        XCTAssertEqual(fallback.move.value, 120)
        XCTAssertEqual(fallback.move.goal, 500)
        XCTAssertEqual(fallback.exercise.fraction, 0.5)
        XCTAssertEqual(fallback.stand.goal, 12)
        XCTAssertNil(fallback.stand.value)
        XCTAssertNil(ActivityReadings().rings(energy: nil, exercise: nil).exercise.fraction)
    }

    func testStandingHoursDeduplicateSourcesAndDistinguishIdleFromNoData() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let start = Date(timeIntervalSince1970: 0)
        let samples: [(date: Date, stood: Bool)] = [
            (start, true), (start.addingTimeInterval(50), true),
            (start.addingTimeInterval(3600), false), (start.addingTimeInterval(7200), true)
        ]
        XCTAssertEqual(ActivityReadings.stoodHours(samples, calendar: calendar), 2)
        XCTAssertEqual(ActivityReadings.stoodHours([(start, false)], calendar: calendar), 0)
        XCTAssertNil(ActivityReadings.stoodHours([], calendar: calendar))
    }

    func testOxygenUptakeBandsRequireAPositiveReading() {
        XCTAssertNil(OxygenUptakeBand(value: nil))
        XCTAssertNil(OxygenUptakeBand(value: 0))
        XCTAssertEqual(OxygenUptakeBand(value: 29.9), .low)
        XCTAssertEqual(OxygenUptakeBand(value: 30), .medium)
        XCTAssertEqual(OxygenUptakeBand(value: 40), .good)
        XCTAssertEqual(OxygenUptakeBand(value: 50), .excellent)
    }

    func testDashboardReadTypesAndUnitsDoNotRequireAHealthStore() {
        let identifiers: [HKQuantityTypeIdentifier] = [.timeInDaylight, .appleExerciseTime, .heartRateRecoveryOneMinute, .bodyMass]
        let types = HealthKitManager.dashboardReadTypes
        XCTAssertEqual(HealthMetric.all.count, 27)
        XCTAssertEqual(types.count, 29)
        XCTAssertTrue(types.contains(HKObjectType.activitySummaryType()))
        XCTAssertTrue(types.contains(HKCategoryType(.appleStandHour)))
        for identifier in identifiers {
            XCTAssertTrue(types.contains(HKQuantityType(identifier)))
        }
        for metric in HealthMetric.all {
            XCTAssertTrue(types.contains(metric.sampleType), metric.title)
            if case .quantity(let type, let unit) = metric.source {
                XCTAssertTrue(type.is(compatibleWith: unit.healthKitUnit), metric.title)
            }
        }
        XCTAssertEqual(HealthMetric.bodyMetrics.count, 10)
        XCTAssertEqual(Set(HealthMetric.all.map(\.id)).count, HealthMetric.all.count)
    }
}
