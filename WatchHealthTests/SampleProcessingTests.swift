import Foundation
import XCTest
@testable import WatchHealth

final class SampleProcessingTests: XCTestCase {
    private let midnight = Date(timeIntervalSince1970: 0)

    private func record(_ number: Double, at start: TimeInterval, duration: TimeInterval = 0, id: UUID = UUID()) -> SampleRecord {
        SampleRecord(
            id: id, startDate: midnight.addingTimeInterval(start), endDate: midnight.addingTimeInterval(start + duration),
            value: .quantity(number), deviceName: "测试设备"
        )
    }

    func testMergeReplacesDuplicatesAppliesDeletionsAndExpiresOldRows() throws {
        let expired = record(1, at: -1)
        let boundary = record(2, at: 0)
        let removed = record(3, at: 10)
        let previous = record(4, at: 20)
        let replacement = record(5, at: 20, id: previous.id)
        let additions = [replacement, removed, replacement]
        let merged = SampleProcessing.merge(
            [previous, expired, removed, boundary], additions: additions, deleted: [removed.id], since: midnight
        )
        XCTAssertEqual(merged.map(\.id), [previous.id, boundary.id])
        let newest = try XCTUnwrap(merged.first)
        guard case .quantity(let number) = newest.value else { return XCTFail("应为数值样本") }
        XCTAssertEqual(number, 5)
        let replay = SampleProcessing.merge(merged, additions: additions, deleted: [removed.id], since: midnight)
        XCTAssertEqual(replay.map(\.id), merged.map(\.id))
    }

    func testDailyAggregationUsesStartForSumAndCountAndEndForAverage() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let nextDay = midnight.addingTimeInterval(86_400)
        let samples = [record(4, at: 5), record(6, at: 86_390, duration: 20), record(10, at: 86_500)]
        XCTAssertEqual(SampleProcessing.dailyValues(samples, aggregation: .sum, calendar: calendar),
                       [midnight: 10, nextDay: 10])
        XCTAssertEqual(SampleProcessing.dailyValues(samples, aggregation: .average, calendar: calendar),
                       [midnight: 4, nextDay: 8])
        XCTAssertEqual(SampleProcessing.dailyValues(samples, aggregation: .count, calendar: calendar),
                       [midnight: 2, nextDay: 1])
    }

    func testRangeIncludesTodayAcrossDaylightSavingAndLeapDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 12, hour: 20)))
        XCTAssertEqual(SampleRange.week.start(at: now, calendar: calendar),
                       calendar.date(from: DateComponents(year: 2024, month: 3, day: 6)))
        XCTAssertEqual(SampleRange.month.start(at: now, calendar: calendar),
                       calendar.date(from: DateComponents(year: 2024, month: 2, day: 12)))
        XCTAssertNil(SampleRange.all.start(at: now, calendar: calendar))
    }

    func testCacheRoundTripPreservesSampleIdentityAndValue() throws {
        let original = record(0.98, at: 10, duration: 15)
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SampleRecord.self, from: encoded)
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.endDate, original.endDate)
        XCTAssertEqual(decoded.deviceName, original.deviceName)
        guard case .quantity(let number) = decoded.value else { return XCTFail("应保留数值类型") }
        XCTAssertEqual(number, 0.98)
    }
}
