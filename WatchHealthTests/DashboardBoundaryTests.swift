import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class DashboardBoundaryTests: XCTestCase {
    func testOneNightAndOneSampleDoNotFormTheirOwnBaseline() throws {
        let start = Date(timeIntervalSince1970: 0)
        let interval = DateInterval(start: start, duration: 28800)
        let sleep = SleepSummary(segments: [.init(stage: .asleepCore, start: start, end: interval.end)], within: interval)
        let nights = NightReading.aggregate(nights: [sleep], hrv: [.init(date: start, value: 45)],
                                            heartRate: [.init(date: start, value: 55)])
        let night = try XCTUnwrap(nights.first)
        XCTAssertEqual(night.hrv, 45)
        XCTAssertEqual(night.heartRate, 55)
        XCTAssertEqual(night.restorativeShare, 0)
        let report = RecoveryReport(newestFirst: nights)
        XCTAssertEqual(report.score, 57)
        XCTAssertNil(report.hrvBaseline)
        XCTAssertNil(report.pulseDifference)
        XCTAssertEqual(report.baselineDays, 0)
        XCTAssertTrue(report.isBuilding)
    }

    func testAllCombinationsOfMissingScoreInputsReweightOnlyAvailableComponents() {
        let previous = NightReading(hrv: 50, heartRate: 60)
        for mask in 0..<16 {
            let current = NightReading(hrv: mask & 1 == 0 ? nil : 55,
                                       heartRate: mask & 2 == 0 ? nil : 65,
                                       seconds: mask & 4 == 0 ? nil : 14400,
                                       restorativeShare: mask & 8 == 0 ? nil : 0.1)
            let report = RecoveryReport(newestFirst: [current, previous])
            var total = 0
            var weight = 0
            if mask & 1 != 0 { total += 85 * 40; weight += 40 }
            if mask & 2 != 0 { total += 60 * 25; weight += 25 }
            if mask & 4 != 0 { total += 50 * 20; weight += 20 }
            if mask & 12 == 12 { total += 25 * 15; weight += 15 }
            let expected: Int? = weight == 0 ? nil : (total + weight / 2) / weight
            XCTAssertEqual(report.score, expected, "输入组合：\(mask)")
            XCTAssertTrue(report.isBuilding)
        }
    }

    func testMissingNightsConsumeWindowSlotsInsteadOfPullingOlderRecordsIn() {
        let current = NightReading(hrv: 60, heartRate: 57)
        let archived = NightReading(hrv: 300, heartRate: 100)
        let lastInWindow = NightReading(hrv: 50, heartRate: 60)
        let missing = Array(repeating: NightReading(), count: 27)
        let report = RecoveryReport(newestFirst: [current] + missing + [lastInWindow, archived])
        XCTAssertEqual(report.hrvBaseline, 50)
        XCTAssertEqual(report.pulseBaseline, 60)
        XCTAssertEqual(report.baselineDays, 1)
        XCTAssertEqual(report.hrvChange, 20)
        XCTAssertEqual(report.pulseDifference, -3)
        XCTAssertEqual(report.score, 91)
    }

    func testRelativeChangeOverflowDoesNotPoisonRemainingScore() {
        let prior = NightReading(hrv: .leastNonzeroMagnitude)
        let current = NightReading(hrv: .greatestFiniteMagnitude, seconds: 14400)
        let report = RecoveryReport(newestFirst: [current, prior])
        XCTAssertNil(report.hrvChange)
        XCTAssertEqual(report.score, 50)
        XCTAssertTrue(report.isBuilding)
        XCTAssertNil(DailyState(hrvChange: report.hrvChange, restingRate: 50, baseline: 50))
    }

    func testStateBoundariesOnBothSidesAndEachMissingInput() {
        let cases: [(Double, DailyState)] = [(10, .great), (9.999, .steady), (-10, .steady),
                                            (-10.001, .elevated), (-25, .elevated), (-25.001, .high)]
        for (change, expected) in cases {
            XCTAssertEqual(DailyState(hrvChange: change, restingRate: 60, baseline: 60), expected)
        }
        let invalid: [Double?] = [nil, 0, -1, .infinity, -.infinity, .nan]
        for value in invalid {
            XCTAssertNil(DailyState(hrvChange: 10, restingRate: value, baseline: 60))
            XCTAssertNil(DailyState(hrvChange: 10, restingRate: 60, baseline: value))
        }
    }

    func testFallBackNightCountsBothRepeatedHoursAndClipsAtNoon() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 3, hour: 16)))
        let window = try XCTUnwrap(SleepSummary.windows(at: now, count: 1, calendar: calendar).first)
        XCTAssertEqual(window.duration, 19 * 3600)
        XCTAssertEqual(calendar.component(.hour, from: window.end), 12)
        let midnight = calendar.startOfDay(for: now)
        let summary = SleepSummary(segments: [
            .init(stage: .asleepDeep, start: midnight.addingTimeInterval(-3600), end: midnight.addingTimeInterval(10800))
        ], within: window)
        let samples = [TimedReading(date: midnight.addingTimeInterval(5400), value: 30),
                       TimedReading(date: midnight.addingTimeInterval(9000), value: 50)]
        let nights = NightReading.aggregate(nights: [summary], hrv: samples, heartRate: [])
        XCTAssertEqual(nights.first?.hrv, 40)
        XCTAssertEqual(nights.first?.seconds, 14400)
        XCTAssertEqual(nights.first?.restorativeShare, 1)
    }

    func testInvalidSampleTimestampDoesNotBlockTheNextValidSample() {
        let start = Date(timeIntervalSince1970: 100)
        let interval = DateInterval(start: start, duration: 60)
        let night = SleepSummary(segments: [.init(stage: .asleepREM, start: start, end: interval.end)], within: interval)
        let samples = [TimedReading(date: Date(timeIntervalSinceReferenceDate: .nan), value: 999),
                       TimedReading(date: start, value: 34), TimedReading(date: interval.end, value: 80)]
        let result = NightReading.aggregate(nights: [night], hrv: samples, heartRate: [])
        XCTAssertEqual(result.first?.hrv, 34)
        XCTAssertNil(result.first?.heartRate)
    }

    func testHabitRingsDistinguishEmptyLocalZeroAndSingleAchievement() {
        let empty = DailyHabits(sleepSeconds: nil, steps: nil, daylight: nil, exercise: nil, breaths: 0)
        XCTAssertEqual(empty.completed, 0)
        for goal in [empty.sleep, empty.steps, empty.daylight, empty.exercise] { XCTAssertNil(goal.fraction) }
        XCTAssertEqual(empty.breathing.fraction, 0)
        let one = DailyHabits(sleepSeconds: nil, steps: nil, daylight: nil, exercise: nil, breaths: 1)
        XCTAssertEqual(one.completed, 1)
        XCTAssertEqual(one.breathing.fraction, 1)
    }

    func testHabitRingsHandleExtremeCountsAndInvalidGoalConfiguration() {
        let large = DailyHabits(sleepSeconds: .greatestFiniteMagnitude, steps: .greatestFiniteMagnitude,
                                daylight: 30, exercise: 30, breaths: .max)
        XCTAssertEqual(large.completed, 5)
        for goal in [large.sleep, large.steps, large.daylight, large.exercise, large.breathing] {
            XCTAssertEqual(goal.fraction, 1)
        }
        let invalid = HabitGoals(sleepHours: 0, steps: .nan, daylightMinutes: -1, exerciseMinutes: .infinity, breathingMinutes: 0)
        let disabled = DailyHabits(sleepSeconds: 25200, steps: 8000, daylight: 30, exercise: 30, breaths: 1, goals: invalid)
        XCTAssertEqual(disabled.completed, 0)
        for goal in [disabled.sleep, disabled.steps, disabled.daylight, disabled.exercise, disabled.breathing] {
            XCTAssertNil(goal.fraction)
        }
    }
}
