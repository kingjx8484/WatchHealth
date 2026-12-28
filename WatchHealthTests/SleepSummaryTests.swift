import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class SleepSummaryTests: XCTestCase {
    private let midnight = Date(timeIntervalSince1970: 0)

    private func segment(_ stage: HKCategoryValueSleepAnalysis, _ start: Double, _ end: Double) -> SleepSummary.Segment {
        SleepSummary.Segment(
            stage: stage, start: midnight.addingTimeInterval(start * 60), end: midnight.addingTimeInterval(end * 60)
        )
    }

    func testOverlapsPreferAwakeAndNeverDoubleCount() {
        let interval = DateInterval(start: midnight, duration: 120 * 60)
        let summary = SleepSummary(segments: [
            segment(.asleepREM, 90, 120), segment(.asleepCore, 0, 60), segment(.awake, 15, 25),
            segment(.asleepCore, 0, 60), segment(.asleepDeep, 60, 90), segment(.inBed, 0, 120)
        ], within: interval)
        XCTAssertEqual(summary.segments.map(\.stage), [.asleepCore, .awake, .asleepCore, .asleepDeep, .asleepREM])
        XCTAssertEqual(summary.duration(for: .awake), 10 * 60)
        XCTAssertEqual(summary.duration(for: .asleepCore), 50 * 60)
        XCTAssertEqual(summary.duration(for: .asleepDeep), 30 * 60)
        XCTAssertEqual(summary.duration(for: .asleepREM), 30 * 60)
        XCTAssertEqual(summary.asleepDuration, 110 * 60)
        XCTAssertEqual(summary.totalDuration, 120 * 60)
    }

    func testClipsBothEndsAndDoesNotFillGaps() {
        let interval = DateInterval(start: midnight.addingTimeInterval(-1_800), duration: 3_600)
        let summary = SleepSummary(segments: [
            segment(.asleepDeep, -50, -10), segment(.asleepDeep, -10, 5),
            segment(.asleepREM, 10, 60), segment(.asleepUnspecified, 5, 10)
        ], within: interval)
        XCTAssertEqual(summary.segments.count, 2)
        XCTAssertEqual(summary.segments.first?.start, interval.start)
        XCTAssertEqual(summary.segments.last?.end, interval.end)
        XCTAssertEqual(summary.asleepDuration, 55 * 60)
        XCTAssertEqual(summary.totalDuration, summary.asleepDuration)
    }

    func testInBedUnspecifiedAndEmptyIntervalsAreNotStagedSleep() {
        let summary = SleepSummary(segments: [
            segment(.inBed, 0, 60), segment(.asleepUnspecified, 0, 60),
            segment(.asleepREM, 1, 1), segment(.asleepDeep, -5, 0)
        ], within: DateInterval(start: midnight, duration: 3_600))
        XCTAssertTrue(summary.segments.isEmpty)
        XCTAssertEqual(summary.totalDuration, 0)
        XCTAssertEqual(summary.asleepDuration, 0)
    }

    func testClippingDoesNotReverseSourcePriorityAndAdjacentWinnersMerge() {
        let records = [segment(.asleepCore, -60, 5), segment(.asleepDeep, 0, 10),
                       segment(.asleepDeep, 10, 20), segment(.asleepCore, 15, 80),
                       segment(.awake, 8, 9), segment(.awake, 8, 9)]
        let interval = DateInterval(start: midnight, duration: 20 * 60)
        for input in [records, Array(records.reversed())] {
            let result = SleepSummary(segments: input, within: interval)
            XCTAssertEqual(result.segments.map(\.stage), [.asleepDeep, .awake, .asleepDeep])
            XCTAssertEqual(result.segments.map(\.duration), [480, 60, 660])
            XCTAssertEqual(result.totalDuration, interval.duration)
        }
    }

    func testInvalidDatesReversedAndZeroLengthIntervalsCannotManufactureSleep() {
        let earlier = Date(timeIntervalSinceReferenceDate: -.infinity)
        let later = Date(timeIntervalSinceReferenceDate: .infinity)
        let invalid = Date(timeIntervalSinceReferenceDate: .nan)
        let records: [SleepSummary.Segment] = [
            .init(stage: .asleepDeep, start: earlier, end: later),
            .init(stage: .asleepCore, start: midnight, end: later),
            .init(stage: .asleepUnspecified, start: invalid, end: later),
            segment(.asleepREM, 20, 15), segment(.awake, 1, 1)
        ]
        let result = SleepSummary(segments: records, within: DateInterval(start: midnight, duration: 3600))
        XCTAssertFalse(result.hasUnstagedSleep)
        XCTAssertTrue(result.segments.isEmpty)
        let empty = SleepSummary(segments: [segment(.asleepCore, -1, 1)], within: DateInterval(start: midnight, duration: 0))
        XCTAssertTrue(empty.segments.isEmpty)
    }
}
