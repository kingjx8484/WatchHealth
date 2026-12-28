import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class RecoveryTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 0)

    func testMergedStageTotalsFeedTheSameFourRecoveryComponents() throws {
        func at(_ minutes: Int) -> Date { origin.addingTimeInterval(Double(minutes) * 60) }
        let previous = SleepSummary(segments: [.init(stage: .asleepCore, start: at(-1440), end: at(-1080))],
                                    within: DateInterval(start: at(-1800), end: at(-720)))
        let current = SleepSummary(segments: [
            .init(stage: .asleepCore, start: at(0), end: at(240)),
            .init(stage: .awake, start: at(60), end: at(120)),
            .init(stage: .asleepDeep, start: at(240), end: at(300)),
            .init(stage: .asleepREM, start: at(360), end: at(390)),
            .init(stage: .asleepCore, start: at(390), end: at(480))
        ], within: DateInterval(start: at(-360), end: at(720)))
        let variability: [TimedReading] = [
            .init(date: at(-1440), value: 50), .init(date: at(0), value: 50), .init(date: at(60), value: 900),
            .init(date: at(120), value: 60), .init(date: at(300), value: 900), .init(date: at(360), value: 55),
            .init(date: at(480), value: 900)
        ]
        let pulse: [TimedReading] = [.init(date: at(-1440), value: 60), .init(date: at(240), value: 57)]
        let (report, failures) = Dashboard.aggregateRecovery(sleep: .value([previous, current]),
                                                            hrv: .value(variability), heartRate: .value(pulse))
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(current.totalDuration, 7 * 3600)
        XCTAssertEqual(current.duration(for: .awake), 3600)
        XCTAssertEqual(report.night.seconds, 21600.0)
        XCTAssertEqual(report.night.restorativeShare, 0.25)
        XCTAssertEqual(report.night.hrv, 55)
        XCTAssertEqual(report.hrvChange, 10)
        XCTAssertEqual(report.pulseDifference, -3)
        XCTAssertEqual(report.score, 79)
        XCTAssertEqual(report.level, .good)
        XCTAssertEqual(try XCTUnwrap(report.recentSleep.first).endDate, current.endDate)
    }

    func testMedianDoesNotOverflowOrTurnTinyPositiveBaselineIntoZero() {
        let tiny = Double.leastNonzeroMagnitude
        let huge = Double.greatestFiniteMagnitude
        XCTAssertEqual(DashboardMath.median([tiny, tiny]), tiny)
        XCTAssertEqual(DashboardMath.median([huge, huge]), huge)
        XCTAssertEqual(DashboardMath.median([-huge, huge]), 0)
        let report = RecoveryReport(newestFirst: Array(repeating: NightReading(hrv: tiny), count: 3))
        XCTAssertEqual(report.hrvChange, 0)
        XCTAssertEqual(report.score, 75)
    }

    func testMissingAndInvalidComponentsAreNotZeroMeasurements() {
        let invalid = NightReading(hrv: -1, heartRate: .infinity, seconds: .nan, restorativeShare: 0.4)
        XCTAssertNil(invalid.hrv)
        XCTAssertNil(invalid.heartRate)
        XCTAssertNil(invalid.seconds)
        XCTAssertNil(invalid.restorativeShare)
        for share in [Double.nan, .infinity, -0.01, 1.01] {
            let night = NightReading(seconds: 14400, restorativeShare: share)
            XCTAssertNil(night.restorativeShare)
            XCTAssertEqual(RecoveryReport(newestFirst: [night]).score, 50)
        }
        let zeroShare = NightReading(seconds: 14400, restorativeShare: 0)
        XCTAssertEqual(RecoveryReport(newestFirst: [zeroShare]).score, 29)
        let invalidHistory = Array(repeating: invalid, count: 28)
        let report = RecoveryReport(newestFirst: [NightReading(hrv: 42, heartRate: 60)] + invalidHistory)
        XCTAssertNil(report.score)
        XCTAssertEqual(report.baselineDays, 0)
        XCTAssertTrue(report.isBuilding)
    }

    func testVeryLargeAndNonfiniteInputsNeverProduceOutOfBoundsScores() {
        let huge = Double.greatestFiniteMagnitude
        let history = NightReading(hrv: 50, heartRate: 60)
        XCTAssertEqual(RecoveryReport(newestFirst: [NightReading(heartRate: huge), history]).score, 0)
        XCTAssertEqual(RecoveryReport(newestFirst: [NightReading(seconds: huge)]).score, 100)
        let extremes = [Double.nan, .infinity, -.infinity, -huge, 0, .leastNonzeroMagnitude, 1, huge]
        for value in extremes {
            let current = NightReading(hrv: value, heartRate: value, seconds: value, restorativeShare: value)
            let report = RecoveryReport(newestFirst: [current, history])
            if let score = report.score { XCTAssertTrue((0...100).contains(score)) }
            if let change = report.hrvChange { XCTAssertTrue(change.isFinite) }
            if let difference = report.pulseDifference { XCTAssertTrue(difference.isFinite) }
        }
        XCTAssertNil(DailyState(hrvChange: .nan, restingRate: 60, baseline: 60))
        XCTAssertNil(DailyState(hrvChange: 0, restingRate: huge, baseline: 1))
        XCTAssertNil(DailyState(hrvChange: 0, restingRate: 1, baseline: huge))
    }

    func testSparsePulseHistoryDoesNotCompleteBaseline() {
        let current = NightReading(hrv: 50, heartRate: 60, seconds: 28800, restorativeShare: 0.4)
        let previous = Array(repeating: NightReading(hrv: 50, heartRate: 60), count: 13)
        let report = RecoveryReport(newestFirst: [current] + previous + [NightReading(hrv: 50)])
        XCTAssertEqual(report.baselineDays, 14)
        XCTAssertEqual(report.pulseBaseline, 60)
        XCTAssertEqual(report.score, 84)
        XCTAssertTrue(report.isBuilding)
    }

    func testNoWindowsAndEmptySamplesAreSafe() {
        let calendar = Calendar(identifier: .gregorian)
        XCTAssertTrue(SleepSummary.windows(at: origin, count: -1, calendar: calendar).isEmpty)
        XCTAssertTrue(NightReading.aggregate(nights: [], hrv: [], heartRate: []).isEmpty)
        let empty = SleepSummary(segments: [], within: DateInterval(start: origin, duration: 0))
        let readings = NightReading.aggregate(nights: [empty], hrv: [], heartRate: [])
        XCTAssertEqual(readings.count, 1)
        XCTAssertNil(RecoveryReport(newestFirst: readings).score)
    }

    func testMedianIgnoresInvalidReadings() {
        XCTAssertNil(DashboardMath.median([]))
        XCTAssertNil(DashboardMath.median([.nan, .infinity]))
        XCTAssertEqual(DashboardMath.median([90, 10, 40]), 40)
        XCTAssertEqual(DashboardMath.median([10, 90, 40, .nan, 20]), 30)
    }

    func testWakeDayWindowsClipAtNowAndRespectDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10, hour: 8)))
        let windows = SleepSummary.windows(at: morning, count: 29, calendar: calendar)
        XCTAssertEqual(windows.count, 29)
        let newest = try XCTUnwrap(windows.first)
        XCTAssertEqual(newest.end, morning)
        XCTAssertEqual(calendar.component(.hour, from: newest.start), 18)
        XCTAssertEqual(newest.duration, 13 * 3600)
        let previous = try XCTUnwrap(windows.dropFirst().first)
        XCTAssertEqual(calendar.component(.hour, from: previous.end), 12)
        XCTAssertEqual(previous.duration, 18 * 3600)
        XCTAssertTrue(SleepSummary.windows(at: morning, count: 0, calendar: calendar).isEmpty)
    }

    func testNightMediansExcludeAwakeUnstagedGapsAndEndBoundary() throws {
        func at(_ minutes: Double) -> Date { origin.addingTimeInterval(minutes * 60) }
        let first = SleepSummary(segments: [
            .init(stage: .asleepCore, start: at(0), end: at(40)),
            .init(stage: .awake, start: at(10), end: at(20)),
            .init(stage: .asleepDeep, start: at(40), end: at(50)),
            .init(stage: .asleepUnspecified, start: at(50), end: at(60)),
            .init(stage: .asleepREM, start: at(70), end: at(90))
        ], within: DateInterval(start: at(0), end: at(100)))
        let second = SleepSummary(segments: [.init(stage: .asleepCore, start: at(150), end: at(200))],
                                  within: DateInterval(start: at(140), end: at(210)))
        let samples: [TimedReading] = [
            .init(date: at(155), value: 80), .init(date: at(10), value: 900), .init(date: at(0), value: 30),
            .init(date: at(75), value: 50), .init(date: at(20), value: 40), .init(date: at(45), value: 60),
            .init(date: at(55), value: 900), .init(date: at(62), value: 900), .init(date: at(90), value: 900),
            .init(date: at(1), value: 0), .init(date: at(2), value: .nan)
        ]
        let nights = NightReading.aggregate(nights: [second, first], hrv: samples,
                                            heartRate: [.init(date: at(40), value: 55)])
        let latest = try XCTUnwrap(nights.first)
        let prior = try XCTUnwrap(nights.last)
        XCTAssertEqual(latest.hrv, 80)
        XCTAssertNil(latest.heartRate)
        XCTAssertEqual(prior.hrv, 45)
        XCTAssertEqual(prior.heartRate, 55)
        XCTAssertEqual(prior.seconds, 3600)
        XCTAssertEqual(prior.restorativeShare, 0.5)
    }

    func testEmptyWakeDayNeverBorrowsAnOlderNight() throws {
        let past = SleepSummary(segments: [.init(stage: .asleepDeep, start: origin, end: origin.addingTimeInterval(600))],
                                within: DateInterval(start: origin, duration: 1200))
        let today = SleepSummary(segments: [], within: DateInterval(start: origin.addingTimeInterval(86400), duration: 1200))
        let nights = NightReading.aggregate(nights: [past, today], hrv: [.init(date: origin, value: 50)], heartRate: [])
        let report = RecoveryReport(newestFirst: nights)
        XCTAssertNil(report.night.seconds)
        XCTAssertNil(report.night.restorativeShare)
        XCTAssertEqual(report.baselineDays, 1)
        XCTAssertNil(report.score)
        XCTAssertNil(report.level)
        XCTAssertTrue(report.isBuilding)
    }

    func testRollingBaselineExcludesTodayAndOlderThan28Nights() throws {
        let today = NightReading(hrv: 55, heartRate: 58, seconds: 28800, restorativeShare: 0.4)
        let low = Array(repeating: NightReading(hrv: 40, heartRate: 55), count: 14)
        let high = Array(repeating: NightReading(hrv: 60, heartRate: 65), count: 14)
        let report = RecoveryReport(newestFirst: [today] + low + high + [NightReading(hrv: 1000, heartRate: 1)])
        XCTAssertEqual(report.baselineDays, 28)
        XCTAssertEqual(report.hrvBaseline, 50)
        XCTAssertEqual(report.pulseBaseline, 60)
        XCTAssertEqual(try XCTUnwrap(report.hrvChange), 10, accuracy: 0.0001)
        XCTAssertEqual(report.pulseDifference, -2)
        XCTAssertEqual(report.score, 89)
        XCTAssertEqual(report.level, .golden)
        XCTAssertFalse(report.isBuilding)
    }

    func testBaselineThresholdAndReweighting() {
        let sleep = NightReading(hrv: 50, heartRate: 60, seconds: 21600, restorativeShare: 0.2)
        let history = Array(repeating: NightReading(hrv: 50, heartRate: 60), count: 14)
        let onlySleep = RecoveryReport(newestFirst: [sleep])
        XCTAssertEqual(onlySleep.score, 64)
        XCTAssertTrue(onlySleep.isBuilding)
        XCTAssertNil(onlySleep.hrvChange)
        let complete = RecoveryReport(newestFirst: [sleep] + history)
        XCTAssertEqual(complete.score, 71)
        XCTAssertFalse(complete.isBuilding)
        XCTAssertTrue(RecoveryReport(newestFirst: [sleep] + Array(history.dropLast())).isBuilding)
        let incomplete = RecoveryReport(newestFirst: [NightReading(seconds: 14400)] + history)
        XCTAssertEqual(incomplete.score, 50)
        XCTAssertTrue(incomplete.isBuilding)
        let invalid = NightReading(hrv: .nan, heartRate: 0, seconds: -.infinity, restorativeShare: 0.4)
        XCTAssertNil(RecoveryReport(newestFirst: [invalid] + history).score)
        XCTAssertNil(RecoveryReport().score)
    }

    func testScoreClampsAndLevelBoundaries() {
        let prior = NightReading(hrv: 50, heartRate: 60)
        let best = NightReading(hrv: 100, heartRate: 45, seconds: 36000, restorativeShare: 0.6)
        let worst = NightReading(hrv: 1, heartRate: 100)
        XCTAssertEqual(RecoveryReport(newestFirst: [best, prior]).score, 100)
        XCTAssertEqual(RecoveryReport(newestFirst: [worst, prior]).score, 0)
        XCTAssertEqual(RecoveryLevel(score: 85), .golden)
        XCTAssertEqual(RecoveryLevel(score: 70), .good)
        XCTAssertEqual(RecoveryLevel(score: 55), .fair)
        XCTAssertEqual(RecoveryLevel(score: 54), .low)
    }

    func testDailyStateCombinesBothSignalsAndNeedsReferences() {
        XCTAssertEqual(DailyState(hrvChange: 8, restingRate: 59, baseline: 60), .great)
        XCTAssertEqual(DailyState(hrvChange: 0, restingRate: 65, baseline: 60), .steady)
        XCTAssertEqual(DailyState(hrvChange: -15, restingRate: 65, baseline: 60), .elevated)
        XCTAssertEqual(DailyState(hrvChange: -16, restingRate: 65, baseline: 60), .high)
        XCTAssertNil(DailyState(hrvChange: nil, restingRate: 65, baseline: 60))
        XCTAssertNil(DailyState(hrvChange: 20, restingRate: nil, baseline: 60))
        XCTAssertNil(DailyState(hrvChange: 20, restingRate: 65, baseline: 0))
        XCTAssertEqual([DailyState.great, .steady, .elevated, .high].map(\.bars), [5, 4, 2, 1])
    }
}
