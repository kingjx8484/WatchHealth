import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class SleepComparisonTests: XCTestCase {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0) ?? result.timeZone
        return result
    }

    private func date(_ minute: Int) -> Date { Date(timeIntervalSince1970: Double(minute) * 60) }

    private func night(_ minutes: Int, earlier: Bool = false, ongoing: Bool = false,
                       stage: HKCategoryValueSleepAnalysis = .asleepCore) -> SleepSummary {
        let offset = earlier ? -1440 : 0
        let end = date(offset + (ongoing ? minutes - 1 : 720))
        let segment = SleepSummary.Segment(stage: stage, start: date(offset), end: date(offset + minutes))
        return SleepSummary(segments: [segment], within: DateInterval(start: date(offset - 360), end: end), asOf: end)
    }

    private func result(_ summary: SleepSummary) -> QueryResult<SleepData> {
        .value(SleepData(summaries: [summary]))
    }

    private func comparison(_ selected: SleepSummary, _ reference: SleepSummary, vitals: SleepVitals? = nil) -> SleepComparison {
        SleepComparison(selected: result(selected), reference: result(reference), goal: SleepGoal(), calendar: calendar, vitals: vitals)
    }

    func testStageSharesIncludeAwakeButNotUnrecordedGapsAcrossMidnight() throws {
        let selected = SleepSummary(segments: [
            .init(stage: .asleepCore, start: date(-60), end: date(0)),
            .init(stage: .awake, start: date(-10), end: date(0)),
            .init(stage: .asleepDeep, start: date(30), end: date(70))
        ], within: DateInterval(start: date(-360), end: date(720)))
        let reference = night(120, earlier: true)
        let report = comparison(selected, reference)
        XCTAssertEqual(report.shareRows.count, 4)
        XCTAssertEqual(report.shareRows.map(\.selected), [10, nil, 50, 40])
        XCTAssertEqual(report.shareRows.map(\.reference), [nil, nil, 100, nil])
        let core = try XCTUnwrap(report.shareRows.first { $0.title == "核心睡眠" })
        XCTAssertEqual(core.selectedLabel, "50%")
        XCTAssertEqual(core.differenceLabel, "−50 个百分点")
        XCTAssertEqual(comparison(reference, selected).shareRows.first(where: { $0.title == "核心睡眠" })?.difference, 50)
        XCTAssertEqual(report.rows.first?.selected, 90 * 60)
    }

    func testShareComparisonUsesStageCardRoundingAndDoesNotImputeAnAbsentStage() throws {
        let selected = SleepSummary(segments: [
            .init(stage: .asleepCore, start: date(0), end: date(1)),
            .init(stage: .asleepDeep, start: date(1), end: date(2)),
            .init(stage: .asleepREM, start: date(2), end: date(3))
        ], within: DateInterval(start: date(-360), end: date(720)))
        let stages = try XCTUnwrap(SleepStages(newestFirst: [selected]))
        let report = comparison(selected, night(90, earlier: true))
        XCTAssertEqual(report.shareRows.compactMap(\.selected).reduce(0, +), 100)
        for portion in stages.portions {
            let row = try XCTUnwrap(report.shareRows.first { $0.title == MetricFormatter.sleepStage(portion.stage) })
            XCTAssertEqual(row.selected, portion.seconds == 0 ? nil : Double(portion.displayPercent))
        }
        XCTAssertEqual(report.shareRows.first?.selectedLabel, "—")
        XCTAssertNil(report.shareRows.first?.difference)
    }

    func testOneSecondStageRoundedToZeroIsNotMissingAndDurationDeltaKeepsItsSign() throws {
        let selected = SleepSummary(segments: [
            .init(stage: .asleepCore, start: date(0), end: date(60)),
            .init(stage: .asleepDeep, start: date(60), end: date(60).addingTimeInterval(1))
        ], within: DateInterval(start: date(-360), end: date(720)))
        let reference = SleepSummary(segments: [
            .init(stage: .asleepCore, start: date(-1440), end: date(-1381)),
            .init(stage: .asleepDeep, start: date(-1381), end: date(-1380))
        ], within: DateInterval(start: date(-1800), end: date(-720)))
        let report = comparison(selected, reference)
        let deep = try XCTUnwrap(report.shareRows.first { $0.title == MetricFormatter.sleepStage(.asleepDeep) })
        XCTAssertEqual(deep.selectedLabel, "0%")
        XCTAssertEqual(deep.referenceLabel, "2%")
        XCTAssertEqual(deep.differenceLabel, "−2 个百分点")
        XCTAssertEqual(report.shareRows.first(where: { $0.title == MetricFormatter.sleepStage(.asleepREM) })?.selectedLabel, "—")
        let duration = try XCTUnwrap(report.rows.first)
        XCTAssertEqual(duration.selectedLabel, duration.referenceLabel)
        XCTAssertEqual(duration.difference, 1)
        XCTAssertEqual(duration.differenceLabel, "+不足 1 分钟")
        XCTAssertEqual(comparison(reference, selected).rows.first?.differenceLabel, "−不足 1 分钟")
    }

    func testNightlyMediansExcludeAwakeGapsAndEndpointsAndDoNotDependOnBaseline() throws {
        let selected = SleepSummary(segments: [
            .init(stage: .asleepCore, start: date(-60), end: date(60)),
            .init(stage: .awake, start: date(-5), end: date(5)),
            .init(stage: .asleepREM, start: date(90), end: date(120))
        ], within: DateInterval(start: date(-360), end: date(720)))
        let reference = night(300, earlier: true)
        let vitals = SleepVitals(newestFirst: [selected, reference], samples: [
            .pulse: [TimedReading(date: date(-1440), value: 60), TimedReading(date: date(-60), value: 50),
                     TimedReading(date: date(0), value: 99), TimedReading(date: date(5), value: 54),
                     TimedReading(date: date(60), value: 98), TimedReading(date: date(75), value: 97),
                     TimedReading(date: date(120), value: 96)],
            .variability: [TimedReading(date: date(-1440), value: 40), TimedReading(date: date(100), value: 48)],
            .breathing: [TimedReading(date: date(15), value: 15.5)],
            .oxygen: [TimedReading(date: date(-1440), value: 0.96), TimedReading(date: date(20), value: 0.98),
                      TimedReading(date: date(21), value: 1.1)],
            .wrist: [TimedReading(date: date(-1450), value: 35, endDate: date(-1439)),
                     TimedReading(date: date(-65), value: 35.25, endDate: date(-50))]
        ])
        let report = comparison(selected, reference, vitals: vitals)
        XCTAssertNil(vitals.comparisons[.pulse]?.range)
        XCTAssertEqual(report.vitalRows.map(\.title), SleepVital.allCases.map(\.rawValue))
        XCTAssertEqual(report.vitalRows.map(\.selected), [48, 52, 15.5, 98, 35.25])
        XCTAssertEqual(report.vitalRows.map(\.reference), [40, 60, nil, 96, 35])
        XCTAssertEqual(report.vitalRows.map(\.difference), [8, -8, nil, 2, 0.25])
        let oxygen = try XCTUnwrap(report.vitalRows.first { $0.title == "血氧" })
        XCTAssertEqual(oxygen.selectedLabel, "98%")
        XCTAssertEqual(oxygen.differenceLabel, "+2 个百分点")
        XCTAssertEqual(report.vitalRows.last?.differenceLabel, "+0.25 摄氏度")
        XCTAssertEqual(report.vitalRows.first(where: { $0.title == "呼吸" })?.referenceLabel, "无记录")
    }

    func testPendingFailedEmptyAndRecordedVitalRowsRemainDistinct() {
        let selected = night(360)
        let reference = night(420, earlier: true)
        let vitals = SleepVitals(newestFirst: [selected, reference], results: [
            .variability: .value([TimedReading(date: date(15), value: 50)]), .pulse: .failed,
            .breathing: .empty, .oxygen: .failed,
            .wrist: .value([TimedReading(date: date(5), value: 36), TimedReading(date: date(-1400), value: 36)])
        ], pendingReadIDs: [SleepVital.variability.identifier.rawValue, SleepVital.oxygen.identifier.rawValue])
        let report = comparison(selected, reference, vitals: vitals)
        XCTAssertEqual(report.vitalRows.map(\.selectedLabel), ["待授权", "读取失败", "无记录", "待授权", "36 摄氏度"])
        XCTAssertEqual(report.vitalRows.map(\.difference), [nil, nil, nil, nil, 0])
        XCTAssertEqual(report.vitalRows.last?.differenceLabel, "相同")
        XCTAssertEqual(report.rows.first?.difference, -3600)
    }

    func testLaterReferenceNightDoesNotInheritFailureOrPendingStateFromCoveredNight() {
        let selected = night(360, earlier: true)
        let vitals = SleepVitals(newestFirst: [selected], results: [.pulse: .failed, .breathing: .empty],
                                 pendingReadIDs: [SleepVital.oxygen.identifier.rawValue])
        let report = comparison(selected, night(420), vitals: vitals)
        XCTAssertEqual(report.vitalRows.map(\.selectedLabel), ["无记录", "读取失败", "无记录", "待授权", "无记录"])
        XCTAssertEqual(report.vitalRows.map(\.referenceLabel), Array(repeating: "未覆盖", count: 5))
        XCTAssertTrue(report.vitalRows.allSatisfy { $0.reference == nil && $0.difference == nil })
        XCTAssertEqual(report.rows.first?.difference, -3600)
    }

    func testVitalLookupPreservesMissingMiddleNightAndStopsAtHistoryLimit() throws {
        let nights = (0...29).map { index -> SleepSummary in
            let start = -1440 * index
            let segment = SleepSummary.Segment(stage: .asleepCore, start: date(start), end: date(start + 360))
            return SleepSummary(segments: [segment], within: DateInterval(start: date(start - 360), end: date(start + 720)))
        }
        let vitals = SleepVitals(newestFirst: nights, samples: [
            .pulse: [TimedReading(date: date(1), value: 55), TimedReading(date: date(-2 * 1440), value: 61),
                     TimedReading(date: date(-28 * 1440), value: 50), TimedReading(date: date(-29 * 1440), value: 49)]
        ])
        func pulse(_ index: Int) throws -> SleepComparison.Row {
            let report = comparison(nights[0], nights[index], vitals: vitals)
            return try XCTUnwrap(report.vitalRows.first { $0.title == "心率" })
        }
        XCTAssertEqual(try pulse(1).referenceLabel, "无记录")
        XCTAssertEqual(try pulse(2).difference, -6)
        XCTAssertEqual(try pulse(28).difference, 5)
        XCTAssertEqual(try pulse(29).referenceLabel, "未覆盖")
        XCTAssertNil(try pulse(29).difference)
        XCTAssertEqual(try pulse(29).selected, 55)
    }

    func testOngoingNightSuppressesSharesAndVitalDifferencesInEitherDirection() {
        let active = night(240, ongoing: true)
        let prior = night(360, earlier: true)
        let vitals = SleepVitals(newestFirst: [active, prior], samples: [
            .pulse: [TimedReading(date: date(30), value: 58), TimedReading(date: date(-1400), value: 52)]
        ])
        for report in [comparison(active, prior, vitals: vitals), comparison(prior, active, vitals: vitals)] {
            XCTAssertEqual(report.vitalRows.compactMap(\.selected).count, 1)
            XCTAssertEqual(report.shareRows.compactMap(\.selected), [100])
            XCTAssertTrue((report.rows + report.shareRows + report.vitalRows).allSatisfy { $0.difference == nil })
        }
    }

    func testEmptyComparisonDoesNotFabricateVitalReadingsOrStagePercentages() {
        let empty = SleepComparison(selected: .empty, reference: .empty, goal: SleepGoal(), calendar: calendar)
        XCTAssertTrue(empty.vitalRows.isEmpty)
        XCTAssertTrue(empty.shareRows.allSatisfy { $0.selected == nil && $0.reference == nil && $0.difference == nil })
        let current = night(360)
        let vitals = SleepVitals(newestFirst: [current], samples: [.pulse: [TimedReading(date: date(5), value: 55)]])
        let partial = SleepComparison(selected: result(current), reference: .failed, goal: SleepGoal(), calendar: calendar, vitals: vitals)
        XCTAssertEqual(partial.vitalRows.compactMap(\.selected), [55])
        XCTAssertTrue(partial.vitalRows.allSatisfy { $0.reference == nil && $0.difference == nil })
        XCTAssertTrue(partial.referenceNote?.contains("失败") == true)
    }

    func testSwappingNightsReversesDifferencesAndKeepsTrueZeroAwakenings() throws {
        let selected = result(night(420))
        let reference = result(night(360, earlier: true))
        let forward = SleepComparison(selected: selected, reference: reference, goal: SleepGoal(), calendar: calendar)
        let reverse = SleepComparison(selected: reference, reference: selected, goal: SleepGoal(), calendar: calendar)
        XCTAssertEqual(forward.rows.count, 7)
        XCTAssertEqual(forward.rows.first?.difference, 3600)
        XCTAssertEqual(forward.rows.last?.difference, 7)
        XCTAssertEqual(forward.rows.first(where: { $0.title == "醒来次数" })?.difference, 0)
        for (left, right) in zip(forward.rows, reverse.rows) {
            XCTAssertEqual(left.difference, right.difference.map { -$0 })
        }
        XCTAssertEqual(try XCTUnwrap(reverse.rows.first).differenceLabel, "−1 小时")
    }

    func testChangingCurrentGoalRescoresBothNightsButNotDurations() {
        let selected = result(night(420))
        let reference = result(night(360, earlier: true))
        let shorter = SleepComparison(selected: selected, reference: reference, goal: SleepGoal(minutes: 360), calendar: calendar)
        let longer = SleepComparison(selected: selected, reference: reference, goal: SleepGoal(minutes: 480), calendar: calendar)
        XCTAssertEqual(shorter.rows.last?.difference, 0)
        XCTAssertEqual(longer.rows.last?.difference, 6)
        XCTAssertEqual(shorter.rows.first?.difference, longer.rows.first?.difference)
    }

    func testSingleMissingStageDoesNotEraseOtherMeasuresOrCreateAZero() throws {
        let report = SleepComparison(selected: result(night(300)), reference: result(night(300, earlier: true, stage: .asleepDeep)),
                                     goal: SleepGoal(), calendar: calendar)
        let core = try XCTUnwrap(report.rows.first { $0.title == "核心睡眠" })
        XCTAssertEqual(core.selected, 18000)
        XCTAssertNil(core.reference)
        XCTAssertNil(core.difference)
        XCTAssertEqual(report.rows.first?.difference, 0)
        XCTAssertNil(report.referenceNote)
    }

    func testOneSidedFailureUnstagedAwakeAndMissingNeverProduceDifferences() {
        let cases: [(QueryResult<SleepData>, String)] = [(.failed, "失败"), (.empty, "暂无"),
            (result(night(30, stage: .awake)), "清醒"), (result(night(30, stage: .asleepUnspecified)), "没有分期")]
        for (missing, term) in cases {
            let report = SleepComparison(selected: missing, reference: result(night(360, earlier: true)), goal: SleepGoal(), calendar: calendar)
            XCTAssertTrue(report.selectedNote?.contains(term) == true)
            XCTAssertTrue(report.rows.allSatisfy { $0.selected == nil && $0.difference == nil })
            XCTAssertEqual(report.rows.first?.reference, 21600)
        }
    }

    func testOngoingSideKeepsProvisionalTimeButWithholdsAllDifferences() {
        let report = SleepComparison(selected: result(night(240, ongoing: true)), reference: result(night(360, earlier: true)),
                                     goal: SleepGoal(), calendar: calendar)
        XCTAssertEqual(report.rows.first?.selected, 239 * 60)
        XCTAssertNil(report.rows.last?.selected)
        XCTAssertTrue(report.rows.allSatisfy { $0.difference == nil })
        XCTAssertTrue(report.selectedNote?.contains("仍在记录") == true)
    }

    func testReferenceUsesPreviousLocalDayWithoutFallbackOrSameDay() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let first = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 3, day: 10)))
        let second = first.addingTimeInterval(23 * 3600)
        let range = first...second
        XCTAssertEqual(SleepComparison.referenceDay(nil, selected: second, range: range, calendar: local), first)
        XCTAssertNil(SleepComparison.referenceDay(nil, selected: first, range: range, calendar: local))
        XCTAssertNil(SleepComparison.referenceDay(first.addingTimeInterval(60), selected: first, range: range, calendar: local))
        XCTAssertEqual(SleepComparison.referenceDay(second, selected: first, range: range, calendar: local), second)
    }

    func testReferenceAndElapsedSleepUseLocalDatesThroughRepeatedHour() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        func instant(_ day: Int, hour: Int) throws -> Date {
            try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 11, day: day, hour: hour)))
        }
        let previous = try instant(2, hour: 0)
        let repeated = try instant(3, hour: 0)
        let next = try instant(4, hour: 0)
        let range = previous...next
        XCTAssertEqual(next.timeIntervalSince(repeated), 25 * 3600)
        XCTAssertEqual(SleepComparison.referenceDay(nil, selected: next, range: range, calendar: local), repeated)
        for offset in [5400.0, 9000.0] {
            let occurrence = repeated.addingTimeInterval(offset)
            XCTAssertNil(SleepComparison.referenceDay(occurrence, selected: repeated, range: range, calendar: local))
            XCTAssertEqual(SleepComparison.referenceDay(occurrence, selected: next, range: range, calendar: local), repeated)
        }
        let longer = try instant(3, hour: 3)
        let shorter = try instant(2, hour: 3)
        let selected = SleepSummary(segments: [.init(stage: .asleepCore, start: repeated, end: longer)],
                                    within: DateInterval(start: repeated, end: longer))
        let reference = SleepSummary(segments: [.init(stage: .asleepCore, start: previous, end: shorter)],
                                     within: DateInterval(start: previous, end: shorter))
        let report = SleepComparison(selected: result(selected), reference: result(reference), goal: SleepGoal(), calendar: local)
        XCTAssertEqual(report.rows.first?.selected, 14400)
        XCTAssertEqual(report.rows.first?.reference, 10800)
        XCTAssertEqual(report.rows.first?.differenceLabel, "+1 小时")
    }

    func testReuseOnlyExactWakeDayEvenIfItHasNoSamples() throws {
        let empty = SleepSummary(segments: [], within: DateInterval(start: date(-1800), end: date(-720)))
        let source = SleepData(summaries: [night(420), empty])
        let emptySelection = SleepData(summaries: [SleepSummary(segments: [], within: DateInterval(start: date(-360), end: date(720))),
                                                    night(360, earlier: true)])
        XCTAssertTrue(emptySelection.vitalNights.isEmpty)
        XCTAssertEqual(emptySelection.comparisonNight(on: date(-1440), calendar: calendar)?.stages?.summary.asleepDuration, 21600)
        let reused = try XCTUnwrap(source.comparisonNight(on: date(-1440), calendar: calendar))
        XCTAssertNil(reused.stages)
        XCTAssertNil(source.comparisonNight(on: date(-2880), calendar: calendar))
        XCTAssertNil(SleepData(summaries: [night(60)], mode: .nap).comparisonNight(on: date(0), calendar: calendar))
    }
}
