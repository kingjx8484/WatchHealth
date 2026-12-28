import Foundation
import XCTest
@testable import WatchHealth

final class MetricHistoryTests: XCTestCase {
    func testSparklineScaleRequiresAFiniteReadingEvenWithBaseline() {
        XCTAssertNil(SparklineScale(values: [], baseline: 70))
        XCTAssertNil(SparklineScale(values: [nil, .nan, .infinity, -.infinity], baseline: 70))
        let single = SparklineScale(values: [nil, 0, nil], baseline: .infinity)
        XCTAssertEqual(single?.domain, 0.0...0.0)
        XCTAssertNil(single?.reference)
    }

    func testSparklineScaleIncludesReferencesWithoutFillingMissingSlots() throws {
        let values: [Double?] = [nil, 5, -2, nil, .nan, 1]
        let above = try XCTUnwrap(SparklineScale(values: values, baseline: 9))
        XCTAssertEqual(above.domain, -2.0...9.0)
        XCTAssertEqual(above.reference, 9)
        XCTAssertEqual(SparklineScale(values: values, baseline: -6)?.domain, -6.0...5.0)
        XCTAssertEqual(SparklineScale(values: values, baseline: nil)?.domain, -2.0...5.0)
    }

    private let now = Date(timeIntervalSince1970: 1_720_008_000)

    private func point(_ day: Date, _ value: Double) -> MetricTrend.Point {
        MetricTrend.Point(day: day, value: value, minimum: nil, maximum: nil, series: 0)
    }

    func testEmptyAndOnePointProduceSevenSlotsWithoutFillingGaps() {
        let empty = MetricHistory(points: [], at: now, calendar: .current)
        XCTAssertFalse(empty.hasWeekData)
        XCTAssertNil(empty.baseline)
        let single = MetricHistory(points: [point(now, 73)], at: now, calendar: .current)
        XCTAssertEqual(single.week, [nil, nil, nil, nil, nil, nil, 73])
        XCTAssertNil(single.baseline)
        XCTAssertTrue(single.hasWeekData)
    }

    func testMultipleIntradayValuesUseOneDailyMeanAndDaysHaveEqualBaselineWeight() throws {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        let earlier = try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: start))
        let input = [point(start.addingTimeInterval(-10), 30), point(earlier, 100), point(start.addingTimeInterval(-50), 50),
                     point(start.addingTimeInterval(-20), .infinity), point(now, 10)]
        let history = MetricHistory(points: input, at: now, calendar: calendar)
        XCTAssertEqual(history.week, [nil, nil, nil, nil, 100, 40, 10])
        XCTAssertEqual(history.baseline, 70)
        XCTAssertEqual(history.week, MetricHistory(points: Array(input.reversed()), at: now, calendar: calendar).week)
    }

    func testNoRecentPointCanStillHaveHistoricalReference() throws {
        let calendar = Calendar.current
        let past = try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: now))
        let history = MetricHistory(points: [point(past, 62)], at: now, calendar: calendar)
        XCTAssertFalse(history.hasWeekData)
        XCTAssertEqual(history.baseline, 62)
    }

    func testInvalidDatesFutureReadingsAndInvalidRestingRatesAreIgnored() {
        let start = Calendar.current.startOfDay(for: now)
        let input = [point(start.addingTimeInterval(-1), -3), point(start.addingTimeInterval(-2), 0),
                     point(Date(timeIntervalSinceReferenceDate: .nan), 10), point(now.addingTimeInterval(1), 101),
                     point(now, .nan), point(now, 65)]
        let history = MetricHistory(points: input, at: now, calendar: .current, positiveOnly: true)
        XCTAssertEqual(history.week.compactMap { $0 }, [65])
        XCTAssertNil(history.baseline)
    }

    func testLargeFiniteReadingsDoNotOverflowDailyMean() {
        let high = Double.greatestFiniteMagnitude
        let input = [point(now, high), point(now, high)]
        let result = MetricHistory(points: input, at: now, calendar: .current)
        XCTAssertEqual(result.week.compactMap { $0 }, [high])
        let opposite = MetricHistory(points: [point(now, high), point(now, -high)], at: now, calendar: .current)
        XCTAssertEqual(opposite.week.compactMap { $0 }, [0])
    }

    func testSpringDayBoundarySeparatesSamplesOneSecondApart() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10)))
        let midnight = start.addingTimeInterval(23 * 3600)
        let input = [point(start, 50), point(midnight.addingTimeInterval(-1), 70), point(midnight, 90)]
        let history = MetricHistory(points: input, at: midnight, calendar: calendar)
        XCTAssertEqual(history.week, [nil, nil, nil, nil, nil, 60, 90])
        XCTAssertEqual(history.baseline, 60)
    }
}
