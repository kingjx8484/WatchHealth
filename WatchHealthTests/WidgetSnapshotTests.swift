import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class WidgetSnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 43200)
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0) ?? result.timeZone
        return result
    }

    private func report(at date: Date, score: Int? = 85, minutes: Int? = 425, steps: Int? = 1234) -> WatchSnapshot {
        WatchSnapshot(recoveryScore: score, state: nil, sleepMinutes: minutes, steps: steps, updatedAt: date)
    }

    private func readings(ongoing: Bool = false) -> TodayReadings {
        var values = TodayReadings()
        values.prepare(for: DashboardDay(at: now, calendar: calendar), access: .requested)
        let night = NightReading(seconds: ongoing ? 59 : 21600, isOngoing: ongoing)
        values.dashboard = Dashboard(recovery: RecoveryReport(newestFirst: [night]), readAt: now)
        values.snapshots[HKQuantityTypeIdentifier.restingHeartRate.rawValue] = MetricSnapshot(latest: .empty, today: .empty)
        values.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .steps)))
        return values
    }

    func testWidgetWatchOnlyNightFieldsClearCachedReadingsButDoNotTriggerRepeatedWrites() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(file: directory.appendingPathComponent("summary.json"))
        let visible = WidgetSnapshot(report(at: now, score: 0, minutes: nil, steps: 0), calendar: calendar)
        XCTAssertTrue(try store.replace(with: visible))
        var watch = WatchSnapshot.clear(at: now)
        watch.sleepDebtNights = 1
        watch.sleepDebtMinutes = 60
        watch.suggestedSleepMinutes = 480
        watch.nightHRVBand = .below
        watch.nightPulseBand = .above
        let decoded = try XCTUnwrap(WatchSnapshot.decode(watch.encoded(), at: now))
        XCTAssertTrue(decoded.hasReadings)
        let empty = WidgetSnapshot(decoded, calendar: calendar)
        XCTAssertFalse(empty.hasReadings)
        XCTAssertTrue(try store.replace(with: empty))
        watch.nightHRVBand = .within
        watch.sleepDebtNights = 2
        XCTAssertFalse(try store.replace(with: WidgetSnapshot(watch, calendar: calendar)))
        let cached = try XCTUnwrap(store.load())
        XCTAssertEqual(cached, empty)
        let timeline = WidgetSnapshotDisplay.timeline(snapshot: cached, at: now, calendar: calendar)
        XCTAssertEqual(timeline.first?.notice, "暂无数据")
        XCTAssertTrue(timeline.allSatisfy { $0.readings == nil })
        XCTAssertTrue(try store.replace(with: visible))
        XCTAssertEqual(try store.load()?.steps, 0)
    }

    func testWidgetRejectsMismatchedSourceDayEvenWhenBothTimestampsAreLocalToday() throws {
        let remote = try XCTUnwrap(TimeZone(secondsFromGMT: 14 * 3600))
        var source = report(at: now, score: 0, minutes: 0, steps: 0)
        source.readAt = now.addingTimeInterval(-60)
        source.reportingDay = WatchReportingDay.key(at: now, timeZone: remote)
        let hidden = WidgetSnapshot(source, calendar: calendar)
        XCTAssertTrue(hidden.isCurrent(at: now, calendar: calendar))
        XCTAssertFalse(hidden.hasReadings)
        XCTAssertNil(WidgetSnapshotDisplay(date: now, snapshot: hidden, calendar: calendar).readings)
        source.reportingDay = WatchReportingDay.key(at: now, timeZone: calendar.timeZone)
        let restored = WidgetSnapshot(source, calendar: calendar)
        XCTAssertFalse(restored.matchesDisplay(of: hidden, calendar: calendar))
        XCTAssertEqual(restored.recoveryScore, 0)
        XCTAssertEqual(restored.sleepText, "不足1分钟")
        XCTAssertEqual(restored.steps, 0)
    }

    func testWidgetRepeatedClockMinuteHasDistinctReportsAndOneCommonExpiry() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let first = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 3, hour: 5, minute: 30)))
        let second = first.addingTimeInterval(3600)
        let earlier = WidgetSnapshot(report(at: first), calendar: local)
        let later = WidgetSnapshot(report(at: second), calendar: local)
        XCTAssertFalse(later.matchesDisplay(of: earlier, calendar: local))
        XCTAssertFalse(earlier.matchesDisplay(of: later, calendar: local))
        let firstEntries = WidgetSnapshotDisplay.timeline(snapshot: earlier, at: first, calendar: local)
        let secondEntries = WidgetSnapshotDisplay.timeline(snapshot: later, at: second, calendar: local)
        XCTAssertEqual(firstEntries.first?.timeLabel, "更新 01:30")
        XCTAssertEqual(secondEntries.first?.timeLabel, "更新 01:30")
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 4, hour: 5)))
        XCTAssertEqual(firstEntries.map(\.date), [first, midnight])
        XCTAssertEqual(secondEntries.map(\.date), [second, midnight])
        XCTAssertNil(secondEntries.last?.readings)
        XCTAssertEqual(secondEntries.last?.notice, "数据已过期")
    }

    func testWidgetProjectionKeepsOnlyThreeMetricsAndReportMetadata() throws {
        var source = report(at: now)
        source.readAt = now.addingTimeInterval(-300)
        source.sleepScore = 92
        source.stressScore = 35
        source.dailyHRV = 42
        source.nightHRVBand = .within
        let snapshot = WidgetSnapshot(source, calendar: calendar)
        let data = try JSONEncoder().encode(snapshot)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["updatedAt", "timeZoneID", "recoveryScore", "sleepMinutes", "sleepOngoing", "steps"]))
        XCTAssertEqual(snapshot.updatedAt, source.readAt)
        XCTAssertEqual(snapshot.recoveryScore, 85)
        XCTAssertEqual(snapshot.sleepText, "7时5分")
        XCTAssertEqual(snapshot.steps, 1234)
        XCTAssertEqual(WidgetSnapshotDisplay(date: now, snapshot: snapshot, calendar: calendar).timeLabel, "更新 11:55")
    }

    func testWidgetAllMissingAndZeroCombinationsAreDistinct() {
        for mask in 0..<8 {
            var source = report(at: now, score: mask & 1 == 0 ? nil : 0, minutes: mask & 2 == 0 ? nil : 0,
                                steps: mask & 4 == 0 ? nil : 0)
            source.stressScore = 50
            let snapshot = WidgetSnapshot(source, calendar: calendar)
            let display = WidgetSnapshotDisplay(date: now, snapshot: snapshot, calendar: calendar)
            XCTAssertEqual(display.readings?.recoveryScore, source.recoveryScore)
            XCTAssertEqual(display.readings?.sleepMinutes, source.sleepMinutes)
            XCTAssertEqual(display.readings?.steps, source.steps)
            XCTAssertEqual(display.notice == nil, mask != 0)
            XCTAssertEqual(display.readings == nil, mask == 0)
        }
    }

    func testWidgetPartialAuthorizationAndFailureSuppressOnlyAffectedReadings() throws {
        let stepID = HKQuantityTypeIdentifier.stepCount.rawValue
        for failed in [false, true] {
            var values = readings()
            if failed { values.dashboard?.failedRecovery.insert(HealthMetric.sleep.id) }
            let sleepBlocked = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar,
                                                           pending: failed ? [] : [HealthMetric.sleep.id]))
            let stepsOnly = WidgetSnapshot(sleepBlocked, calendar: calendar)
            XCTAssertNil(stepsOnly.recoveryScore)
            XCTAssertNil(stepsOnly.sleepMinutes)
            XCTAssertEqual(stepsOnly.steps, 0)

            values = readings()
            if failed { values.snapshots[stepID] = MetricSnapshot(latest: .empty, today: .failed) }
            let stepsBlocked = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar,
                                                           pending: failed ? [] : [stepID]))
            let sleepOnly = WidgetSnapshot(stepsBlocked, calendar: calendar)
            XCTAssertNil(sleepOnly.steps)
            XCTAssertEqual(sleepOnly.sleepMinutes, 360)
            XCTAssertEqual(sleepOnly.recoveryScore, 75)
        }
    }

    func testWidgetOngoingSleepKeepsSubminuteDurationAndZeroStepsWithoutScore() throws {
        let source = try XCTUnwrap(WatchSnapshot(readings: readings(ongoing: true), access: .requested, at: now, calendar: calendar))
        let snapshot = WidgetSnapshot(source, calendar: calendar)
        XCTAssertTrue(snapshot.sleepOngoing)
        XCTAssertEqual(snapshot.sleepText, "不足1分钟")
        XCTAssertNil(snapshot.recoveryScore)
        XCTAssertEqual(snapshot.steps, 0)
        XCTAssertTrue(snapshot.isValid)
    }

    func testWidgetEmptyAndUnavailableStatesNeverInventTimeOrReadings() throws {
        let missing = WidgetSnapshotDisplay.timeline(snapshot: nil, at: now, calendar: calendar)
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(missing.first?.timeLabel, "尚未更新")
        XCTAssertNil(missing.first?.readings)
        for access in [HealthAccess.needsRequest, .unavailable, .failed, .requested] {
            let snapshot = WidgetSnapshot(.clear(for: access, at: now), calendar: calendar)
            let entries = WidgetSnapshotDisplay.timeline(snapshot: snapshot, at: now, calendar: calendar)
            XCTAssertEqual(entries.count, 2)
            XCTAssertTrue(entries.allSatisfy { $0.readings == nil })
            XCTAssertEqual(entries.last?.notice, "数据已过期")
            let entry = try XCTUnwrap(entries.first)
            XCTAssertNil(entry.readings)
            XCTAssertEqual(entry.notice, "暂无数据")
            XCTAssertEqual(entry.timeLabel, "更新 1/1 12:00")
        }
    }

    func testWidgetMidnightEntryStripsEarlierReadingsAndKeepsDatedUpdate() throws {
        let midnight = Date(timeIntervalSince1970: 86400)
        let before = midnight.addingTimeInterval(-1)
        let snapshot = WidgetSnapshot(report(at: now), calendar: calendar)
        let entries = WidgetSnapshotDisplay.timeline(snapshot: snapshot, at: before, calendar: calendar)
        XCTAssertEqual(entries.map(\.date), [before, midnight])
        XCTAssertEqual(entries.first?.readings, snapshot)
        let expired = try XCTUnwrap(entries.last)
        XCTAssertNil(expired.readings)
        XCTAssertEqual(expired.notice, "数据已过期")
        XCTAssertEqual(expired.timeLabel, "更新 1970/1/1 12:00")
        XCTAssertEqual(WidgetSnapshotDisplay.timeline(snapshot: snapshot, at: midnight, calendar: calendar), [expired])
    }

    func testWidgetDatedClearExpiresAtNewYearWithoutRequiringAnotherRead() throws {
        let midnight = Date(timeIntervalSince1970: 0)
        let before = midnight.addingTimeInterval(-60)
        let snapshot = WidgetSnapshot(.clear(for: .needsRequest, at: before), calendar: calendar)
        let entries = WidgetSnapshotDisplay.timeline(snapshot: snapshot, at: before, calendar: calendar)
        XCTAssertEqual(entries.map(\.date), [before, midnight])
        XCTAssertEqual(entries.first?.timeLabel, "更新 12/31 23:59")
        let expired = try XCTUnwrap(entries.last)
        XCTAssertEqual(expired.timeLabel, "更新 1969/12/31 23:59")
        XCTAssertNil(expired.readings)
        XCTAssertEqual(WidgetSnapshotDisplay.timeline(snapshot: snapshot, at: midnight, calendar: calendar), [expired])
    }

    func testWidgetExpiredLabelKeepsItsYearEvenWhenTheTimelineIsNotReloaded() throws {
        let snapshot = WidgetSnapshot(report(at: now, score: 0, minutes: nil, steps: 0), calendar: calendar)
        let entries = WidgetSnapshotDisplay.timeline(snapshot: snapshot, at: now, calendar: calendar)
        let expired = try XCTUnwrap(entries.last)
        let nextYear = try XCTUnwrap(calendar.date(byAdding: .year, value: 1, to: now))
        let later = WidgetSnapshotDisplay(date: nextYear, snapshot: snapshot, calendar: calendar)
        XCTAssertEqual(expired.timeLabel, later.timeLabel)
        XCTAssertEqual(later.timeLabel, "更新 1970/1/1 12:00")
        XCTAssertNil(expired.readings)
        XCTAssertNil(later.readings)
    }

    func testWidgetContradictoryOngoingCacheNeverPublishesReadingsOrFutureEntries() throws {
        let invalid: [(Int?, Int?)] = [(0, 59), (nil, nil)]
        for (score, minutes) in invalid {
            let snapshot = WidgetSnapshot(updatedAt: now, timeZoneID: calendar.timeZone.identifier,
                                          recoveryScore: score, sleepMinutes: minutes, sleepOngoing: true, steps: 12)
            let data = try JSONEncoder().encode(snapshot)
            let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
            XCTAssertFalse(decoded.isValid)
            let entries = WidgetSnapshotDisplay.timeline(snapshot: decoded, at: now, calendar: calendar)
            XCTAssertEqual(entries, [WidgetSnapshotDisplay(date: now, calendar: calendar)])
            XCTAssertNil(entries.first?.readings)
        }
    }

    func testWidgetSameMinuteCacheChangesZoneClearsAndRestoresZeroSteps() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(file: directory.appendingPathComponent("summary.json"))
        var east = calendar
        east.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        let source = report(at: now, score: nil, minutes: nil, steps: 0)
        let original = WidgetSnapshot(source, calendar: calendar)
        let moved = WidgetSnapshot(source, calendar: east)
        XCTAssertTrue(try store.replace(with: original))
        XCTAssertTrue(try store.replace(with: moved))
        let cached = try store.load()
        XCTAssertNil(WidgetSnapshotDisplay(date: now, snapshot: cached, calendar: calendar).readings)
        XCTAssertEqual(WidgetSnapshotDisplay(date: now, snapshot: cached, calendar: east).readings?.steps, 0)
        let clear = WidgetSnapshot(.clear(for: .failed, at: now), calendar: east)
        XCTAssertTrue(try store.replace(with: clear))
        XCTAssertEqual(try store.load(), clear)
        XCTAssertTrue(try store.replace(with: moved))
        XCTAssertEqual(try store.load(), moved)
        XCTAssertFalse(try store.replace(with: moved))
    }

    func testWidgetRepublishingDoesNotExtendTheReportingDay() {
        let later = now.addingTimeInterval(86400)
        var source = report(at: later)
        source.readAt = now
        source.reportingDay = WatchReportingDay.key(at: now, timeZone: calendar.timeZone)
        let snapshot = WidgetSnapshot(source, calendar: calendar)
        XCTAssertEqual(snapshot.updatedAt, now)
        XCTAssertFalse(snapshot.hasReadings)
        XCTAssertFalse(snapshot.isCurrent(at: later, calendar: calendar))
        XCTAssertNil(WidgetSnapshotDisplay(date: later, snapshot: snapshot, calendar: calendar).readings)
    }

    func testWidgetRejectsTimeZoneChangeAndClockRollback() throws {
        var east = calendar
        east.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        for date in [now, now.addingTimeInterval(-13 * 3600)] {
            let snapshot = WidgetSnapshot(report(at: date), calendar: east)
            XCTAssertTrue(snapshot.isCurrent(at: date, calendar: east))
            XCTAssertFalse(snapshot.isCurrent(at: date, calendar: calendar))
            XCTAssertNil(WidgetSnapshotDisplay(date: date, snapshot: snapshot, calendar: calendar).readings)
            XCTAssertNil(WidgetSnapshotDisplay(date: date.addingTimeInterval(-1), snapshot: snapshot, calendar: east).readings)
        }
    }

    func testWidgetDayBoundaryUsesLocalMidnightOnShortAndLongDays() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            let start = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: month, day: day)))
            let snapshot = WidgetSnapshot(report(at: start), calendar: local)
            let entries = WidgetSnapshotDisplay.timeline(snapshot: snapshot, at: start, calendar: local)
            let boundary = try XCTUnwrap(entries.last)
            XCTAssertEqual(boundary.date.timeIntervalSince(start), Double(hours * 3600))
            XCTAssertEqual(local.component(.hour, from: boundary.date), 0)
            XCTAssertNil(boundary.readings)
        }
    }

    func testWidgetDurationFormattingAndInvalidValues() {
        for (minutes, text) in [(1, "1分钟"), (59, "59分钟"), (60, "1小时"), (61, "1时1分"), (599, "9时59分")] {
            XCTAssertEqual(WidgetSnapshot(report(at: now, minutes: minutes), calendar: calendar).sleepText, text)
        }
        for source in [report(at: now, score: -1), report(at: now, score: 101), report(at: now, minutes: -1), report(at: now, steps: -1)] {
            let snapshot = WidgetSnapshot(source, calendar: calendar)
            XCTAssertFalse(snapshot.isValid)
            XCTAssertNil(WidgetSnapshotDisplay(date: now, snapshot: snapshot, calendar: calendar).readings)
        }
    }

    func testWidgetReloadComparisonIncludesMinuteAndOngoingStatusButNotWatchExtras() {
        let original = WidgetSnapshot(report(at: now, score: nil), calendar: calendar)
        var source = report(at: now.addingTimeInterval(59), score: nil)
        source.sleepScore = 88
        XCTAssertTrue(WidgetSnapshot(source, calendar: calendar).matchesDisplay(of: original, calendar: calendar))
        source.sleepOngoing = true
        XCTAssertFalse(WidgetSnapshot(source, calendar: calendar).matchesDisplay(of: original, calendar: calendar))
        for offset in [-1.0, 60] {
            let changed = report(at: now.addingTimeInterval(offset), score: nil)
            XCTAssertFalse(WidgetSnapshot(changed, calendar: calendar).matchesDisplay(of: original, calendar: calendar))
        }
    }

    func testWidgetCacheReplacesWholeSnapshotAndRepairsCorruption() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(file: directory.appendingPathComponent("summary.json"))
        let full = WidgetSnapshot(report(at: now), calendar: calendar)
        let partial = WidgetSnapshot(report(at: now, score: nil, minutes: nil, steps: 0), calendar: calendar)
        let clear = WidgetSnapshot(.clear(for: .failed, at: now), calendar: calendar)
        XCTAssertNil(try store.load())
        XCTAssertTrue(try store.replace(with: full))
        XCTAssertFalse(try store.replace(with: full))
        XCTAssertTrue(try store.replace(with: partial))
        XCTAssertEqual(try store.load(), partial)
        XCTAssertTrue(try store.replace(with: clear))
        XCTAssertEqual(try store.load(), clear)
        try Data("{".utf8).write(to: store.file)
        XCTAssertNil(try store.load())
        XCTAssertTrue(try store.replace(with: full))
        XCTAssertEqual(try store.load(), full)
    }
}
