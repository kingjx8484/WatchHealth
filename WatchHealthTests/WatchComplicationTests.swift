import Foundation
import XCTest
@testable import WatchHealth

final class WatchComplicationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 43200)
    private let midnight = Date(timeIntervalSince1970: 86400)

    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0) ?? result.timeZone
        return result
    }

    private var full: WatchSnapshot {
        WatchSnapshot(recoveryScore: 100, state: .high, sleepMinutes: 420, steps: 0, updatedAt: now,
                      schemaVersion: 2, readAt: now.addingTimeInterval(-120), sleepScore: 93,
                      recoveryBuilding: true, stressScore: 0)
    }

    private func plan(_ packet: WatchSnapshot?, at date: Date) -> WatchComplicationTimeline {
        WatchComplicationTimeline(snapshot: packet, at: date, calendar: calendar)
    }

    func testDialAndInlineKeepAllDigitsAndZoneWithoutColor() {
        let cases = [(0, "红区"), (54, "红区"), (55, "黄区"), (69, "黄区"), (70, "绿区"), (100, "绿区")]
        for (score, zone) in cases {
            let packet = WatchSnapshot(recoveryScore: score, state: .high, sleepMinutes: nil, steps: nil, updatedAt: now)
            let entry = WatchSnapshotDisplay(date: now, snapshot: packet, calendar: calendar)
            XCTAssertEqual(entry.compactText, String(score))
            XCTAssertEqual(entry.dialLabel, "恢复·\(zone)")
            XCTAssertEqual(entry.inlineText, "恢复·\(zone) \(score)")
            XCTAssertEqual(entry.compactRectangularText, String(score))
            XCTAssertTrue(entry.complicationLabel.contains(zone))
        }
    }

    func testRectangleKeepsThreeNamedReadingsAndReportMinute() throws {
        let entry = try XCTUnwrap(plan(full, at: now).entries.first)
        XCTAssertEqual(entry.readings?.first, "睡眠 93 分")
        XCTAssertEqual(entry.readings?.second, "压力参考 0")
        XCTAssertEqual(entry.rectangularLabel, "恢复分 100，绿区 · 黄金恢复 · 建立中，睡眠 93 分 · 压力参考 0")
        XCTAssertEqual(entry.clockText, "11:58")
        XCTAssertEqual(entry.timeLabel, "报告截至 11:58")
        var fallback = full
        fallback.stressScore = nil
        fallback.sleepScore = nil
        XCTAssertEqual(plan(fallback, at: now).entries.first?.summary, "睡眠 7小时 · 今日状态：压力很高")
    }

    func testPartialReadingsStayInRectangleAndNeverBecomeRecovery() throws {
        let sleep = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: 420, steps: nil, updatedAt: now)
        let steps = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: 0, updatedAt: now)
        for (packet, text) in [(sleep, "睡眠 7小时"), (steps, "0 步")] {
            let entry = try XCTUnwrap(plan(packet, at: now).entries.first)
            XCTAssertEqual(entry.compactRectangularText, text)
            XCTAssertEqual(entry.rectangularLabel, "暂无恢复分，\(text)")
            XCTAssertEqual(entry.timeLabel, "更新于 12:00")
            XCTAssertEqual(entry.compactText, "暂无分")
            XCTAssertEqual(entry.inlineText, "暂无恢复分")
            XCTAssertEqual(entry.dialLabel, "恢复分")
            XCTAssertNil(entry.zone)
            XCTAssertNil(entry.relevanceInterval)
        }
    }

    func testExpiryClearsDialRectangleTimeAndSpokenDetailsTogether() throws {
        let timeline = plan(full, at: now)
        XCTAssertEqual(timeline.nextReload, midnight)
        let expired = try XCTUnwrap(timeline.entries.last)
        XCTAssertEqual(expired.date, midnight)
        XCTAssertEqual(expired.compactRectangularText, "已过期")
        XCTAssertEqual(expired.compactText, "已过期")
        XCTAssertEqual(expired.dialLabel, "请用手机刷新")
        XCTAssertEqual(expired.inlineText, "数据已过期")
        XCTAssertEqual(expired.rectangularLabel, "数据已过期。手表本地日期已变。请在手机上刷新“今日”。")
        XCTAssertNil(expired.readings)
        XCTAssertNil(expired.timeLabel)
        XCTAssertNil(expired.clockText)
        XCTAssertNil(expired.zone)
        XCTAssertNil(expired.relevanceInterval)
    }

    func testWaitingAndExpiredPlansDoNotRequestPeriodicReloads() {
        let waiting = plan(nil, at: now)
        XCTAssertEqual(waiting.entries.map(\.notice), [.waiting])
        XCTAssertNil(waiting.nextReload)
        XCTAssertNil(waiting.relevanceInterval)
        let expired = plan(full, at: midnight)
        XCTAssertEqual(expired.entries.map(\.notice), [.expired])
        XCTAssertNil(expired.nextReload)
        XCTAssertFalse(plan(full, at: midnight.addingTimeInterval(3600)).requiresReload(comparedTo: expired))
        let invalid = plan(full.published(at: now.addingTimeInterval(301)), at: now)
        XCTAssertEqual(invalid.entries, waiting.entries)
        XCTAssertNil(invalid.nextReload)
    }

    func testEmptyTodayGetsOneExpiryBoundaryWithoutStackRelevance() {
        let empty = WatchSnapshot.clear(at: now, reason: "failed")
        let timeline = plan(empty, at: now)
        XCTAssertEqual(timeline.entries.map(\.notice), [.empty, .expired])
        XCTAssertEqual(timeline.entries.first?.dialLabel, "手机读取失败")
        XCTAssertNil(timeline.relevanceInterval)
        XCTAssertEqual(timeline.nextReload, midnight)
        XCTAssertNil(plan(empty, at: midnight).nextReload)
    }

    func testReloadFollowsLocalCalendarOnBothDaylightSavingTransitions() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day, hours) in [(3, 10, 23), (11, 3, 25)] {
            let start = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day)))
            let end = start.addingTimeInterval(TimeInterval(hours * 3600))
            let before = start.addingTimeInterval(-300)
            let packet = WatchSnapshot(recoveryScore: 0, state: nil, sleepMinutes: nil, steps: nil, updatedAt: start)
            let timeline = WatchComplicationTimeline(snapshot: packet, at: before, calendar: local)
            XCTAssertEqual(timeline.entries.map(\.date), [before, start, end])
            XCTAssertEqual(timeline.entries.map(\.score), [nil, 0, nil])
            XCTAssertEqual(timeline.nextReload, end)
            XCTAssertNil(timeline.entries.first?.relevanceInterval)
            XCTAssertEqual(timeline.relevanceInterval?.start, start)
        }
    }

    func testFutureWaterAddsOnlyWatchStatusBoundariesAcrossShortAndLongDays() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day, hours) in [(3, 10, 23), (11, 3, 25)] {
            let start = try XCTUnwrap(local.date(from: DateComponents(year: 2024, month: month, day: day)))
            let before = start.addingTimeInterval(-300)
            let end = start.addingTimeInterval(TimeInterval(hours * 3600))
            let health = WatchSnapshot.clear(at: before, reason: "pending")
            let water = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: start)
            let dates = WatchSnapshotDisplay.statusDates(snapshot: health, water: water, at: before, calendar: local)
            XCTAssertEqual(dates, [before, start, end])
            let dial = WatchComplicationTimeline(snapshot: health, at: before, calendar: local)
            XCTAssertEqual(dial.entries.map(\.date), [before, start])
            XCTAssertEqual(dial.nextReload, start)
            XCTAssertEqual(WatchSnapshotDisplay.statusDates(snapshot: health, water: water, at: end, calendar: local), [end])
        }
    }

    func testStackWindowUsesReportMinuteNotRepeatedPublicationOrGenerationTime() throws {
        let initial = try XCTUnwrap(plan(full, at: now).relevanceInterval)
        XCTAssertEqual(initial.start, now.addingTimeInterval(-120))
        XCTAssertEqual(initial.duration, 3600)
        let later = now.addingTimeInterval(1800)
        let republished = full.published(at: later)
        XCTAssertEqual(plan(republished, at: later).relevanceInterval, initial)
        let ended = plan(republished, at: initial.end)
        XCTAssertNil(ended.relevanceInterval)
        XCTAssertEqual(ended.entries.first?.score, 100)
        XCTAssertEqual(ended.nextReload, midnight)
    }

    func testRelevanceEndsAtReportMinuteWithoutExpiringOrReloadingTheScore() throws {
        var packet = full.published(at: now.addingTimeInterval(90))
        packet.readAt = now.addingTimeInterval(59.875)
        let cutoff = now.addingTimeInterval(3600)
        let before = plan(packet, at: cutoff.addingTimeInterval(-0.125))
        let ended = plan(packet, at: cutoff)
        XCTAssertEqual(before.relevanceInterval, DateInterval(start: now, end: cutoff))
        XCTAssertEqual(before.entries.first?.relevanceDuration, 0.125)
        XCTAssertNil(ended.relevanceInterval)
        XCTAssertEqual(ended.entries.first?.timeLabel, "报告截至 12:00")
        XCTAssertEqual(ended.entries.first?.score, 100)
        XCTAssertFalse(ended.requiresReload(comparedTo: before))
        XCTAssertEqual(ended.nextReload, midnight)
    }

    func testStackWindowIncludesZeroButStopsAtLocalMidnight() throws {
        let late = midnight.addingTimeInterval(-35)
        let packet = WatchSnapshot(recoveryScore: 0, state: nil, sleepMinutes: nil, steps: nil, updatedAt: late)
        let interval = try XCTUnwrap(plan(packet, at: late).relevanceInterval)
        XCTAssertEqual(interval.start, midnight.addingTimeInterval(-60))
        XCTAssertEqual(interval.end, midnight)
        XCTAssertEqual(plan(packet, at: late).entries.first?.relevanceDuration, 35)
        XCTAssertNil(plan(packet, at: midnight).relevanceInterval)
        var oldReport = full.published(at: midnight)
        oldReport.readAt = late
        XCTAssertNil(plan(oldReport, at: midnight).relevanceInterval)
    }

    func testToleratedClockLeadDoesNotStartEntryRelevanceEarly() throws {
        let ahead = now.addingTimeInterval(300)
        let packet = WatchSnapshot(recoveryScore: 80, state: nil, sleepMinutes: nil, steps: nil, updatedAt: ahead)
        let accepted = try XCTUnwrap(WatchSnapshot.decode(packet.encoded(), at: now))
        let early = plan(accepted, at: now)
        XCTAssertEqual(early.entries.first?.score, 80)
        XCTAssertNil(early.entries.first?.relevanceDuration)
        XCTAssertEqual(early.relevanceInterval?.start, ahead)
        XCTAssertEqual(plan(accepted, at: ahead).entries.first?.relevanceDuration, 3600)
        XCTAssertNil(plan(accepted, at: ahead.addingTimeInterval(3600)).entries.first?.relevanceDuration)
    }

    func testNewerSameMinutePacketAdvancesOrderingWithoutReloading() throws {
        let first = WatchSnapshot(recoveryScore: 70, state: nil, sleepMinutes: nil, steps: nil, updatedAt: now)
        let later = now.addingTimeInterval(59)
        let data = try first.published(at: later).encoded()
        let accepted = try XCTUnwrap(WatchSnapshot.decode(data, newerThan: first, at: later))
        XCTAssertEqual(accepted.updatedAt, later)
        XCTAssertNil(WatchSnapshot.decode(data, newerThan: accepted, at: later))
        let previous = plan(first, at: now)
        let next = plan(accepted, at: later)
        XCTAssertFalse(next.requiresReload(comparedTo: previous))
        XCTAssertEqual(next.relevanceInterval, previous.relevanceInterval)
        let clear = WatchSnapshot.clear(at: now.addingTimeInterval(60))
        XCTAssertTrue(plan(clear, at: clear.updatedAt).requiresReload(comparedTo: next))
    }

    func testReloadTracksDisplayedMinuteAndItsSourceNotHiddenTimestamps() {
        let previous = plan(full, at: now)
        let later = now.addingTimeInterval(90)
        var changed = full.published(at: later)
        changed.readAt = now.addingTimeInterval(-61)
        XCTAssertFalse(plan(changed, at: later).requiresReload(comparedTo: previous))
        changed.readAt = now.addingTimeInterval(-60)
        XCTAssertTrue(plan(changed, at: later).requiresReload(comparedTo: previous))
        changed.readAt = later
        let report = plan(changed, at: later)
        changed.readAt = nil
        let publication = plan(changed, at: later)
        XCTAssertEqual(report.entries.first?.clockText, publication.entries.first?.clockText)
        XCTAssertTrue(publication.requiresReload(comparedTo: report))
        let nextMinute = now.addingTimeInterval(120)
        XCTAssertTrue(plan(changed.published(at: nextMinute), at: nextMinute).requiresReload(comparedTo: publication))
    }

    func testReloadTracksSecondaryReadingsAndVoiceOverButNotHiddenFields() {
        let original = plan(full, at: now)
        var changed = full
        changed.dailyHRV = 42
        XCTAssertFalse(plan(changed, at: now).requiresReload(comparedTo: original))
        changed.sleepScore = 94
        XCTAssertTrue(plan(changed, at: now).requiresReload(comparedTo: original))
        changed = full
        changed.stressScore = nil
        XCTAssertTrue(plan(changed, at: now).requiresReload(comparedTo: original))
        changed = full
        changed.recoveryBuilding = false
        XCTAssertTrue(plan(changed, at: now).requiresReload(comparedTo: original))
        let pending = plan(.clear(at: now, reason: "pending"), at: now)
        XCTAssertTrue(plan(.clear(at: now, reason: "failed"), at: now).requiresReload(comparedTo: pending))
    }

    func testPartialHRVReloadUsesVisiblePrecisionAndYieldsToZeroSteps() {
        var onlyHRV = WatchSnapshot.clear(at: now)
        onlyHRV.dailyHRV = 40.21
        let original = plan(onlyHRV, at: now)
        XCTAssertEqual(original.entries.first?.summary, "心率变异性日均 40.2 毫秒")
        let later = now.addingTimeInterval(1)
        var changed = onlyHRV.published(at: later)
        changed.dailyHRV = 40.24
        XCTAssertFalse(plan(changed, at: later).requiresReload(comparedTo: original))
        changed.dailyHRV = 40.26
        let rounded = plan(changed, at: later)
        XCTAssertEqual(rounded.entries.first?.summary, "心率变异性日均 40.3 毫秒")
        XCTAssertTrue(rounded.requiresReload(comparedTo: original))
        var steps = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: 0,
                                  updatedAt: later, schemaVersion: 2, dailyHRV: 40.26)
        let visibleSteps = plan(steps, at: later)
        XCTAssertEqual(visibleSteps.entries.first?.compactRectangularText, "0 步")
        XCTAssertTrue(visibleSteps.requiresReload(comparedTo: rounded))
        steps.dailyHRV = 70
        XCTAssertFalse(plan(steps, at: later).requiresReload(comparedTo: visibleSteps))
    }

    func testTimeZoneChangeCanExpireTheSamePacketAndMoveStatusBoundary() throws {
        var east = calendar
        east.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let later = now.addingTimeInterval(5 * 3600)
        let local = plan(full, at: later)
        let shifted = WatchComplicationTimeline(snapshot: full, at: later, calendar: east)
        XCTAssertEqual(local.entries.first?.score, 100)
        XCTAssertEqual(shifted.entries.first?.notice, .expired)
        XCTAssertTrue(shifted.requiresReload(comparedTo: local))
        XCTAssertEqual(WatchSnapshotDisplay.statusDates(snapshot: full, at: now, calendar: east),
                       [now, midnight.addingTimeInterval(-8 * 3600)])
        XCTAssertEqual(WatchSnapshotDisplay.statusDates(snapshot: full, at: later, calendar: east), [later])
    }

    func testWaitingPlansCompareFutureValuesAndClearingBeforeMidnight() {
        let before = midnight.addingTimeInterval(-60)
        let first = WatchSnapshot(recoveryScore: 70, state: nil, sleepMinutes: nil, steps: nil, updatedAt: midnight)
        let later = midnight.addingTimeInterval(1)
        let changed = WatchSnapshot(recoveryScore: 71, state: nil, sleepMinutes: nil, steps: nil, updatedAt: later)
        let original = plan(first, at: before)
        let next = plan(changed, at: before)
        XCTAssertEqual(original.entries.first, next.entries.first)
        XCTAssertEqual(next.entries.map(\.notice), [.waiting, nil, .expired])
        XCTAssertTrue(next.requiresReload(comparedTo: original))
        XCTAssertTrue(plan(.clear(at: later), at: before).requiresReload(comparedTo: original))
        XCTAssertFalse(plan(first.published(at: later), at: before).requiresReload(comparedTo: original))
        XCTAssertTrue(original.requiresReload(comparedTo: plan(nil, at: before)))
    }

    func testWaitingReloadComparesFutureEmptyGuidanceNotUnknownReasonCodes() throws {
        let before = midnight.addingTimeInterval(-30)
        let generic = plan(.clear(at: midnight, reason: "other"), at: before)
        let unknown = plan(.clear(at: midnight.addingTimeInterval(1), reason: "new"), at: before)
        let failed = plan(.clear(at: midnight.addingTimeInterval(2), reason: "failed"), at: before)
        XCTAssertFalse(unknown.requiresReload(comparedTo: generic))
        XCTAssertEqual(unknown.entries.first, failed.entries.first)
        XCTAssertEqual(unknown.entries.last, failed.entries.last)
        XCTAssertTrue(failed.requiresReload(comparedTo: unknown))
        let future = try XCTUnwrap(failed.entries.first { $0.date == midnight })
        XCTAssertEqual(future.dialLabel, "手机读取失败")
        XCTAssertNil(future.timeLabel)
        XCTAssertNil(failed.relevanceInterval)
    }

    func testSameEmptyTextWithChangedFutureBoundaryRequiresReload() throws {
        var shifted = calendar
        shifted.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let empty = WatchSnapshot.empty(at: now)
        let original = plan(empty, at: now)
        let moved = WatchComplicationTimeline(snapshot: empty, at: now, calendar: shifted)
        XCTAssertEqual(moved.entries.map(\.rectangularLabel), original.entries.map(\.rectangularLabel))
        XCTAssertEqual(moved.nextReload, midnight.addingTimeInterval(-8 * 3600))
        XCTAssertTrue(moved.requiresReload(comparedTo: original))
    }
}
