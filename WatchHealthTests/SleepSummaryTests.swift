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

    func testLongTimelineKeepsEverySegmentButExcludesGapsFromDurationAndDescription() {
        let window = DateInterval(start: midnight, duration: 8 * 3600)
        let segments = (0..<240).map { index -> SleepSummary.Segment in
            let minute = Double(index * 2)
            return segment(SleepSummary.stages[index % 4], minute, minute + 1)
        }
        let summary = SleepSummary(segments: segments, within: window)
        let rows = summary.timelineRows(calendar: Calendar(identifier: .gregorian))
        XCTAssertEqual(rows.count, 479)
        XCTAssertEqual(rows.filter { $0.stage != nil }.map(\.start), segments.map(\.start))
        for stage in SleepSummary.stages { XCTAssertEqual(summary.duration(for: stage), 3600) }
        XCTAssertEqual(summary.duration(for: .inBed), 0)
        XCTAssertEqual(summary.totalDuration, 4 * 3600)
        XCTAssertEqual(summary.asleepDuration, 3 * 3600)
        XCTAssertEqual(summary.timelineDescription, "共 240 段，实际睡眠 3 小时")
    }

    func testTimelineDescriptionDoesNotAnnounceMissingSleepAsZero() {
        let window = DateInterval(start: midnight, duration: 3600)
        let awake = SleepSummary(segments: [segment(.awake, 5, 20)], within: window)
        XCTAssertEqual(awake.timelineDescription, "仅有清醒分期，无法计算实际睡眠时长")
        XCTAssertNil(awake.recordedSleepDuration)
        let mixed = SleepSummary(segments: [segment(.awake, 5, 20), segment(.asleepUnspecified, 20, 40)], within: window)
        XCTAssertTrue(mixed.timelineDescription.contains("没有分期"))
        XCTAssertFalse(mixed.timelineDescription.contains("仅有清醒"))
        XCTAssertEqual(mixed.duration(for: .awake), 900)
        XCTAssertNil(mixed.recordedSleepDuration)
        let nap = SleepSummary(segments: [segment(.awake, 5, 20)], within: window, forNap: true)
        XCTAssertEqual(nap.timelineDescription, "暂无可读的睡眠分期")
        XCTAssertEqual(nap.duration(for: .awake), 0)
    }

    func testStageTotalsMatchDirectSummationAfterClippingAndNapFiltering() {
        let window = DateInterval(start: midnight, duration: 3600)
        let input = [segment(.asleepCore, -5, 12.5), segment(.awake, 1.25, 3.75),
                     segment(.asleepCore, 6, 15), segment(.awake, 20, 25),
                     segment(.asleepUnspecified, 25, 30), segment(.asleepDeep, 30, 45),
                     segment(.asleepREM, 45, 65)]
        for nap in [false, true] {
            let summary = SleepSummary(segments: input, within: window, forNap: nap)
            for stage in SleepSummary.stages {
                let direct = summary.segments.filter { $0.stage == stage }.reduce(0.0) { $0 + $1.duration }
                XCTAssertEqual(summary.duration(for: stage), direct, accuracy: 0.0001)
            }
            XCTAssertEqual(summary.duration(for: .awake), nap ? 150.0 : 450.0)
            XCTAssertEqual(summary.duration(for: .asleepUnspecified), 0)
            XCTAssertEqual(summary.asleepDuration, 2550.0)
            XCTAssertTrue(summary.clippedStart)
            XCTAssertTrue(summary.clippedEnd)
        }
    }

    func testDeferredTimelineLabelsUseTheRequestedCalendarAndFirstSegmentDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let window = DateInterval(start: midnight.addingTimeInterval(-3600), duration: 7200)
        let summary = SleepSummary(segments: [segment(.asleepCore, -5, 0), segment(.asleepDeep, 5, 15)], within: window)
        let original = summary.timelineRows(calendar: calendar)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let shifted = summary.timelineRows(calendar: calendar)
        XCTAssertEqual(original.last?.timeLabel, "次日 00:05 至 次日 00:15")
        XCTAssertEqual(shifted.last?.timeLabel, "08:05 至 08:15")
        XCTAssertEqual(original.first?.timeLabel, "23:55 至 次日 00:00")
        XCTAssertEqual(original.map(\.id), shifted.map(\.id))
    }

    private func sleepTotals(_ segments: [SleepSummary.Segment], at minute: Double) throws -> (today: String, night: TimeInterval?) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = midnight.addingTimeInterval(minute * 60)
        let interval = HealthKitManager.todayInterval(at: now, calendar: calendar)
        let today = SleepSummary(segments: segments, within: interval)
        let window = try XCTUnwrap(SleepSummary.windows(at: now, count: 1, calendar: calendar).first)
        let night = SleepSummary(segments: segments, within: window, asOf: now)
        let readings = NightReading.aggregate(nights: [night], hrv: [], heartRate: [])
        let duration = try XCTUnwrap(today.recordedSleepDuration)
        return (MetricFormatter.summary(.value(.sleepDuration(duration)), for: .sleep), readings.first?.seconds)
    }

    func testTimelineUsesMergedStagesAndOnlyInternalGapsAcrossMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let window = DateInterval(start: midnight.addingTimeInterval(-3600), end: midnight.addingTimeInterval(3600))
        let summary = SleepSummary(segments: [segment(.asleepCore, -80, -30), segment(.asleepCore, -30, 10),
                                              segment(.awake, -5, 5), segment(.asleepREM, 40, 80)], within: window)
        let rows = summary.timelineRows(calendar: calendar)
        XCTAssertEqual(rows.map(\.stage), [.asleepCore, .awake, .asleepCore, nil, .asleepREM])
        XCTAssertEqual(rows.first?.start, window.start)
        XCTAssertEqual(rows.last?.end, window.end)
        XCTAssertEqual(rows[1].timeLabel, "23:55 至 次日 00:05")
        XCTAssertEqual(rows[3].title, "无记录间隔")
        XCTAssertEqual(rows[3].durationLabel, "30 分钟")
        XCTAssertEqual(rows.filter { $0.stage != nil }.map(\.start), summary.segments.map(\.start))
        XCTAssertEqual(summary.duration(for: .awake), 600)
        XCTAssertEqual(summary.asleepDuration, 4800)
    }

    func testTimelineSeparatesOneSecondNapAndDoesNotCountIsolatedAwakeTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let window = DateInterval(start: midnight.addingTimeInterval(43200), duration: 21600)
        let summary = SleepSummary(segments: [segment(.asleepCore, 720, 720 + 1.0 / 60),
                                              segment(.awake, 780, 785), segment(.asleepDeep, 800, 810)],
                                   within: window, forNap: true)
        let rows = summary.timelineRows(calendar: calendar)
        XCTAssertEqual(rows.map(\.stage), [.asleepCore, nil, .asleepDeep])
        XCTAssertEqual(rows.first?.durationLabel, "1 秒")
        XCTAssertEqual(rows.first?.timeLabel, "12:00:00 至 12:00:01")
        XCTAssertEqual(summary.totalDuration, 601)
        XCTAssertEqual(SleepStages(newestFirst: [summary])?.sessions.count, 2)
        XCTAssertTrue(SleepSummary(segments: [], within: window).timelineRows(calendar: calendar).isEmpty)
    }

    func testTimelinePreservesSubsecondStageAndMinuteRemaindersAcrossAGap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let window = DateInterval(start: midnight, duration: 240)
        let summary = SleepSummary(segments: [
            .init(stage: .asleepCore, start: midnight, end: midnight.addingTimeInterval(59)),
            .init(stage: .asleepDeep, start: midnight.addingTimeInterval(59), end: midnight.addingTimeInterval(119)),
            .init(stage: .asleepREM, start: midnight.addingTimeInterval(180), end: midnight.addingTimeInterval(180.5))
        ], within: window)
        let rows = summary.timelineRows(calendar: calendar)
        XCTAssertEqual(rows.map(\.stage), [.asleepCore, .asleepDeep, nil, .asleepREM])
        XCTAssertEqual(rows.map(\.durationLabel), ["59 秒", "1 分钟", "1 分钟 1 秒", "不足 1 秒"])
        XCTAssertEqual(rows.first(where: { $0.stage == .asleepDeep })?.timeLabel, "00:00:59 至 00:01:59")
        XCTAssertEqual(summary.asleepDuration, 119.5)
        XCTAssertEqual(summary.duration(for: .awake), 0)
    }

    func testSpringClockJumpDoesNotAddAnHourToTheUnrecordedGap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10, hour: 1)))
        let window = DateInterval(start: start, duration: 5400)
        let summary = SleepSummary(segments: [
            .init(stage: .asleepCore, start: start, end: start.addingTimeInterval(1800)),
            .init(stage: .asleepREM, start: start.addingTimeInterval(3600), end: window.end)
        ], within: window)
        let rows = summary.timelineRows(calendar: calendar)
        let gap = try XCTUnwrap(rows.first { $0.stage == nil })
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(gap.timeLabel, "01:30（UTC-05:00） 至 03:00（UTC-04:00）")
        XCTAssertEqual(gap.durationLabel, "30 分钟")
        XCTAssertEqual(summary.totalDuration, 3600)
        let stages = try XCTUnwrap(SleepStages(newestFirst: [summary]))
        XCTAssertTrue(stages.laneClockNote(calendar: calendar)?.contains("01:00（UTC-05:00） 至 03:30（UTC-04:00）") == true)
    }

    func testTimelineDistinguishesBothOccurrencesOfRepeatedLocalHour() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 3)))
        let first = day.addingTimeInterval(5400)
        let window = DateInterval(start: first, duration: 3600)
        let summary = SleepSummary(segments: [.init(stage: .asleepDeep, start: first, end: window.end)], within: window)
        let row = try XCTUnwrap(summary.timelineRows(calendar: calendar).first)
        XCTAssertEqual(row.durationLabel, "1 小时")
        XCTAssertEqual(row.timeLabel, "01:30（UTC-04:00） 至 01:30（UTC-05:00）")
        let times = SleepStages.clocks(in: window, calendar: calendar)
        XCTAssertEqual(times.start + " 至 " + times.end, row.timeLabel)
    }

    func testRepeatedHourHeaderAndLanesMatchDetailsWithoutChangingElapsedTime() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let midnight = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 11, day: 3)))
        let start = midnight.addingTimeInterval(6600)
        let window = DateInterval(start: start, duration: 1200)
        let summary = SleepSummary(segments: [.init(stage: .asleepCore, start: start, end: window.end)], within: window)
        let stages = try XCTUnwrap(SleepStages(newestFirst: [summary]))
        let times = SleepStages.clocks(in: stages.span, calendar: local)
        XCTAssertEqual(times.start, "01:50（UTC-04:00）")
        XCTAssertEqual(times.end, "01:10（UTC-05:00）")
        let row = try XCTUnwrap(summary.timelineRows(calendar: local).first)
        XCTAssertTrue(stages.laneClockNote(calendar: local)?.contains(row.timeLabel) == true)
        XCTAssertEqual(stages.span.duration, 1200)
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        XCTAssertNil(stages.laneClockNote(calendar: local))
        XCTAssertEqual(SleepStages.clocks(in: stages.span, calendar: local).start, "05:50")
    }

    func testHalfHourRollbackPreservesMinuteOffsetsInHeaderLaneAndSegment() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "Australia/Lord_Howe"))
        let day = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 4, day: 7)))
        let window = DateInterval(start: day.addingTimeInterval(115 * 60), duration: 600)
        let summary = SleepSummary(segments: [.init(stage: .asleepREM, start: window.start, end: window.end)], within: window)
        let stages = try XCTUnwrap(SleepStages(newestFirst: [summary]))
        let times = SleepStages.clocks(in: stages.span, calendar: local)
        XCTAssertEqual(times.start, "01:55（UTC+11:00）")
        XCTAssertEqual(times.end, "01:35（UTC+10:30）")
        let row = try XCTUnwrap(summary.timelineRows(calendar: local).first)
        XCTAssertEqual(row.timeLabel, times.start + " 至 " + times.end)
        XCTAssertTrue(stages.laneClockNote(calendar: local)?.contains(row.timeLabel) == true)
        XCTAssertEqual(row.durationLabel, "10 分钟")
        XCTAssertEqual(summary.asleepDuration, 600)
    }

    func testMoreRecordsCountsOnlyPostMidnightPartOfCrossingSleep() throws {
        let totals = try sleepTotals([segment(.asleepCore, -60, 420)], at: 600)
        XCTAssertEqual(totals.today, "零点后睡眠（含小憩） 7 小时")
        XCTAssertEqual(totals.night, 8 * 3600)
        XCTAssertEqual(MetricFormatter.summary(.empty, for: .sleep), "零点后睡眠（含小憩） —")
        XCTAssertEqual(MetricFormatter.summary(.failed, for: .sleep), "零点后睡眠（含小憩） 汇总失败")
    }

    func testMoreRecordsIncludesAfternoonNapButLastNightDoesNot() throws {
        let totals = try sleepTotals([segment(.asleepCore, -60, 420), segment(.asleepDeep, 780, 810)], at: 900)
        XCTAssertEqual(totals.today, "零点后睡眠（含小憩） 7 小时 30 分")
        XCTAssertEqual(totals.night, 8 * 3600)
    }

    func testMoreRecordsClipsNewEveningSleepAtNowAndKeepsLastNightSeparate() throws {
        let totals = try sleepTotals([segment(.asleepREM, -60, 420), segment(.asleepCore, 1320, 1500)], at: 1365)
        XCTAssertEqual(totals.today, "零点后睡眠（含小憩） 7 小时 45 分")
        XCTAssertEqual(totals.night, 8 * 3600)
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
