import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class RecoveryMessageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 10 * 3600)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func cards(_ sleep: QueryResult<[SleepSummary]>, hrv: QueryResult<[TimedReading]> = .empty,
                       pulse: QueryResult<[TimedReading]> = .empty) -> TodayCards {
        let (recovery, failed) = Dashboard.aggregateRecovery(sleep: sleep, hrv: hrv, heartRate: pulse)
        let day = DashboardDay(at: now, calendar: calendar)
        var readings = TodayReadings()
        readings.prepare(for: day, access: .requested)
        readings.dashboard = Dashboard(recovery: recovery, failedRecovery: failed)
        return TodayCards(readings: readings, day: day, access: .requested, refreshing: false, counts: CheckIns())
    }

    private func withHistory(hrvDays: Int, pulseDays: Int, currentHRV: Bool = true, currentPulse: Bool = true) -> TodayCards {
        let windows = SleepSummary.windows(at: now, count: max(hrvDays, pulseDays) + 1, calendar: calendar)
        var hrv: [TimedReading] = []
        var pulse: [TimedReading] = []
        var nights: [SleepSummary] = []
        for (index, window) in windows.enumerated() {
            let start = window.start.addingTimeInterval(5 * 3600)
            let sleep = SleepSummary.Segment(stage: .asleepCore, start: start, end: start.addingTimeInterval(8 * 3600))
            nights.append(SleepSummary(segments: [sleep], within: window, asOf: now))
            if index == 0 ? currentHRV : index <= hrvDays { hrv.append(TimedReading(date: start, value: 45)) }
            if index == 0 ? currentPulse : index <= pulseDays { pulse.append(TimedReading(date: start, value: 55)) }
        }
        return cards(.value(nights), hrv: .value(hrv), pulse: .value(pulse))
    }

    func testPendingNightInputsRetainPartialRecoveryWithoutInventingMissingBaselines() {
        for identifier in [HKQuantityTypeIdentifier.heartRateVariabilitySDNN, .heartRate] {
            let variability = identifier == .heartRateVariabilitySDNN
            let source = withHistory(hrvDays: variability ? 0 : 14, pulseDays: variability ? 14 : 0,
                                     currentHRV: !variability, currentPulse: variability)
            let view = TodayCards(readings: source.readings, day: DashboardDay(at: now, calendar: calendar),
                                  access: .requested, refreshing: false, counts: CheckIns(), pendingReadIDs: [identifier.rawValue])
            XCTAssertNotNil(view.report.score)
            XCTAssertTrue(view.recoveryMessage.contains("待授权"))
            XCTAssertTrue(view.recoveryMessage.contains("可用项"))
            XCTAssertTrue((variability ? view.hrvCaption : view.pulseCaption).contains("待授权"))
            XCTAssertEqual(view.baselineMessage.contains("待授权"), variability)
            XCTAssertEqual(view.stateMessage.contains("待授权"), variability)
            XCTAssertNil(view.buildingReason)
        }
    }

    func testRecoveryBasisAndOneComparisonNoteIncludeRealZeroDifferences() {
        let view = withHistory(hrvDays: 14, pulseDays: 14)
        XCTAssertEqual(view.report.hrvChange, 0)
        XCTAssertEqual(view.report.pulseDifference, 0)
        XCTAssertEqual(view.report.sleepDifferenceMinutes, 0)
        XCTAssertEqual(view.recoveryBasis, "依据：夜间心率变异性、心率与睡眠")
        XCTAssertEqual(view.comparisonNote, "变化量与此前 28 晚个人中位数比较")
    }

    func testNoComparisonNoteWithoutChangesAndMissingInputsTakePriority() {
        let single = withHistory(hrvDays: 0, pulseDays: 0)
        XCTAssertNotNil(single.report.score)
        XCTAssertNil(single.comparisonNote)
        XCTAssertNil(single.recoveryBasis)
        XCTAssertTrue(single.recoveryMessage.contains("可用项"))
        let missing = withHistory(hrvDays: 14, pulseDays: 14, currentHRV: false, currentPulse: false)
        XCTAssertNil(missing.recoveryBasis)
        XCTAssertNotNil(missing.comparisonNote)
        XCTAssertEqual(missing.buildingReason, "昨夜缺少：心率变异性、睡眠心率")
        XCTAssertNil(cards(.failed).comparisonNote)
        XCTAssertNil(cards(.empty).recoveryBasis)
    }

    func testOngoingNightSuppressesEarlyVitalComparisonsAndBuildingBadge() throws {
        let current = try summary(.asleepCore, ongoing: true)
        let window = try XCTUnwrap(SleepSummary.windows(at: now, count: 2, calendar: calendar).last)
        let segment = SleepSummary.Segment(stage: .asleepCore, start: window.start, end: window.start.addingTimeInterval(3600))
        let prior = SleepSummary(segments: [segment], within: window, asOf: now)
        let samples = [TimedReading(date: segment.start, value: 45), TimedReading(date: now.addingTimeInterval(-900), value: 50)]
        let view = cards(.value([current, prior]), hrv: .value(samples), pulse: .value(samples))
        XCTAssertNotNil(view.report.hrvChange)
        XCTAssertNil(view.comparisonNote)
        XCTAssertNil(view.recoveryBasis)
        XCTAssertFalse(view.showsBuilding)
        XCTAssertEqual(view.hrvCaption, "截至目前")
        XCTAssertEqual(view.pulseCaption, "截至目前")
        XCTAssertTrue(view.recoveryMessage.contains("仍在记录"))
    }

    func testFourteenHRVNightsAndThirteenPulseNightsExplainOnlyShortBaseline() {
        let view = withHistory(hrvDays: 14, pulseDays: 13)
        XCTAssertEqual(view.report.baselineDays, 14)
        XCTAssertEqual(view.report.pulseBaselineDays, 13)
        XCTAssertTrue(view.report.isBuilding)
        XCTAssertFalse(view.showsBaseline(dismissed: false))
        XCTAssertEqual(view.buildingReason, "历史基线：睡眠心率 13/14 晚")
        let complete = withHistory(hrvDays: 14, pulseDays: 14)
        XCTAssertEqual(view.report.score, complete.report.score)
        XCTAssertFalse(complete.report.isBuilding)
        XCTAssertNil(complete.buildingReason)
    }

    func testCompleteBaselinesDoNotMaskMissingCurrentNightInputs() {
        let noPulse = withHistory(hrvDays: 14, pulseDays: 14, currentPulse: false)
        XCTAssertNotNil(noPulse.report.score)
        XCTAssertEqual(noPulse.buildingReason, "昨夜缺少：睡眠心率")
        let noHRV = withHistory(hrvDays: 14, pulseDays: 14, currentHRV: false)
        XCTAssertEqual(noHRV.buildingReason, "昨夜缺少：心率变异性")
        XCTAssertTrue(noHRV.recoveryMessage.contains("可用项"))
    }

    func testDismissingBaselineCardKeepsBothProgressCountsInHeader() {
        let view = withHistory(hrvDays: 11, pulseDays: 9)
        XCTAssertTrue(view.showsBaseline(dismissed: false))
        XCTAssertFalse(view.showsBaseline(dismissed: true))
        XCTAssertEqual(view.buildingReason, "历史基线：心率变异性 11/14 晚、睡眠心率 9/14 晚")
    }

    func testHistoryAndCurrentGapsCanAppearTogetherWithoutCountingToday() {
        let view = withHistory(hrvDays: 13, pulseDays: 14, currentPulse: false)
        XCTAssertEqual(view.buildingReason, "历史基线：心率变异性 13/14 晚\n昨夜缺少：睡眠心率")
    }

    private func summary(_ stage: HKCategoryValueSleepAnalysis, ongoing: Bool = false) throws -> SleepSummary {
        let window = try XCTUnwrap(SleepSummary.windows(at: now, count: 1, calendar: calendar).first)
        let segment = SleepSummary.Segment(stage: stage, start: now.addingTimeInterval(-7200),
                                           end: now.addingTimeInterval(ongoing ? 600 : -600))
        return SleepSummary(segments: [segment], within: window, asOf: now)
    }

    func testUnstagedSleepIsNotAnEmptyNightEvenWithoutAnyOtherHistory() throws {
        let view = cards(.value([try summary(.asleepUnspecified)]))
        XCTAssertTrue(view.report.night.hasUnstagedSleep)
        XCTAssertNil(view.report.night.seconds)
        XCTAssertNil(view.report.score)
        XCTAssertEqual(view.recoveryMessage, "昨夜有睡眠记录，但缺少可评分的睡眠分期。")
    }

    func testAwakeOnlySamplesCannotSupplyNightVitalsOrScore() throws {
        let point = TimedReading(date: now.addingTimeInterval(-3600), value: 50)
        let view = cards(.value([try summary(.awake)]), hrv: .value([point]), pulse: .value([point]))
        XCTAssertNil(view.report.night.hrv)
        XCTAssertNil(view.report.night.heartRate)
        XCTAssertNil(view.report.score)
        XCTAssertEqual(view.recoveryMessage, "昨夜仅有清醒分期，无法估算恢复分。")
    }

    func testEmptyCurrentNightDoesNotBorrowEarlierNightOrItsVitals() throws {
        let windows = SleepSummary.windows(at: now, count: 2, calendar: calendar)
        let earlier = try XCTUnwrap(windows.last)
        let segment = SleepSummary.Segment(stage: .asleepDeep, start: earlier.start, end: earlier.start.addingTimeInterval(3600))
        let nights = windows.map { SleepSummary(segments: [segment], within: $0, asOf: now) }
        let view = cards(.value(nights), hrv: .value([TimedReading(date: earlier.start, value: 40)]))
        XCTAssertEqual(view.report.baselineDays, 1)
        XCTAssertNil(view.report.score)
        XCTAssertEqual(view.recoveryMessage, "昨夜暂无可读的睡眠记录。")
        XCTAssertEqual(view.recoveryMessage, cards(.empty).recoveryMessage)
    }

    func testSleepQueryFailureAndPartialVitalFailureHaveDistinctMessages() throws {
        let failed = cards(.failed)
        XCTAssertNil(failed.report.score)
        XCTAssertNil(failed.buildingReason)
        XCTAssertEqual(failed.recoveryMessage, "睡眠分期读取失败，请下拉重试。")
        let partial = cards(.value([try summary(.asleepREM)]), hrv: .failed)
        XCTAssertNotNil(partial.report.score)
        XCTAssertTrue(partial.recoveryMessage.contains("读取失败"))
        XCTAssertTrue(partial.recoveryMessage.contains("可用项"))
        let reason = try XCTUnwrap(partial.buildingReason)
        XCTAssertTrue(reason.contains("读取失败：心率变异性"))
        XCTAssertFalse(reason.contains("心率变异性 0/14"))
    }

    func testPendingVariabilityAndFailedPulseKeepBothReasonsAndSleepOnlyScore() throws {
        let source = cards(.value([try summary(.asleepCore)]), pulse: .failed)
        let view = TodayCards(readings: source.readings, day: DashboardDay(at: now, calendar: calendar),
                              access: .requested, refreshing: false, counts: CheckIns(),
                              pendingReadIDs: [HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue])
        XCTAssertEqual(view.report.night.seconds, 6600)
        XCTAssertEqual(view.report.score, 13)
        XCTAssertEqual(view.hrvCaption, "心率变异性待授权")
        XCTAssertTrue(view.pulseCaption.contains("读取失败"))
        XCTAssertTrue(view.recoveryMessage.contains("夜间心率变异性待授权"))
        XCTAssertTrue(view.recoveryMessage.contains("另有指标读取失败"))
        XCTAssertEqual(view.stateMessage, "夜间心率变异性待授权。")
        XCTAssertNil(view.recoveryBasis)
        XCTAssertNil(view.buildingReason)
    }

    func testStagedSleepAloneCanScoreWithoutMistakingMissingVitalsForFailure() throws {
        let view = cards(.value([try summary(.asleepCore)]))
        XCTAssertEqual(view.report.night.seconds, 6600)
        XCTAssertEqual(view.report.night.restorativeShare, 0)
        XCTAssertNotNil(view.report.score)
        XCTAssertEqual(view.recoveryMessage, "恢复分仅按可用项估算。")
    }

    func testOngoingSleepDefersScoreEvenWithBothNightVitals() throws {
        let point = TimedReading(date: now.addingTimeInterval(-3600), value: 50)
        let view = cards(.value([try summary(.asleepDeep, ongoing: true)]), hrv: .value([point]), pulse: .value([point]))
        XCTAssertNotNil(view.report.night.hrv)
        XCTAssertNotNil(view.report.night.heartRate)
        XCTAssertNil(view.report.score)
        XCTAssertTrue(view.recoveryMessage.contains("仍在记录"))
    }
}
