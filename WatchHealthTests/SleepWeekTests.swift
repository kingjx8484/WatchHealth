import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class SleepWeekTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private func date(_ minutes: Int) -> Date {
        Date(timeIntervalSince1970: Double(minutes) * 60)
    }

    private func night(_ offset: Int, minutes: Int, stage: HKCategoryValueSleepAnalysis = .asleepCore) -> SleepSummary {
        let midnight = offset * 1440
        let segment = SleepSummary.Segment(stage: stage, start: date(midnight - 60), end: date(midnight - 60 + minutes))
        return SleepSummary(segments: [segment], within: DateInterval(start: date(midnight - 360), end: date(midnight + 720)))
    }

    func testSleepWeekEveryMissingPatternAssemblesByWakeDateNotInputPosition() throws {
        let days = (0..<7).map { date(-1440 * $0) }
        let range = date(-6 * 1440)...date(0)
        for mask in 0..<128 {
            let recorded = days.indices.filter { mask & (1 << $0) != 0 }
            let summaries = recorded.reversed().map { night(-$0, minutes: ($0 + 1) * 30) }
            let week = try XCTUnwrap(SleepWeek(data: SleepData(summaries: summaries), through: date(720), calendar: calendar))
            XCTAssertEqual(week.nights.map(\.day), days)
            XCTAssertEqual(week.longest, recorded.last.map { Double(($0 + 1) * 1800) })
            for (index, row) in week.nights.enumerated() {
                let present = recorded.contains(index)
                XCTAssertEqual(row.canOpen(in: range), present)
                XCTAssertEqual(row.seconds, present ? Double((index + 1) * 1800) : nil)
                XCTAssertEqual(row.portions.map(\.displayPercent), present ? [100] : [])
                if present, let last = recorded.last {
                    let fraction = try XCTUnwrap(week.durationFraction(for: row))
                    XCTAssertEqual(fraction, Double(index + 1) / Double(last + 1), accuracy: 0.000001)
                } else {
                    XCTAssertNil(week.durationFraction(for: row))
                }
            }
        }
    }

    func testSleepWeekOverlappingDuplicateSegmentsCountAwakeOnceAndKeepDurationScaleSeparate() throws {
        let base = SleepSummary.Segment(stage: .asleepCore, start: date(0), end: date(100))
        let deep = SleepSummary.Segment(stage: .asleepDeep, start: date(20), end: date(60))
        let awake = SleepSummary.Segment(stage: .awake, start: date(30), end: date(40))
        let window = DateInterval(start: date(-360), end: date(720))
        let summary = SleepSummary(segments: [deep, base, awake, base, awake], within: window)
        let data = SleepData(summaries: [summary, night(-1, minutes: 180)])
        let week = try XCTUnwrap(SleepWeek(data: data, through: date(720), calendar: calendar))
        let current = try XCTUnwrap(week.nights.first)
        XCTAssertEqual(current.seconds, 5400)
        XCTAssertEqual(week.durationFraction(for: current), 0.5)
        XCTAssertEqual(current.portions.map(\.stage), [.awake, .asleepCore, .asleepDeep])
        XCTAssertEqual(current.portions.map(\.seconds), [600, 3600, 1800])
        XCTAssertEqual(current.portions.map(\.displayPercent), [10, 60, 30])
        XCTAssertEqual(current.readingLabel(showShares: false), "实际睡眠1 小时 30 分")
    }

    func testSleepWeekLeapDayReanchorDropsNewerLongestAndIncludesSeventhPriorSlot() throws {
        let march = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 1)))
        let leap = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29)))
        let oldest = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 23)))
        let windows = SleepSummary.windows(at: march.addingTimeInterval(43200), count: 8, calendar: calendar)
        let summaries = windows.enumerated().map { index, window -> SleepSummary in
            let minutes = index == 0 ? 480 : (index == 7 ? 360 : 180)
            let start = window.start.addingTimeInterval(7200)
            let end = start.addingTimeInterval(Double(minutes * 60))
            return SleepSummary(segments: [.init(stage: .asleepCore, start: start, end: end)], within: window)
        }
        let data = SleepData(summaries: summaries)
        let original = try XCTUnwrap(SleepWeek(data: data, through: march, calendar: calendar))
        let shifted = try XCTUnwrap(SleepWeek(data: data, through: leap, calendar: calendar))
        XCTAssertEqual(original.longest, 28_800)
        XCTAssertEqual(original.nights.dropFirst().map(\.day), shifted.nights.dropLast().map(\.day))
        XCTAssertEqual(shifted.nights.first?.day, leap)
        XCTAssertEqual(shifted.nights.last?.day, oldest)
        XCTAssertEqual(shifted.longest, 21_600)
        XCTAssertEqual(shifted.nights.map { shifted.durationFraction(for: $0) }, [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 1])
    }

    func testSleepWeekKeepsMissingDatesAndScalesOnlyTheSevenSelectedNights() throws {
        let data = SleepData(summaries: [night(1, minutes: 600), night(-1, minutes: 240), night(-6, minutes: 480),
                                         night(-7, minutes: 540)])
        let week = try XCTUnwrap(SleepWeek(data: data, through: date(0), calendar: calendar))
        XCTAssertEqual(week.nights.map(\.day), (0..<7).map { date(-1440 * $0) })
        XCTAssertEqual(week.nights.map(\.seconds), [nil, 14_400, nil, nil, nil, nil, 28_800])
        XCTAssertEqual(week.longest, 28_800)
        XCTAssertEqual(week.nights.map { week.durationFraction(for: $0) }, [nil, 0.5, nil, nil, nil, nil, 1])
        let missing = try XCTUnwrap(week.nights.first)
        XCTAssertNil(missing.durationLabel)
        XCTAssertTrue(missing.portions.isEmpty)
        XCTAssertEqual(missing.readingLabel(showShares: true), "暂无可统计的睡眠时长")
        XCTAssertFalse(missing.canOpen(in: date(-1440)...date(0)))
    }

    func testSleepWeekDoesNotTurnUnstagedAwakeOrEmptyNightsIntoZeros() throws {
        let summaries = [night(0, minutes: 60, stage: .asleepUnspecified), night(-1, minutes: 30, stage: .awake),
                         night(-2, minutes: 60, stage: .inBed)]
        let week = try XCTUnwrap(SleepWeek(data: SleepData(summaries: summaries), through: date(0), calendar: calendar))
        XCTAssertEqual(week.nights.count, 7)
        XCTAssertNil(week.longest)
        XCTAssertTrue(week.nights.allSatisfy { $0.seconds == nil && !$0.isOngoing && $0.portions.isEmpty })
        XCTAssertTrue(week.nights.allSatisfy { week.durationFraction(for: $0) == nil })
        let nap = SleepData(summaries: [night(0, minutes: 30)], mode: .nap)
        XCTAssertNil(SleepWeek(data: nap, through: date(0), calendar: calendar))
    }

    func testSleepWeekLabelsOngoingMidnightReadingWithoutCompletingTheNight() throws {
        let segment = SleepSummary.Segment(stage: .asleepCore, start: date(0).addingTimeInterval(-30), end: date(60))
        let current = SleepSummary(segments: [segment], within: DateInterval(start: date(-360), end: date(0)), asOf: date(0))
        let data = SleepData(summaries: [current, night(-1, minutes: 60)])
        let week = try XCTUnwrap(SleepWeek(data: data, through: date(0), calendar: calendar))
        let reading = try XCTUnwrap(week.nights.first)
        XCTAssertEqual(reading.seconds, 30)
        XCTAssertTrue(reading.isOngoing)
        XCTAssertTrue(reading.isClipped)
        XCTAssertEqual(reading.statusLabel, "暂计")
        XCTAssertEqual(reading.durationLabel, "不足 1 分钟")
        XCTAssertEqual(reading.readingLabel(showShares: true), "仍在记录，暂计不足 1 分钟，核心睡眠100%")
        XCTAssertEqual(week.nights.filter(\.isOngoing).map(\.day), [date(0)])
        XCTAssertNil(data.score(goal: SleepGoal(), calendar: calendar))
        XCTAssertNil(data.debt(goal: SleepGoal()))
    }

    func testSleepWeekMarksBothEveningAndNoonClipsWithoutCallingThemOngoing() throws {
        let window = DateInterval(start: date(-360), end: date(720))
        for (start, end) in [(-400, -300), (660, 780)] {
            let segment = SleepSummary.Segment(stage: .asleepDeep, start: date(start), end: date(end))
            let clipped = SleepSummary(segments: [segment], within: window, asOf: date(840))
            let data = SleepData(summaries: [clipped, night(-1, minutes: 90)])
            let week = try XCTUnwrap(SleepWeek(data: data, through: date(0), calendar: calendar))
            let row = try XCTUnwrap(week.nights.first)
            XCTAssertEqual(row.seconds, 3600)
            XCTAssertFalse(row.isOngoing)
            XCTAssertEqual(row.statusLabel, "仅计时段内")
            XCTAssertEqual(row.readingLabel(showShares: true), "仅计统计时段内的睡眠，1 小时，深度睡眠100%")
            XCTAssertNil(week.nights.dropFirst().first?.statusLabel)
            XCTAssertNil(week.nights.last?.statusLabel)
        }
    }

    func testSleepWeekExactWindowEdgesAreCompleteAndDoNotIncludeTouchingSamples() throws {
        let summary = SleepSummary(segments: [
            .init(stage: .asleepDeep, start: date(-420), end: date(-360)),
            .init(stage: .asleepCore, start: date(-360), end: date(720)),
            .init(stage: .asleepREM, start: date(720), end: date(840))
        ], within: DateInterval(start: date(-360), end: date(720)), asOf: date(720))
        let data = SleepData(summaries: [summary])
        let week = try XCTUnwrap(SleepWeek(data: data, through: date(720), calendar: calendar))
        let row = try XCTUnwrap(week.nights.first)
        XCTAssertEqual(row.day, date(0))
        XCTAssertNil(row.statusLabel)
        XCTAssertEqual(row.readingLabel(showShares: false), "实际睡眠18 小时")
        XCTAssertEqual(row.portions.map(\.stage), [.asleepCore])
        XCTAssertEqual(week.durationFraction(for: row), 1)
    }

    func testSleepWeekKeepsPastOngoingNightSeparateFromSelectedNightAndComparison() throws {
        let segment = SleepSummary.Segment(stage: .asleepCore, start: date(-1500), end: date(60))
        let previous = SleepSummary(segments: [segment], within: DateInterval(start: date(-1800), end: date(-720)), asOf: date(0))
        let data = SleepData(summaries: [night(0, minutes: 30), previous])
        let week = try XCTUnwrap(SleepWeek(data: data, through: date(0), calendar: calendar))
        let row = try XCTUnwrap(week.nights.dropFirst().first)
        XCTAssertEqual(row.day, date(-1440))
        XCTAssertEqual(row.statusLabel, "暂计")
        XCTAssertTrue(row.canOpen(in: date(-1440)...date(0)))
        XCTAssertNil(week.nights.first?.statusLabel)
        let reference = try XCTUnwrap(data.comparisonNight(on: row.day, calendar: calendar))
        let comparison = SleepComparison(selected: .value(data), reference: .value(reference), goal: SleepGoal(), calendar: calendar)
        XCTAssertEqual(comparison.rows.first?.reference, 46_800)
        XCTAssertTrue(comparison.rows.allSatisfy { $0.difference == nil })
        XCTAssertTrue(comparison.shareRows.allSatisfy { $0.difference == nil })
    }

    func testSleepWeekRespectsHistoryTrimAndInvalidCutoffWithoutMovingTheSelection() throws {
        let data = SleepData(summaries: [night(0, minutes: 300), night(-1, minutes: 420), night(-2, minutes: 360)])
        let now = date(780)
        var selection = SleepSelection(firstSleepStart: date(-3240))
        let week = try XCTUnwrap(SleepWeek(data: data, through: now, calendar: calendar))
        let oldest = try XCTUnwrap(week.nights.dropFirst(2).first)
        XCTAssertTrue(oldest.canOpen(in: selection.pickerRange(historyReady: true, at: now, calendar: calendar)))
        selection.updateHistory(firstSleepStart: date(-1800), at: now, calendar: calendar)
        let narrowed = selection.pickerRange(historyReady: true, at: now, calendar: calendar)
        XCTAssertFalse(oldest.canOpen(in: narrowed))
        XCTAssertEqual(narrowed?.lowerBound, date(-1440))
        XCTAssertEqual(selection.day(at: now, calendar: calendar), date(0))
        XCTAssertNil(SleepWeek(data: data, through: Date(timeIntervalSince1970: .nan), calendar: calendar))
    }

    func testSleepWeekSharesMatchComparisonIncludingAwakeButNotGaps() throws {
        let summary = SleepSummary(segments: [
            .init(stage: .awake, start: date(-30), end: date(-20)),
            .init(stage: .asleepREM, start: date(-20), end: date(0)),
            .init(stage: .asleepCore, start: date(60), end: date(120)),
            .init(stage: .asleepDeep, start: date(120), end: date(130))
        ], within: DateInterval(start: date(-360), end: date(720)))
        let data = SleepData(summaries: [summary])
        let week = try XCTUnwrap(SleepWeek(data: data, through: date(0), calendar: calendar))
        let reading = try XCTUnwrap(week.nights.first)
        XCTAssertEqual(reading.seconds, 5400)
        XCTAssertEqual(reading.readingLabel(showShares: false), "实际睡眠1 小时 30 分")
        XCTAssertEqual(reading.portions.map(\.stage), [.awake, .asleepREM, .asleepCore, .asleepDeep])
        XCTAssertEqual(reading.portions.map(\.share), [0.1, 0.2, 0.6, 0.1])
        XCTAssertEqual(reading.portions.map(\.displayPercent), [10, 20, 60, 10])
        let comparison = SleepComparison(selected: .value(data), reference: .empty, goal: SleepGoal(), calendar: calendar, vitals: nil)
        XCTAssertEqual(comparison.shareRows.compactMap(\.selected), reading.portions.map { Double($0.displayPercent) })
    }

    func testSleepWeekRetainsRoundedZeroForRecordedStageOnly() throws {
        let split = date(0).addingTimeInterval(1)
        let summary = SleepSummary(segments: [.init(stage: .awake, start: date(0), end: split),
                                              .init(stage: .asleepDeep, start: split, end: date(10))],
                                   within: DateInterval(start: date(-360), end: date(720)))
        let week = try XCTUnwrap(SleepWeek(data: SleepData(summaries: [summary]), through: date(0), calendar: calendar))
        let reading = try XCTUnwrap(week.nights.first)
        XCTAssertEqual(reading.portions.map(\.seconds), [1, 599])
        XCTAssertEqual(reading.portions.map(\.displayPercent), [0, 100])
        XCTAssertEqual(reading.readingLabel(showShares: true), "实际睡眠9 分钟，清醒0%，深度睡眠100%")
    }

    func testSleepWeekCrossesMondayAndNewYearByLocalWakeDate() throws {
        var local = calendar
        local.firstWeekday = 2
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let monday = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 1, day: 1)))
        let sunday = try XCTUnwrap(local.date(from: DateComponents(year: 2023, month: 12, day: 31)))
        let saturday = try XCTUnwrap(local.date(from: DateComponents(year: 2023, month: 12, day: 30, hour: 22)))
        let woke = try XCTUnwrap(local.date(from: DateComponents(year: 2023, month: 12, day: 31, hour: 6)))
        let windows = SleepMode.night.windows(for: monday, at: monday, calendar: local)
        let segment = SleepSummary.Segment(stage: .asleepDeep, start: saturday, end: woke)
        let data = SleepData(summaries: windows.map { SleepSummary(segments: [segment], within: $0, asOf: monday) })
        let week = try XCTUnwrap(SleepWeek(data: data, through: monday, calendar: local))
        XCTAssertEqual(week.nights.map { local.component(.day, from: $0.day) }, [1, 31, 30, 29, 28, 27, 26])
        XCTAssertEqual(week.nights.compactMap(\.seconds), [28_800])
        XCTAssertEqual(week.nights.first { $0.seconds != nil }?.day, sunday)
    }

    func testSleepWeekKeepsDistinctWakeDaysAcrossBothClockChanges() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day, hours) in [(3, 10, 23), (11, 3, 25)] {
            let sunday = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day)))
            let monday = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day + 1)))
            let woke = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day, hour: 5)))
            let segment = SleepSummary.Segment(stage: .asleepCore, start: sunday, end: woke)
            let windows = SleepSummary.windows(at: monday, count: 7, calendar: local)
            let data = SleepData(summaries: windows.map { SleepSummary(segments: [segment], within: $0, asOf: monday) })
            let week = try XCTUnwrap(SleepWeek(data: data, through: monday, calendar: local))
            XCTAssertEqual(Set(week.nights.map(\.id)).count, 7)
            let reading = try XCTUnwrap(week.nights.dropFirst().first)
            XCTAssertEqual(reading.day, sunday)
            XCTAssertEqual(monday.timeIntervalSince(reading.day), Double(hours * 3600))
            XCTAssertEqual(reading.seconds, Double((hours - 19) * 3600))
        }
    }

    func testSleepWeekSelectionObeysPickerBoundariesAndChangesComparisonAnchor() throws {
        let data = SleepData(summaries: [night(0, minutes: 420), night(-1, minutes: 360), night(-2, minutes: 480)])
        let now = date(800)
        var selection = SleepSelection(firstSleepStart: date(-2 * 1440 - 60))
        let week = try XCTUnwrap(SleepWeek(data: data, through: selection.day(at: now, calendar: calendar), calendar: calendar))
        let chosen = try XCTUnwrap(week.nights.dropFirst().first)
        XCTAssertFalse(chosen.canOpen(in: selection.pickerRange(historyReady: false, at: now, calendar: calendar)))
        XCTAssertFalse(chosen.canOpen(in: date(0)...date(0)))
        let range = try XCTUnwrap(selection.pickerRange(historyReady: true, at: now, calendar: calendar))
        XCTAssertTrue(chosen.canOpen(in: range))
        selection.select(chosen.day, at: now, calendar: calendar)
        let selected = selection.day(at: now, calendar: calendar)
        XCTAssertEqual(selected, date(-1440))
        XCTAssertEqual(SleepComparison.referenceDay(nil, selected: selected, range: range, calendar: calendar), date(-2880))
        XCTAssertNil(SleepComparison.referenceDay(selected, selected: selected, range: range, calendar: calendar))
        let updated = try XCTUnwrap(SleepWeek(data: data, through: selected, calendar: calendar))
        XCTAssertEqual(updated.nights.compactMap(\.seconds), [21_600, 28_800])
        selection.select(date(0), at: now, calendar: calendar)
        XCTAssertEqual(selection.day(at: now, calendar: calendar), date(0))
    }
}
