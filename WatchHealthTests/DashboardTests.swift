import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class DashboardTests: XCTestCase {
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
        XCTAssertEqual(rings.energy.fraction, 0.25)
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
        queue.enqueue(requestAccess: false)
        queue.enqueue(requestAccess: true)
        queue.enqueue(requestAccess: false)
        XCTAssertEqual(queue.take(), .requestAccess)
        XCTAssertNil(queue.take())
        queue.enqueue(requestAccess: false)
        queue.enqueue(requestAccess: false)
        XCTAssertEqual(queue.take(), .refresh)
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
        XCTAssertEqual(rings.energy.value, 240)
        XCTAssertEqual(rings.energy.goal, 600)
        XCTAssertEqual(rings.exercise.value, 0)
        XCTAssertEqual(rings.exercise.goal, 45)
        XCTAssertEqual(rings.stand.fraction, 0.6)
        let fallback = ActivityReadings(minuteGoal: 0, hourGoal: .nan).rings(energy: 120, exercise: 15)
        XCTAssertEqual(fallback.energy.value, 120)
        XCTAssertEqual(fallback.energy.goal, 500)
        XCTAssertEqual(fallback.exercise.fraction, 0.5)
        XCTAssertEqual(fallback.stand.goal, 12)
        XCTAssertNil(fallback.stand.value)
        XCTAssertNil(ActivityReadings().rings(energy: nil, exercise: nil).exercise.fraction)
    }

    func testStandingHoursDeduplicateSourcesAndDistinguishIdleFromNoData() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let start = Date(timeIntervalSince1970: 0)
        let samples = [(start, true), (start.addingTimeInterval(50), true),
                       (start.addingTimeInterval(3600), false), (start.addingTimeInterval(7200), true)]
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
