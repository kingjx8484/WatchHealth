import Foundation
import HealthKit
import SwiftUI
import XCTest
@testable import WatchHealth

final class AnalysisTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar
    }

    private func day(_ offset: Int) -> Date { Date(timeIntervalSince1970: Double(offset) * 86400) }

    private func point(_ offset: Int, _ value: Double) -> MetricTrend.Point {
        MetricTrend.Point(day: day(offset), value: value, minimum: nil, maximum: nil, series: 0)
    }

    func testTrendListUsesSamePeriodMedianAndKeepsEmptyDaysWhenSelectionChanges() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-8, 60), point(-2, 0), point(0, 20)]
        ])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        for period in TrendPeriod.allCases {
            selection.period = period
            let result = trend(selection, history: history)
            let readings = result.readings(goals: DailyGoals())
            let expected = period == .week ? 10.0 : 20.0
            XCTAssertEqual(result.series.median, expected)
            XCTAssertEqual(readings.median, expected)
            XCTAssertEqual(readings.rows.count, period.rawValue)
            XCTAssertEqual(readings.recorded, period == .week ? 2 : 3)
            XCTAssertNil(readings.selection(day(-1))?.difference)
            XCTAssertEqual(readings.selection(day(-2))?.difference, -expected)
            XCTAssertEqual(readings.selection(day(0))?.difference, 20 - expected)
        }
    }

    func testStressInverseMappingClampsAndNeedsPositiveBaseline() {
        let baseline: [Double?] = [nil, 40, 50, 800, .nan, 0]
        let cases: [(Double, Int)] = [(50, 50), (45, 60), (60, 30), (25, 100), (0.1, 100), (80, 0), (49.6, 51)]
        for (value, score) in cases {
            XCTAssertEqual(AnalysisMetric.stressScore(variability: value, previousDays: baseline), score)
        }
        let invalid: [Double?] = [nil, 0, -1, .nan, .infinity]
        for value in invalid {
            XCTAssertNil(AnalysisMetric.stressScore(variability: value, previousDays: baseline))
        }
        XCTAssertNil(AnalysisMetric.stressScore(variability: 45, previousDays: [0, nil, 40, 50, .infinity]))
        let old: [Double?] = [80, 50, 60] + Array<Double?>(repeating: nil, count: 26)
        XCTAssertNil(AnalysisMetric.stressScore(variability: 45, previousDays: old))
    }

    func testRollingBaselineIncludesHistoryBeforeMonthAndNeverFutureValues() {
        let input = [point(-57, 40), point(-56, 50), point(-55, 60), point(-29, 45), point(-28, 50),
                     point(-27, 48), point(-26, 45), point(0, 300), point(1, 99)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.variability: input])
        let stress = history.series(.stress, in: .month)
        XCTAssertEqual(stress.points.map(\.day), [day(-29), day(-28), day(-27), day(-26), day(0)])
        XCTAssertEqual(stress.points.map(\.value), [60, 50, 54, 56, 0])
        XCTAssertEqual(stress.median, 54)
        XCTAssertEqual(stress.verticalDomain, 0...100)
        XCTAssertEqual(history.series(.stress, in: .week).points.map(\.value), [0])
        XCTAssertEqual(history.series(.variability, in: .week).median, 300)
    }

    func testAggregationUsesLocalWindowGapsRangeAndRealZeroMinutes() throws {
        let readings: [AnalysisMetric: [MetricTrend.Point]] = [
            .exercise: [point(-30, 600), point(-29, 90), point(-7, 100), point(-6, 0), point(-4, 30),
                        point(-3, 90), point(-2, -1), point(-1, .infinity), point(0, 20), point(1, 50)],
            .daylight: [point(0, 0)], .resting: [point(-1, 0), point(-2, .nan), point(0, 64)]
        ]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: readings)
        let week = history.series(.exercise, in: .week)
        XCTAssertEqual(week.dailyValues, [0, nil, 30, 90, nil, nil, 20])
        XCTAssertEqual(week.points.map(\.value), [0, 30, 90, 20])
        XCTAssertEqual(week.points.map(\.series), [0, 1, 1, 3])
        XCTAssertEqual(week.median, 25)
        XCTAssertEqual(week.range, 0...90)
        XCTAssertEqual(history.series(.exercise, in: .month).points.count, 6)
        XCTAssertEqual(history.series(.exercise, in: .month).median, 60)
        XCTAssertEqual(history.series(.resting, in: .week).points.map(\.value), [64])
        let flat = history.series(.daylight, in: .month)
        XCTAssertEqual(flat.median, 0)
        XCTAssertLessThan(flat.verticalDomain.lowerBound, flat.verticalDomain.upperBound)
        XCTAssertEqual(history.dates(in: .week), (-6...0).map { day($0) })
        XCTAssertEqual(history.dates(in: .month).count, 30)
        XCTAssertEqual(try XCTUnwrap(history.dates(in: .month).first), day(-29))
    }

    func testSleepUsesWakeDayAndOnlyStagedSeconds() {
        let midnight = day(0)
        let interval = DateInterval(start: midnight.addingTimeInterval(-21600), end: midnight.addingTimeInterval(43200))
        let summary = SleepSummary(segments: [
            .init(stage: .asleepCore, start: midnight.addingTimeInterval(-3600), end: midnight.addingTimeInterval(21600)),
            .init(stage: .awake, start: midnight, end: midnight.addingTimeInterval(1800)),
            .init(stage: .asleepUnspecified, start: midnight.addingTimeInterval(21600), end: interval.end)
        ], within: interval)
        let empty = SleepSummary(segments: [], within: DateInterval(start: day(-2), end: day(-1)))
        let history = AnalysisHistory(at: interval.end, calendar: calendar, nights: [summary, empty])
        let series = history.series(.sleep, in: .week)
        XCTAssertEqual(series.points.map(\.day), [midnight])
        XCTAssertEqual(series.median, 6.5)
    }

    func testEmptyAndFailedReadingsHaveNoFabricatedPoints() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, failed: [.variability])
        XCTAssertFalse(history.hasRecords(in: .month))
        XCTAssertFalse(AnalysisHistory(at: day(0), calendar: calendar, daily: [.variability: [point(-30, 45)]]).hasRecords(in: .month))
        XCTAssertTrue(AnalysisHistory(at: day(0), calendar: calendar, daily: [.daylight: [point(0, 0)]]).hasRecords(in: .month))
        XCTAssertEqual(history.failed, [.variability, .stress])
        for metric in AnalysisMetric.allCases {
            let series = history.series(metric, in: .month)
            XCTAssertNil(series.median)
            XCTAssertNil(series.range)
            XCTAssertTrue(series.points.isEmpty)
        }
    }

    private func trend(_ selection: AnalysisSelection, history: AnalysisHistory?, access: HealthAccess = .requested,
                       needsGuide: Bool = false) -> AnalysisTrend {
        AnalysisTrend(selection: selection, history: history, access: access, needsAccessGuide: needsGuide,
                      at: day(0), calendar: calendar)
    }

    func testCompletenessCountsEmptyWindowsOnlyAfterSuccessfulRead() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar)
        var selection = AnalysisSelection()
        XCTAssertNil(trend(selection, history: nil).completeness)
        for period in TrendPeriod.allCases {
            selection.period = period
            for metric in AnalysisMetric.allCases {
                selection.metric = metric
                let completeness = try XCTUnwrap(trend(selection, history: history).completeness)
                XCTAssertEqual(completeness.totalDays, period.rawValue)
                XCTAssertEqual(completeness.coverage, .days(valid: 0, missing: period.rawValue))
                XCTAssertEqual(completeness.failedCount, 0)
                XCTAssertEqual(completeness.pendingCount, 0)
                XCTAssertNil(completeness.status)
            }
        }
    }

    func testCompletenessReportsOnlyTheAffectedIndicators() {
        let failed = AnalysisHistory(at: day(0), calendar: calendar, failed: [.variability])
        let waiting = AnalysisHistory(at: day(0), calendar: calendar, pending: [.sleep])
        XCTAssertEqual(trend(AnalysisSelection(), history: failed).completeness?.status,
                       "有 2 项分析指标读取失败，请下拉重试。")
        XCTAssertEqual(trend(AnalysisSelection(), history: waiting).completeness?.status,
                       "有 1 项分析指标待授权。")
    }

    func testCompletenessUsesSelectedWindowRealZeroAndGapsWithoutFillingMedian() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-30, 120), point(-29, 60), point(-7, 30), point(-3, 0), point(-1, -2), point(0, .nan)]
        ])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        let week = trend(selection, history: history)
        let weekly = try XCTUnwrap(week.completeness)
        XCTAssertEqual(weekly.coverage, .days(valid: 1, missing: 6))
        XCTAssertEqual(weekly.summary, "有效 1 天 · 缺失 6 天")
        XCTAssertEqual(week.series.median, 0)
        selection.period = .month
        let month = trend(selection, history: history)
        let monthly = try XCTUnwrap(month.completeness)
        XCTAssertEqual(monthly.totalDays, 30)
        XCTAssertEqual(monthly.coverage, .days(valid: 3, missing: 27))
        XCTAssertEqual(month.series.median, 30)
        XCTAssertEqual(month.series.range, 0...60)
    }

    func testCompletenessCountsEachRecordedZeroDayOnceAcrossFullWindows() throws {
        let input = (-29...0).map { point($0, 0) } + [point(-30, 90), point(0, 0)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: input])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        for period in TrendPeriod.allCases {
            selection.period = period
            let result = trend(selection, history: history)
            let coverage = try XCTUnwrap(result.completeness)
            XCTAssertEqual(coverage.coverage, .days(valid: period.rawValue, missing: 0))
            XCTAssertEqual(result.series.points.first?.day, day(1 - period.rawValue))
            XCTAssertEqual(result.series.range, 0...0)
            XCTAssertEqual(result.series.median, 0)
            XCTAssertNil(result.message)
            XCTAssertFalse(result.showsEmptyExerciseList)
            XCTAssertEqual(result.readings(goals: DailyGoals()).exerciseSummary,
                           "近 \(period.rawValue) 天有 \(period.rawValue) 天记录，0 天达成个人目标（每天 30 分钟）。")
        }
    }

    func testCompletenessUsesLocalDaysAcrossDSTAndStopsAtReadTime() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 3, day: 12, hour: 14)))
        let dates = TrendPeriod.week.dates(endingAt: now, calendar: local)
        let first = try XCTUnwrap(dates.first)
        let last = try XCTUnwrap(dates.last)
        XCTAssertEqual(last.timeIntervalSince(first), 143.0 * 3600)
        let input = (Array(dates.dropLast()) + [now.addingTimeInterval(1)]).map {
            MetricTrend.Point(day: $0, value: 5, minimum: nil, maximum: nil, series: 0)
        }
        var selection = AnalysisSelection()
        selection.metric = .daylight
        for period in TrendPeriod.allCases {
            selection.period = period
            let history = AnalysisHistory(at: now, calendar: local, daily: [.daylight: input])
            let result = AnalysisTrend(selection: selection, history: history, access: .requested,
                                       needsAccessGuide: false, at: now, calendar: local)
            let completeness = try XCTUnwrap(result.completeness)
            XCTAssertEqual(completeness.totalDays, period.rawValue)
            XCTAssertEqual(completeness.coverage, .days(valid: 6, missing: period.rawValue - 6))
            XCTAssertEqual(result.series.points.map(\.day), Array(dates.dropLast()))
        }
    }

    func testCompletenessCountsComputedZeroStressButNotDaysWithoutBaseline() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .variability: [point(-3, 40), point(-2, 40), point(-1, 40), point(0, 80)]
        ])
        var selection = AnalysisSelection()
        let stress = trend(selection, history: history)
        XCTAssertEqual(stress.series.median, 0)
        let calculated = try XCTUnwrap(stress.completeness)
        XCTAssertEqual(calculated.coverage, .days(valid: 1, missing: 6))
        selection.metric = .variability
        let source = try XCTUnwrap(trend(selection, history: history).completeness)
        XCTAssertEqual(source.coverage, .days(valid: 4, missing: 3))
    }

    func testAnalysisGridUsesTwoColumnsThroughDefaultTypeSize() {
        let sizes: [DynamicTypeSize] = [.xSmall, .small, .medium, .large]
        for size in sizes {
            let layout = DashboardLayout(typeSize: size)
            XCTAssertEqual(layout.metricColumnCount, 2)
            XCTAssertEqual(layout.metricColumns.count, 2)
            XCTAssertFalse(layout.stacked)
        }
    }

    func testAnalysisGridStacksFromExtraLargeThroughLargestAccessibilitySize() {
        let sizes: [DynamicTypeSize] = [.xLarge, .xxLarge, .xxxLarge, .accessibility1, .accessibility2,
                                        .accessibility3, .accessibility4, .accessibility5]
        for size in sizes {
            let layout = DashboardLayout(typeSize: size)
            XCTAssertEqual(layout.metricColumnCount, 1)
            XCTAssertEqual(layout.metricColumns.count, 1)
            XCTAssertTrue(layout.stacked)
        }
    }

    func testMetricGridUsesFlexibleTracksRatherThanAddingAdaptiveColumns() throws {
        let cases: [(DynamicTypeSize, Int, Int)] = [
            (.large, 2, 3), (.xLarge, 1, 2), (.xxxLarge, 1, 2), (.accessibility1, 1, 1), (.accessibility5, 1, 1)
        ]
        for (size, metrics, presets) in cases {
            let layout = DashboardLayout(typeSize: size)
            let columns = layout.metricColumns
            XCTAssertEqual(columns.count, metrics)
            XCTAssertEqual(layout.waterColumnCount, presets)
            for column in columns {
                guard case .flexible = column.size else { return XCTFail("指标卡不能按屏宽自动增列或使用固定宽度") }
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(column.spacing), 14)
                XCTAssertEqual(column.alignment, Alignment.topLeading)
            }
        }
    }

    func testAnalysisFavoritesEveryOrderedPrefixAndComparisonExclusion() {
        let catalog: [AnalysisMetric] = [.stress, .variability, .resting, .sleep, .exercise, .daylight]
        var visited = 0
        func verify(_ favorites: AnalysisFavorites, pinned: [AnalysisMetric], remaining: [AnalysisMetric]) {
            visited += 1
            let expected = pinned + remaining
            XCTAssertEqual(favorites.orderedMetrics(), expected)
            for primary in catalog {
                XCTAssertEqual(favorites.orderedMetrics(excluding: primary), expected.filter { $0 != primary })
            }
            for next in remaining {
                let updated = favorites.setting(next, favorite: true)
                XCTAssertEqual(updated.setting(next, favorite: false), favorites)
                verify(updated, pinned: pinned + [next], remaining: remaining.filter { $0 != next })
            }
        }
        verify(AnalysisFavorites(), pinned: [], remaining: catalog)
        XCTAssertEqual(visited, 1957)
    }

    func testAnalysisFavoriteNoOpDoesNotRewriteMixedLegacyStorage() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "WatchHealth.analysisFavorites"
        let mixed = ["future", "运动分钟", "exercise", "", "睡眠时长", "future"]
        defaults.set(mixed, forKey: key)
        let saved = AnalysisFavorites.update(.exercise, favorite: true, in: defaults)
        let unchanged = AnalysisFavorites.update(.daylight, favorite: false, in: defaults)
        XCTAssertEqual(unchanged, saved)
        XCTAssertEqual(saved.orderedMetrics(), [.exercise, .sleep, .stress, .variability, .resting, .daylight])
        XCTAssertEqual(defaults.stringArray(forKey: key), mixed)
        let changed = AnalysisFavorites.update(.daylight, favorite: true, in: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: key), ["future", "exercise", "sleep", "daylight"])
        XCTAssertEqual(changed.orderedMetrics(excluding: .sleep), [.exercise, .daylight, .stress, .variability, .resting])
    }

    func testAnalysisFavoriteStaleRemovalPreservesNewOrderingAndRepinsAtTail() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "WatchHealth.analysisFavorites"
        defaults.set(["exercise", "sleep"], forKey: key)
        let earlier = AnalysisFavorites.load(from: defaults)
        defaults.set(["日光分钟", "future-a", "睡眠时长", "future-b", "resting", "sleep"], forKey: key)
        let removed = AnalysisFavorites.update(.sleep, favorite: !earlier.contains(.sleep), in: defaults)
        XCTAssertFalse(removed.contains(.exercise))
        XCTAssertEqual(removed.orderedMetrics(), [.daylight, .resting, .stress, .variability, .sleep, .exercise])
        XCTAssertEqual(defaults.stringArray(forKey: key), ["daylight", "future-a", "future-b", "resting"])
        let repinned = AnalysisFavorites.update(.sleep, favorite: true, in: defaults)
        XCTAssertEqual(repinned.orderedMetrics(), [.daylight, .resting, .sleep, .stress, .variability, .exercise])
        XCTAssertEqual(AnalysisFavorites.load(from: defaults), repinned)
    }

    func testAnalysisFavoritesUseTapOrderAndRestoreOriginalPositionsWhenRemoved() {
        var favorites = AnalysisFavorites()
        XCTAssertEqual(favorites.orderedMetrics(), AnalysisMetric.allCases)
        favorites.toggle(.daylight)
        favorites.toggle(.sleep)
        favorites.toggle(.resting)
        XCTAssertEqual(favorites.orderedMetrics(), [.daylight, .sleep, .resting, .stress, .variability, .exercise])
        favorites.toggle(.sleep)
        XCTAssertFalse(favorites.contains(.sleep))
        XCTAssertEqual(favorites.orderedMetrics(), [.daylight, .resting, .stress, .variability, .sleep, .exercise])
        favorites.toggle(.sleep)
        XCTAssertEqual(favorites.orderedMetrics(), [.daylight, .resting, .sleep, .stress, .variability, .exercise])
        for metric in [AnalysisMetric.resting, .sleep, .daylight] { favorites.toggle(metric) }
        XCTAssertEqual(favorites.orderedMetrics(), AnalysisMetric.allCases)
    }

    func testEveryAnalysisFavoriteSubsetExcludesOnlyThePrimaryFromComparison() {
        let metrics = AnalysisMetric.allCases
        for mask in 0..<(1 << metrics.count) {
            var favorites = AnalysisFavorites()
            var pinned: [AnalysisMetric] = []
            for index in metrics.indices.reversed() where mask & (1 << index) != 0 {
                pinned.append(metrics[index])
                favorites.toggle(metrics[index])
            }
            let expected = pinned + metrics.filter { !pinned.contains($0) }
            XCTAssertEqual(favorites.orderedMetrics(), expected)
            for primary in metrics {
                XCTAssertEqual(favorites.orderedMetrics(excluding: primary), expected.filter { $0 != primary })
                XCTAssertEqual(favorites.contains(primary), pinned.contains(primary))
            }
        }
    }

    func testAnalysisFavoritesRoundTripAcrossDefaultsInstancesIncludingLastRemoval() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var favorites = AnalysisFavorites.load(from: defaults)
        XCTAssertEqual(favorites, AnalysisFavorites())
        favorites.toggle(.exercise)
        favorites.toggle(.variability)
        favorites.save(to: defaults)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        var restored = AnalysisFavorites.load(from: reopened)
        XCTAssertEqual(restored, favorites)
        XCTAssertEqual(restored.orderedMetrics(), [.exercise, .variability, .stress, .resting, .sleep, .daylight])
        restored.toggle(.exercise)
        restored.save(to: reopened)
        XCTAssertEqual(AnalysisFavorites.load(from: defaults).orderedMetrics().first, .variability)
        restored.toggle(.variability)
        restored.save(to: reopened)
        XCTAssertEqual(AnalysisFavorites.load(from: defaults), AnalysisFavorites())
    }

    func testAnalysisFavoritesNormalizeTitlesAndIDsAndPreserveUnknownPreferences() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stored: [Any] = ["睡眠时长", "future", "sleep", 42, "压力", "", "variability", "心率变异性", "future"]
        defaults.set(stored, forKey: "WatchHealth.analysisFavorites")
        var favorites = AnalysisFavorites.load(from: defaults)
        XCTAssertEqual(favorites.orderedMetrics(), [.sleep, .stress, .variability, .resting, .exercise, .daylight])
        favorites.toggle(.stress)
        favorites.toggle(.daylight)
        favorites.save(to: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: "WatchHealth.analysisFavorites"), ["sleep", "future", "variability", "daylight"])
        XCTAssertEqual(AnalysisFavorites.load(from: defaults), favorites)
    }

    func testAnalysisFavoriteMigrationRecognizesAllSixTitlesAndKeepsFirstOccurrence() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "WatchHealth.analysisFavorites"
        let titles = ["日光分钟", "睡眠时长", "运动分钟", "静息心率", "心率变异性", "压力"]
        let identifiers = ["daylight", "sleep", "exercise", "resting", "variability", "stress"]
        let stored = titles + Array(identifiers.reversed())
        defaults.set(stored, forKey: key)
        let migrated = AnalysisFavorites.load(from: defaults)
        XCTAssertEqual(migrated.orderedMetrics(), [.daylight, .sleep, .exercise, .resting, .variability, .stress])
        XCTAssertTrue(AnalysisMetric.allCases.allSatisfy { migrated.contains($0) })
        XCTAssertEqual(defaults.stringArray(forKey: key), stored)
        migrated.save(to: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: key), identifiers)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(AnalysisFavorites.load(from: reopened), migrated)
    }

    func testAnalysisFavoriteEditMergesWithChangesSinceThePageLoaded() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "WatchHealth.analysisFavorites"
        defaults.set(["睡眠时长", "exercise"], forKey: key)
        let page = AnalysisFavorites.load(from: defaults)
        let other = try XCTUnwrap(UserDefaults(suiteName: suite))
        other.set(["future", "日光分钟", "sleep", "睡眠时长"], forKey: key)
        let updated = AnalysisFavorites.update(.resting, favorite: !page.contains(.resting), in: defaults)
        XCTAssertEqual(other.stringArray(forKey: key), ["future", "daylight", "sleep", "resting"])
        XCTAssertFalse(updated.contains(.exercise))
        XCTAssertEqual(updated.orderedMetrics(excluding: .sleep), [.daylight, .resting, .stress, .variability, .exercise])
        XCTAssertEqual(updated, AnalysisFavorites.load(from: other))
    }

    func testRepeatedAnalysisFavoriteIntentDoesNotToggleOrReorderExistingItems() {
        let empty = AnalysisFavorites()
        let first = empty.setting(.sleep, favorite: true)
        let second = first.setting(.exercise, favorite: true)
        XCTAssertEqual(second.setting(.sleep, favorite: true), second)
        XCTAssertEqual(second.setting(.stress, favorite: false), second)
        XCTAssertEqual(second.setting(.exercise, favorite: false), first)
        XCTAssertEqual(first.setting(.sleep, favorite: false), empty)
        XCTAssertEqual(second.orderedMetrics(), [.sleep, .exercise, .stress, .variability, .resting, .daylight])
    }

    func testRemovingLastKnownAnalysisFavoriteKeepsUnknownIDsAcrossReloads() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "WatchHealth.analysisFavorites"
        defaults.set(["future-a", "睡眠时长", "future-b", "sleep"], forKey: key)
        let removed = AnalysisFavorites.update(.sleep, favorite: false, in: defaults)
        XCTAssertEqual(removed.orderedMetrics(), AnalysisMetric.allCases)
        XCTAssertEqual(defaults.stringArray(forKey: key), ["future-a", "future-b"])
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(AnalysisFavorites.update(.sleep, favorite: false, in: reopened), removed)
        let added = AnalysisFavorites.update(.exercise, favorite: true, in: reopened)
        XCTAssertEqual(added.orderedMetrics().first, .exercise)
        XCTAssertEqual(defaults.stringArray(forKey: key), ["future-a", "future-b", "exercise"])
    }

    func testAnalysisFavoritesDoNotReplaceLegacyDismissalOrTodayCardOrder() throws {
        let suite = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "WatchHealth.baselineDismissed")
        var favorites = AnalysisFavorites.load(from: defaults)
        favorites.toggle(.daylight)
        favorites.save(to: defaults)
        XCTAssertNil(defaults.object(forKey: "WatchHealth.todayCards"))
        XCTAssertTrue(TodayCardPreferences.load(from: defaults).hidden.contains(.baseline))
        var cards = TodayCardPreferences(order: [.metrics, .activity], hidden: [.habits])
        cards.save(to: defaults)
        favorites.toggle(.resting)
        favorites.save(to: defaults)
        XCTAssertEqual(TodayCardPreferences.load(from: defaults), cards)
        cards.restoreDefaults()
        cards.save(to: defaults)
        XCTAssertEqual(AnalysisFavorites.load(from: defaults), favorites)
        XCTAssertTrue(defaults.bool(forKey: "WatchHealth.baselineDismissed"))
    }

    func testFavoriteOrderingKeepsOverlayRolesUntilGridSelectionSwapsThem() throws {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(0, 0)], .resting: [point(0, 62)]
        ])
        var selection = AnalysisSelection()
        selection.period = .month
        selection.metric = .exercise
        selection.comparisonMetric = .resting
        selection.dismissedNoticeDay = day(0)
        selection.gridExpanded = true
        var favorites = AnalysisFavorites()
        favorites.toggle(.resting)
        favorites.toggle(.exercise)
        let overlay = try XCTUnwrap(AnalysisOverlay(selection: selection, history: history))
        XCTAssertEqual(overlay.primary.metric, .exercise)
        XCTAssertEqual(overlay.secondary.metric, .resting)
        XCTAssertEqual(overlay.primary.value(on: day(0)), 0)
        XCTAssertEqual(favorites.orderedMetrics(excluding: selection.metric).first, .resting)
        XCTAssertTrue(selection.gridExpanded)
        XCTAssertEqual(selection.dismissedNoticeDay, day(0))
        let first = try XCTUnwrap(favorites.orderedMetrics().first)
        selection.selectFromGrid(first)
        let swapped = try XCTUnwrap(AnalysisOverlay(selection: selection, history: history))
        XCTAssertEqual(swapped.primary.metric, .resting)
        XCTAssertEqual(swapped.secondary.metric, .exercise)
        XCTAssertEqual(swapped.defaultDay, overlay.defaultDay)
        XCTAssertEqual(swapped.period, .month)
        XCTAssertFalse(selection.gridExpanded)
        XCTAssertNil(selection.dismissedNoticeDay)
        XCTAssertEqual(favorites.orderedMetrics(excluding: selection.metric).first, .exercise)
    }

    func testFavoriteGridPreservesPendingFailedEmptyAndRealZeroReadings() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: [point(0, 0)]],
                                      failed: [.resting], pending: [.sleep])
        var favorites = AnalysisFavorites()
        for metric in [AnalysisMetric.sleep, .resting, .daylight, .exercise] { favorites.toggle(metric) }
        let labels = favorites.orderedMetrics().prefix(4).map { metric in
            AnalysisGridReading(metric: metric, period: .week, history: history, access: .requested).accessibilityValue
        }
        XCTAssertEqual(labels, ["待授权", "读取失败", "无记录", "本期中位数 0 分钟"])
    }

    func testGridAndMenuShareSelectionAndGridCollapsesEvenWhenReselecting() {
        var selection = AnalysisSelection()
        XCTAssertFalse(selection.gridExpanded)
        XCTAssertEqual(AnalysisSelection.gridTitle, "全部 6 项 · 本期中位数")
        selection.period = .month
        selection.metric = .exercise
        for option in AnalysisMetric.allCases {
            selection.gridExpanded = true
            selection.selectFromGrid(option)
            XCTAssertEqual(selection.metric, option)
            XCTAssertFalse(selection.gridExpanded)
            XCTAssertEqual(selection.period, .month)
            selection.gridExpanded = true
            selection.selectFromGrid(option)
            XCTAssertFalse(selection.gridExpanded)
        }
        selection.period = .week
        XCTAssertEqual(selection.metric, .daylight)
        selection.metric = .resting
        XCTAssertEqual(selection.period, .week)
    }

    func testSwitchToMissingMetricClearsChartMedianRangeAndRecordedCount() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.resting: [point(-2, 54), point(0, 62)]])
        var selection = AnalysisSelection()
        selection.metric = .resting
        let populated = trend(selection, history: history)
        XCTAssertNil(populated.message)
        XCTAssertEqual(populated.recordedLabel, "已记录 2 天")
        XCTAssertEqual(populated.series.median, 58)
        XCTAssertEqual(populated.rangeLabel, "本期范围 54 – 62 次/分")
        selection.selectFromGrid(.exercise)
        for period in TrendPeriod.allCases {
            selection.period = period
            let empty = trend(selection, history: history)
            XCTAssertEqual(empty.message, "近 \(period.rawValue) 天暂无可读记录")
            XCTAssertNil(empty.recordedLabel)
            XCTAssertNil(empty.series.median)
            XCTAssertNil(empty.rangeLabel)
            XCTAssertTrue(empty.series.points.isEmpty)
            XCTAssertFalse(empty.showsAccessGuide)
        }
    }

    func testGridDifferentiatesZeroMissingPendingAndFailedReadingsForVoiceOver() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: [point(0, 0)]],
                                      failed: [.variability], pending: [.resting])
        func reading(_ metric: AnalysisMetric) -> AnalysisGridReading {
            AnalysisGridReading(metric: metric, period: .week, history: history, access: .requested)
        }
        XCTAssertEqual(reading(.exercise).value, "0")
        XCTAssertEqual(reading(.exercise).unit, "分钟")
        XCTAssertEqual(reading(.exercise).accessibilityValue, "本期中位数 0 分钟")
        XCTAssertEqual(reading(.daylight).accessibilityValue, "无记录")
        XCTAssertEqual(reading(.resting).value, "待授权")
        XCTAssertEqual(reading(.variability).value, "读取失败")
        XCTAssertEqual(reading(.stress).accessibilityValue, "读取失败")
        XCTAssertTrue(reading(.stress).unit.isEmpty)
    }

    func testGridAccessStatesNeverAnnounceAnOldMedian() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: [point(0, 30)]])
        let cases: [(HealthAccess, String)] = [(.checking, "读取中"), (.failed, "权限检查失败"),
                                               (.needsRequest, "待授权"), (.unavailable, "设备不支持")]
        for (access, message) in cases {
            let reading = AnalysisGridReading(metric: .exercise, period: .month, history: history, access: access)
            XCTAssertEqual(reading.accessibilityValue, message)
            XCTAssertTrue(reading.unit.isEmpty)
        }
        XCTAssertEqual(AnalysisGridReading(metric: .sleep, period: .week, history: nil, access: .requested).value, "读取中")
        XCTAssertEqual(AnalysisGridReading(metric: .stress, period: .week, history: history, access: .requested).value, "记录不足")
    }

    func testFailedTrendAloneDoesNotSuggestMissingAuthorization() {
        let failed = AnalysisHistory(at: day(0), calendar: calendar, failed: [.variability])
        let selection = AnalysisSelection()
        let result = trend(selection, history: failed)
        XCTAssertFalse(result.isLoading)
        XCTAssertFalse(result.showsAccessGuide)
        XCTAssertTrue(trend(selection, history: failed, needsGuide: true).showsAccessGuide)
        XCTAssertTrue(trend(selection, history: nil).isLoading)
        XCTAssertFalse(trend(selection, history: nil, access: .failed).isLoading)
    }

    func testTrendLoadingFailureAndInsufficientStressNeverDisplayZero() {
        let selection = AnalysisSelection()
        let insufficient = AnalysisHistory(at: day(0), calendar: calendar, daily: [.variability: [point(0, 54)]])
        let failed = AnalysisHistory(at: day(0), calendar: calendar, failed: [.variability])
        let loading = trend(selection, history: nil)
        let error = trend(selection, history: failed)
        let sparse = trend(selection, history: insufficient)
        XCTAssertEqual(loading.message, "正在读取近期记录…")
        XCTAssertEqual(error.message, "读取失败，请解锁设备后下拉重试。")
        XCTAssertEqual(sparse.message, "心率变异性记录不足，暂时无法计算压力分。")
        for result in [loading, error, sparse] {
            XCTAssertNil(result.series.median)
            XCTAssertTrue(result.series.points.isEmpty)
            XCTAssertNil(result.rangeLabel)
            XCTAssertNil(result.recordedLabel)
        }
        XCTAssertTrue(AnalysisMetric.stress.explanation.contains("此前 28 天心率变异性日均值"))
    }

    func testTrendGuideTracksSelectedWindowAllMetricsAndPendingPermissions() {
        let older = AnalysisHistory(at: day(0), calendar: calendar, daily: [.exercise: [point(-10, 0)]])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        XCTAssertTrue(trend(selection, history: older).showsAccessGuide)
        selection.period = .month
        let month = trend(selection, history: older)
        XCTAssertFalse(month.showsAccessGuide)
        XCTAssertEqual(month.series.median, 0)
        XCTAssertEqual(month.recordedLabel, "已记录 1 天")
        XCTAssertNil(month.message)
        XCTAssertTrue(trend(selection, history: older, needsGuide: true).showsAccessGuide)
        XCTAssertFalse(trend(selection, history: nil).showsAccessGuide)
    }

    func testBlockedAccessOrFailedMetricCannotReusePreviousChartValues() {
        let daily: [AnalysisMetric: [MetricTrend.Point]] = [.exercise: [point(0, 15)]]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: daily)
        let failed = AnalysisHistory(at: day(0), calendar: calendar, daily: daily, failed: [.exercise])
        var selection = AnalysisSelection()
        selection.metric = .exercise
        for access in [HealthAccess.checking, .failed, .unavailable, .needsRequest] {
            let blocked = trend(selection, history: history, access: access, needsGuide: true)
            XCTAssertNotNil(blocked.message)
            if access == .unavailable { XCTAssertEqual(blocked.message, "此设备不支持读取健康数据，无法显示趋势。") }
            if access == .needsRequest { XCTAssertEqual(blocked.message, "获得读取权限后可查看趋势。") }
            XCTAssertNil(blocked.completeness)
            XCTAssertTrue(blocked.series.points.isEmpty)
            XCTAssertNil(blocked.series.median)
            XCTAssertNil(blocked.rangeLabel)
        }
        XCTAssertNil(failed.series(.exercise, in: .week).median)
        XCTAssertTrue(trend(selection, history: failed).message?.contains("读取失败") == true)
    }

    func testCalendarWindowsRespectSpringForward() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: 3, day: 12, hour: 14)))
        let history = AnalysisHistory(at: now, calendar: local)
        let week = history.dates(in: .week)
        XCTAssertEqual(week.map { local.component(.day, from: $0) }, [6, 7, 8, 9, 10, 11, 12])
        XCTAssertTrue(week.allSatisfy { local.component(.hour, from: $0) == 0 })
    }

    func testExtremeRatiosSaturateWithoutOverflowAndMissingDaysUseSlots() {
        let tiny = Double.leastNonzeroMagnitude
        let huge = Double.greatestFiniteMagnitude
        XCTAssertEqual(AnalysisMetric.stressScore(variability: huge, previousDays: [tiny, tiny, tiny]), 0)
        XCTAssertEqual(AnalysisMetric.stressScore(variability: tiny, previousDays: [huge, huge, huge]), 100)
        XCTAssertEqual(AnalysisMetric.stressScore(variability: tiny, previousDays: [tiny, tiny, tiny]), 50)
        XCTAssertEqual(AnalysisMetric.stressScore(variability: huge, previousDays: [huge, huge, huge, huge]), 50)
        XCTAssertNil(AnalysisMetric.stressScore(variability: 50, previousDays: []))
        XCTAssertNil(AnalysisMetric.stressScore(variability: 50, previousDays: [50]))
        let prior: [Double?] = [50, 50, 50] + Array<Double?>(repeating: nil, count: 25)
        XCTAssertEqual(AnalysisMetric.stressScore(variability: 50, previousDays: prior), 50)
        XCTAssertNil(AnalysisMetric.stressScore(variability: 50, previousDays: prior + [nil]))
    }

    func testMidnightDSTGapDoesNotMoveHistoryAwayFromItsDailyKeys() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try XCTUnwrap(local.date(from: DateComponents(year: 2018, month: 11, day: 4, hour: 18)))
        let prior = try XCTUnwrap(local.date(from: DateComponents(year: 2018, month: 11, day: 3, hour: 0)))
        let yesterday = MetricTrend.Point(day: prior, value: 50, minimum: nil, maximum: nil, series: 0)
        let history = AnalysisHistory(at: now, calendar: local, daily: [.resting: [yesterday]])
        let dates = history.dates(in: .week)
        XCTAssertEqual(dates.map { local.component(.hour, from: $0) }, [0, 0, 0, 0, 0, 0, 1])
        XCTAssertEqual(dates, TrendPeriod.week.dates(endingAt: now, calendar: local))
        XCTAssertEqual(history.series(.resting, in: .week).points.map(\.day), [prior])
        XCTAssertEqual(TrendPeriod.month.dates(endingAt: now, calendar: local, precedingDays: 28).count, 58)
    }

    func testInvalidWindowInputsReturnNoDatesOrPoints() {
        let invalid = Date(timeIntervalSinceReferenceDate: .nan)
        let history = AnalysisHistory(at: invalid, calendar: calendar, daily: [.exercise: [point(0, 60)]])
        XCTAssertTrue(history.dates(in: .week).isEmpty)
        XCTAssertTrue(history.series(.exercise, in: .month).points.isEmpty)
        for extra in [Int.min, -1, 29, Int.max] {
            XCTAssertTrue(TrendPeriod.month.dates(endingAt: day(0), calendar: calendar, precedingDays: extra).isEmpty)
        }
    }

    func testChartAxisShowsLocalEndpointsAndKeepsIsolatedValuesInFiniteDomain() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .exercise: [point(-6, 0)], .variability: [point(0, .greatestFiniteMagnitude)]
        ])
        let week = history.series(.exercise, in: .week)
        XCTAssertEqual(week.axisDays, [day(-6), day(-4), day(-2), day(0)])
        XCTAssertEqual(week.points.count, 1)
        XCTAssertEqual(week.verticalDomain, 0...1)
        let month = history.series(.variability, in: .month)
        XCTAssertEqual(month.axisDays, [day(-29), day(-19), day(-10), day(0)])
        XCTAssertTrue(month.verticalDomain.lowerBound.isFinite)
        XCTAssertTrue(month.verticalDomain.upperBound.isFinite)
        XCTAssertLessThan(month.verticalDomain.lowerBound, month.verticalDomain.upperBound)
        XCTAssertTrue(month.verticalDomain.contains(Double.greatestFiniteMagnitude))
    }

    func testReportRequestsRejectStaleDaysTimeZonesAndBlockedAccess() throws {
        let current = DashboardDay(at: day(0), calendar: calendar)
        func request(_ access: HealthAccess, active: Bool = true, revision: Int = 1) -> ReportRequest? {
            ReportRequest(at: day(0), calendar: calendar, loadedDay: current, access: access, active: active, revision: revision)
        }
        let valid = try XCTUnwrap(request(.requested))
        XCTAssertEqual(valid.today, day(0))
        XCTAssertNotEqual(valid, request(.requested, revision: 2))
        XCTAssertNil(request(.requested, active: false))
        for access in [HealthAccess.checking, .failed, .needsRequest, .unavailable] { XCTAssertNil(request(access)) }
        XCTAssertNil(ReportRequest(at: day(1), calendar: calendar, loadedDay: current, access: .requested, active: true, revision: 1))
        var shifted = calendar
        shifted.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        XCTAssertNil(ReportRequest(at: day(0), calendar: shifted, loadedDay: current, access: .requested, active: true, revision: 1))
    }

    func testPeriodSwitchKeepsEverySelectedMetricEvenWithNoData() {
        let empty = AnalysisHistory(at: day(0), calendar: calendar)
        var selection = AnalysisSelection()
        XCTAssertEqual(selection.period, .week)
        XCTAssertEqual(selection.metric, .stress)
        for metric in AnalysisMetric.allCases {
            selection.metric = metric
            for period in [TrendPeriod.month, .week, .month, .week] {
                selection.period = period
                XCTAssertEqual(selection.metric, metric)
                let series = selection.series(in: empty)
                XCTAssertEqual(series.dailyValues.count, period.rawValue)
                XCTAssertTrue(series.points.isEmpty)
                XCTAssertNil(series.median)
                XCTAssertNil(series.range)
            }
        }
    }

    func testSwitchRecomputesMedianAndRangeWithoutSwitchingMetrics() {
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [
            .resting: [point(-30, 200), point(-29, 40), point(-7, 44), point(-6, 50), point(-3, 60), point(0, 90)],
            .exercise: [point(-7, 35)]
        ])
        var selection = AnalysisSelection()
        selection.metric = .resting
        let week = selection.series(in: history)
        XCTAssertEqual(week.median, 60)
        XCTAssertEqual(week.range, 50...90)
        selection.period = .month
        let month = selection.series(in: history)
        XCTAssertEqual(month.median, 50)
        XCTAssertEqual(month.range, 40...90)
        XCTAssertEqual(month.points.count, 5)
        selection.metric = .exercise
        XCTAssertEqual(selection.series(in: history).range, 35...35)
        selection.period = .week
        XCTAssertNil(selection.series(in: history).median)
        XCTAssertEqual(selection.metric, .exercise)
        selection.period = .month
        XCTAssertEqual(selection.series(in: history).median, 35)
    }

    func testMedianAndRangeHandleEvenCountsInvalidPointsAndExtremeValues() throws {
        let maximum = Double.greatestFiniteMagnitude
        let readings = [point(-6, maximum), point(-5, .nan), point(-4, maximum / 2),
                        point(-3, .infinity), point(-2, -1), point(-1, 0), point(1, 1)]
        let history = AnalysisHistory(at: day(0), calendar: calendar, daily: [.variability: readings])
        let series = history.series(.variability, in: .week)
        XCTAssertEqual(series.points.count, 2)
        XCTAssertEqual(series.range, (maximum / 2)...maximum)
        let median = try XCTUnwrap(series.median)
        XCTAssertTrue(median.isFinite)
        XCTAssertEqual(median / maximum, 0.75, accuracy: 1e-12)
        XCTAssertTrue(series.verticalDomain.contains(median))
    }

    func testAnalysisSeriesPreservesOnlyMeaningfulZeroesAndValidStressScores() {
        let days = (-6...0).map { day($0) }
        let values: [Date: Double] = [day(-6): 0, day(-5): 100, day(-4): -1, day(-3): 101,
                                     day(-2): .infinity, day(-1): .nan, day(0): 25]
        let pressure = AnalysisSeries(metric: .stress, days: days, values: values)
        XCTAssertEqual(pressure.points.map(\.value), [0, 100, 25])
        XCTAssertEqual(pressure.median, 25)
        XCTAssertEqual(pressure.range, 0...100)
        for metric in [AnalysisMetric.sleep, .variability, .resting] {
            let series = AnalysisSeries(metric: metric, days: days, values: [day(0): 0])
            XCTAssertNil(series.range)
            XCTAssertNil(series.median)
        }
        for metric in [AnalysisMetric.exercise, .daylight] {
            let series = AnalysisSeries(metric: metric, days: days, values: [day(0): 0])
            XCTAssertEqual(series.range, 0...0)
            XCTAssertEqual(series.median, 0)
        }
    }

    func testStressRoundsHalfPointsAndUsesMedianOfEvenBaseline() {
        let baseline: [Double?] = [100, 190, nil, 210, 500, .nan]
        let cases: [(Double, Int)] = [(99, 100), (101, 100), (145, 78), (200, 50), (255, 23), (299, 1), (300, 0)]
        for (current, expected) in cases {
            XCTAssertEqual(AnalysisMetric.stressScore(variability: current, previousDays: baseline), expected)
        }
        XCTAssertNil(AnalysisMetric.stressScore(variability: 100, previousDays: [nil, 0, .infinity, .nan, -1]))
    }

    func testSingleCrossMidnightSleepProducesOneWakeDayMedianAndRangeInBothPeriods() {
        let start = day(0).addingTimeInterval(-7200)
        let end = day(0).addingTimeInterval(18000)
        let summary = SleepSummary(segments: [
            .init(stage: .asleepCore, start: start, end: end),
            .init(stage: .awake, start: day(0).addingTimeInterval(-900), end: day(0).addingTimeInterval(900))
        ], within: DateInterval(start: start, end: end))
        let history = AnalysisHistory(at: end, calendar: calendar, nights: [summary])
        for period in TrendPeriod.allCases {
            let series = history.series(.sleep, in: period)
            XCTAssertEqual(series.points.map(\.day), [day(0)])
            XCTAssertEqual(series.median, 6.5)
            XCTAssertEqual(series.range, 6.5...6.5)
            XCTAssertNil(history.series(.stress, in: period).median)
        }
    }
}
