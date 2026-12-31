import Foundation
import XCTest
@testable import WatchHealth

final class ExerciseHeartRateZonesTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 0)

    private func date(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    private func sample(_ offset: Double, _ value: Double, end: Double? = nil) -> TimedReading {
        TimedReading(date: date(offset), value: value, endDate: end.map { date($0) })
    }

    private func windows(_ samples: [TimedReading]) throws -> ExerciseWindows {
        try XCTUnwrap(ExerciseWindows(samples: samples, within: DateInterval(start: start, end: date(600))))
    }

    func testExerciseSameStartPrefersLongestPulseThenHigherRateWithoutInflatingPeak() throws {
        let exercise = try windows([sample(0, 1, end: 60)])
        let short = sample(0, 230, end: 20)
        let lower = sample(0, 120, end: 40)
        let higher = sample(0, 150, end: 40)
        let finish = sample(40, 200, end: 60)
        let orders = [[short, lower, higher], [short, higher, lower], [lower, short, higher],
                      [lower, higher, short], [higher, short, lower], [higher, lower, short]]
        for order in orders {
            let zones = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: order + [finish]))
            XCTAssertEqual(zones.peak, 200)
            XCTAssertEqual(zones.coveredSeconds, 60)
            XCTAssertEqual(zones.seconds(in: .second), 0)
            XCTAssertEqual(zones.seconds(in: .third), 40)
            XCTAssertEqual(zones.seconds(in: .fifth), 20)
        }
    }

    func testExerciseThreeWindowsRestoreLongPulseAfterEachBreakAndExcludeRestPeak() throws {
        let exercise = try windows([sample(120, 1, end: 160), sample(0, 1, end: 40), sample(60, 1, end: 100)])
        let pulse = [sample(45, 240, end: 55), sample(90, 200, end: 130),
                     sample(-10, 100, end: 170), sample(25, 160, end: 75)]
        let zones = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: pulse))
        XCTAssertEqual(exercise.intervals.count, 3)
        XCTAssertEqual(zones.peak, 200)
        XCTAssertEqual(zones.coveredSeconds, 120)
        XCTAssertEqual(zones.seconds(in: .first), 70)
        XCTAssertEqual(zones.seconds(in: .fourth), 30)
        XCTAssertEqual(zones.seconds(in: .fifth), 20)
    }

    func testExercisePointGapAtMinuteBoundaryOverridesOnlyItsCoveredPartOfLongPulse() throws {
        let exercise = try windows([sample(0, 2, end: 100)])
        let baseline = sample(0, 100, end: 100)
        for gap in [59.75, 60.0, 60.25] {
            let points = [sample(10, 150), sample(10 + gap, 200)]
            let zones = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: points + [baseline]))
            XCTAssertEqual(zones.coveredSeconds, 100)
            if gap <= 60 {
                XCTAssertEqual(zones.peak, 200)
                XCTAssertEqual(zones.seconds(in: .first), 100 - gap)
                XCTAssertEqual(zones.seconds(in: .third), gap)
                XCTAssertEqual(zones.seconds(in: .fifth), 0)
            } else {
                XCTAssertEqual(zones.peak, 100)
                XCTAssertEqual(zones.seconds(in: .fifth), 100)
                XCTAssertNil(ExerciseHeartRateZones(windows: exercise, heartRates: points))
            }
        }
    }

    func testExercisePercentageBoundariesBelongToTheHigherZone() {
        typealias Zone = ExerciseHeartRateZones.Zone
        let cases: [(Double, Zone, Zone)] = [
            (120, .first, .second), (140, .second, .third), (160, .third, .fourth), (180, .fourth, .fifth)
        ]
        for (boundary, lower, upper) in cases {
            XCTAssertEqual(Zone(rate: boundary.nextDown, peak: 200), lower)
            XCTAssertEqual(Zone(rate: boundary, peak: 200), upper)
            XCTAssertEqual(Zone(rate: boundary.nextUp, peak: 200), upper)
        }
        XCTAssertEqual(Zone(rate: 200, peak: 200), .fifth)
    }

    func testExerciseFractionalThresholdsDoNotRoundBeforeClassification() {
        typealias Zone = ExerciseHeartRateZones.Zone
        XCTAssertEqual(Zone(rate: 109.6, peak: 137), .fourth)
        XCTAssertEqual(Zone(rate: Double(109.6).nextDown, peak: 137), .third)
        XCTAssertEqual(Zone(rate: Double(42.7).nextDown, peak: 61), .second)
        XCTAssertEqual(Zone(rate: 42.7, peak: 61), .third)
    }

    func testExerciseZonesUseElapsedSecondsRatherThanSampleCountsInAnyOrder() throws {
        let exercise = try windows([sample(0, 3, end: 180)])
        let pulse = [sample(60, 180), sample(10, 120), sample(100, 200, end: 150),
                     sample(0, 119), sample(30, 160), sample(25, 140)]
        for order in [pulse, Array(pulse.reversed())] {
            let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: order))
            XCTAssertEqual(result.peak, 200)
            XCTAssertEqual(result.coveredSeconds, 150)
            XCTAssertEqual(result.seconds(in: .first), 10)
            XCTAssertEqual(result.seconds(in: .second), 15)
            XCTAssertEqual(result.seconds(in: .third), 5)
            XCTAssertEqual(result.seconds(in: .fourth), 30)
            XCTAssertEqual(result.seconds(in: .fifth), 90)
        }
    }

    func testExerciseMissingOrUnusablePulseNeverCreatesFiveZeroDurations() throws {
        let exercise = try windows([sample(30, 1, end: 90)])
        XCTAssertNil(ExerciseHeartRateZones(windows: exercise, heartRates: []))
        XCTAssertNil(ExerciseHeartRateZones(windows: exercise, heartRates: [sample(45, 120)]))
        let invalid = [sample(0, 200), sample(29, 100), sample(30, 0), sample(31, -2), sample(32, .infinity),
                       sample(33, .nan), sample(35, 90, end: 34), sample(90, 200), sample(91, 180, end: 95)]
        XCTAssertNil(ExerciseHeartRateZones(windows: exercise, heartRates: invalid))
    }

    func testExerciseIntervalsSkipUnlocatedMinutesAndMergeOnlyTouchingOrOverlappingTime() throws {
        let day = DateInterval(start: start, end: date(600))
        let invalid = [sample(0, 0, end: 60), sample(30, 1), sample(50, .nan, end: 80),
                       sample(90, 1, end: 89), sample(90, 1, end: 90), sample(100, 1, end: 300)]
        XCTAssertNil(ExerciseWindows(samples: [], within: day))
        XCTAssertNil(ExerciseWindows(samples: invalid, within: day))
        let merged = try windows(invalid + [sample(570, 1, end: 630), sample(60, 1, end: 120),
                                            sample(-30, 1, end: 30), sample(0, 1, end: 60), sample(0, 1, end: 60)])
        XCTAssertEqual(merged.span, day)
        XCTAssertEqual(merged.intervals, [DateInterval(start: start, end: date(120)),
                                          DateInterval(start: date(570), end: date(600))])
    }

    func testExerciseGapLimitAndLastPointDoNotFillUnobservedTime() throws {
        let exercise = try windows([sample(0, 4, end: 240)])
        let points = [sample(0, 100, end: 0), sample(60, 200), sample(121, 220), sample(210, 240)]
        let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: points))
        XCTAssertEqual(result.coveredSeconds, 60)
        XCTAssertEqual(result.peak, 200)
        XCTAssertEqual(result.seconds(in: .first), 60)
        XCTAssertEqual(result.seconds(in: .fifth), 0)
        XCTAssertNil(ExerciseHeartRateZones(windows: exercise, heartRates: Array(points.dropFirst())))
    }

    func testExerciseBreaksDoNotBridgeEvenShortPulseGapsOrIncludeRestingPeaks() throws {
        let exercise = try windows([sample(80, 1, end: 140), sample(0, 1, end: 60)])
        let pulse = [sample(10, 90), sample(50, 120), sample(65, 240), sample(80, 150),
                     sample(100, 150, end: 170), sample(140, 220)]
        let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: pulse))
        XCTAssertEqual(result.peak, 150)
        XCTAssertEqual(result.coveredSeconds, 100)
        XCTAssertEqual(result.seconds(in: .second), 40)
        XCTAssertEqual(result.seconds(in: .fifth), 60)
    }

    func testExerciseDuplicateAndOverlappingPulseIntervalsCountEachSecondOnce() throws {
        let exercise = try windows([sample(0, 1, end: 60)])
        let pulse = [sample(30, 180, end: 90), sample(10, 90, end: 55),
                     sample(10, 90, end: 55), sample(30, 180)]
        let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: pulse))
        XCTAssertEqual(result.coveredSeconds, 50)
        XCTAssertEqual(result.seconds(in: .first), 20)
        XCTAssertEqual(result.seconds(in: .fifth), 30)
    }

    func testExercisePointAndIntervalAtSameInstantUseOneConsistentPeak() throws {
        let exercise = try windows([sample(0, 1, end: 60)])
        let samples = [sample(0, 90), sample(20, 230), sample(20, 150, end: 30)]
        for order in [samples, Array(samples.reversed())] {
            let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: order))
            XCTAssertEqual(result.peak, 150)
            XCTAssertEqual(result.coveredSeconds, 30)
            XCTAssertEqual(result.seconds(in: .second), 20)
            XCTAssertEqual(result.seconds(in: .fifth), 10)
        }
    }

    func testExerciseFractionalPulseDurationSurvivesWithoutTrailingExtrapolation() throws {
        let exercise = try windows([sample(0, 1, end: 60)])
        let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: [sample(59.75, 95, end: 80)]))
        XCTAssertEqual(result.coveredSeconds, 0.25)
        XCTAssertEqual(result.seconds(in: .fifth), 0.25)
        XCTAssertEqual(result.seconds(in: .fourth), 0)
    }

    func testExerciseIntervalPulseSpanningTwoWindowsCountsOnlyTheIntersections() throws {
        let exercise = try windows([sample(60, 0.5, end: 90), sample(10, 0.5, end: 40)])
        let pulse = [sample(70, 200, end: 110), sample(0, 120, end: 70)]
        let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: pulse))
        XCTAssertEqual(result.coveredSeconds, 60)
        XCTAssertEqual(result.seconds(in: .second), 40)
        XCTAssertEqual(result.seconds(in: .fifth), 20)
    }

    func testExerciseNestedPulseIntervalsRestoreEarlierCoverageWithoutDoubleCounting() throws {
        let exercise = try windows([sample(0, 2, end: 120)])
        let pulse = [sample(25, 160, end: 65), sample(10, 100, end: 80), sample(30, 200, end: 40)]
        let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: pulse))
        XCTAssertEqual(result.coveredSeconds, 70)
        XCTAssertEqual(result.peak, 200)
        XCTAssertEqual(result.seconds(in: .first), 30)
        XCTAssertEqual(result.seconds(in: .fourth), 30)
        XCTAssertEqual(result.seconds(in: .fifth), 10)
    }

    func testExerciseTouchingIntervalsAndOutsidePointsNeverSupplyAPeakOrDuration() throws {
        let exercise = try windows([sample(10, 1, end: 50)])
        let outside = [sample(-5, 230, end: 10), sample(9, 220), sample(50, 210, end: 60)]
        XCTAssertNil(ExerciseHeartRateZones(windows: exercise, heartRates: outside + [sample(30, 90)]))
        let pulse = outside + [sample(30, 90), sample(40, 100)]
        let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: pulse))
        XCTAssertEqual(result.peak, 100)
        XCTAssertEqual(result.coveredSeconds, 10)
        XCTAssertEqual(result.seconds(in: .fifth), 10)
    }

    func testExerciseMalformedDatesCannotBreakOrderingOrOverrideValidCoverage() throws {
        let malformed = [sample(.nan, 200), sample(10, 190, end: .infinity), sample(20, 180, end: .nan)]
        let exercise = try windows(malformed + [sample(0, 1, end: 60)])
        XCTAssertEqual(exercise.intervals, [DateInterval(start: start, end: date(60))])
        let pulse = malformed + [sample(0, 100), sample(30, 125)]
        let result = try XCTUnwrap(ExerciseHeartRateZones(windows: exercise, heartRates: pulse))
        XCTAssertEqual(result.peak, 125)
        XCTAssertEqual(result.seconds(in: .fourth), 30)
        XCTAssertEqual(result.coveredSeconds, 30)
    }

    func testExerciseQueryWindowHonorsLocalDayLengthAndCurrentCutoff() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Denver"))
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            let local = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            let next = local.addingTimeInterval(Double(hours) * 3600)
            let complete = ExerciseWindows.dayInterval(for: local, through: next.addingTimeInterval(1), calendar: calendar)
            XCTAssertEqual(complete, DateInterval(start: local, end: next))
            let cutoff = local.addingTimeInterval(123)
            XCTAssertEqual(ExerciseWindows.dayInterval(for: local, through: cutoff, calendar: calendar)?.end, cutoff)
            XCTAssertNil(ExerciseWindows.dayInterval(for: local, through: local, calendar: calendar))
            XCTAssertNil(ExerciseWindows.dayInterval(for: cutoff, through: next, calendar: calendar))
        }
    }

    func testExerciseZoneDayFollowsChartSelectionNotFilteredRowsOrOtherMinuteMetrics() throws {
        let days = [date(0), date(86400), date(172800), date(259200)]
        let points = [0.0, 19.5, 30.0].enumerated().map { index, value in
            MetricTrend.Point(day: days[index], value: value, minimum: nil, maximum: nil, series: 0)
        }
        let readings = TrendReadings(days: days, points: points, unit: "分钟", exerciseGoal: 30)
        XCTAssertNil(readings.selection(nil)?.exerciseDay)
        let zero = try XCTUnwrap(readings.selection(days[0]))
        XCTAssertEqual(zero.value, 0)
        XCTAssertNil(zero.exerciseDay)
        XCTAssertEqual(readings.rows(matching: .belowGoal).compactMap(\.exerciseDay), [days[1]])
        XCTAssertEqual(readings.rows(matching: .achieved).compactMap(\.exerciseDay), [days[2]])
        XCTAssertEqual(readings.rows(matching: .missing).map(\.day), [days[3]])
        XCTAssertEqual(readings.selection(days[1])?.exerciseDay, days[1])
        XCTAssertEqual(readings.median, 19.5)
        let daylight = TrendReadings(days: days, points: points, unit: "分钟")
        XCTAssertNil(daylight.selection(days[2])?.exerciseDay)
    }
}
