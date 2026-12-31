import Foundation
import HealthKit
import SwiftUI
import XCTest
@testable import WatchHealth

final class WatchGlanceTests: XCTestCase {
    private struct OldPacket: Decodable {
        let recoveryScore: Int?
        let state: DailyState?
        let sleepMinutes: Int?
        let steps: Int?
        let updatedAt: Date
    }

    private struct PreviousV2Packet: Decodable {
        let schemaVersion: Int
        let updatedAt: Date
        let readAt: Date?
        let recoveryScore: Int?
        let state: DailyState?
        let sleepMinutes: Int?
        let steps: Int?
        let sleepScore: Int?
        let sleepOngoing: Bool?
        let recoveryBuilding: Bool?
        let stressScore: Int?
        let dailyHRV: Double?
        let activity: WatchActivity?
        let reportingDay: String?
        let emptyReason: String?

        var hasReadings: Bool {
            recoveryScore != nil || state != nil || sleepMinutes != nil || steps != nil
                || sleepScore != nil || stressScore != nil || dailyHRV != nil || activity != nil
        }
    }

    private let now = Date(timeIntervalSince1970: 43200)
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0) ?? result.timeZone
        return result
    }

    private func readings(_ dashboard: Dashboard) -> TodayReadings {
        var values = TodayReadings()
        values.prepare(for: DashboardDay(at: now, calendar: calendar), access: .requested)
        values.dashboard = dashboard
        for identifier in [HKQuantityTypeIdentifier.stepCount, .restingHeartRate] {
            values.snapshots[identifier.rawValue] = MetricSnapshot(latest: .empty, today: .empty)
        }
        return values
    }

    private var full: WatchSnapshot {
        WatchSnapshot(recoveryScore: 85, state: .high, sleepMinutes: 420, steps: 0, updatedAt: now,
                      schemaVersion: 2, readAt: now.addingTimeInterval(-300), sleepScore: 92,
                      recoveryBuilding: true, stressScore: 0, dailyHRV: 40)
    }

    func testThreeZonesKeepFourLevelsEvenWhenStateDisagrees() {
        let cases: [(Int, RecoveryLevel, RecoveryLevel.Zone)] = [
            (0, .low, .red), (54, .low, .red), (55, .fair, .yellow), (69, .fair, .yellow),
            (70, .good, .green), (84, .good, .green), (85, .golden, .green), (100, .golden, .green)
        ]
        for (score, level, zone) in cases {
            for state in [DailyState.great, .steady, .elevated, .high] {
                let packet = WatchSnapshot(recoveryScore: score, state: state, sleepMinutes: nil, steps: nil, updatedAt: now)
                XCTAssertEqual(packet.level, level)
                XCTAssertEqual(packet.recoveryText, "\(zone.rawValue) · \(level.rawValue)")
                XCTAssertEqual(WatchSnapshotDisplay(date: now, snapshot: packet).zone, zone)
            }
        }
        XCTAssertNil(WatchSnapshot.clear(at: now).level)
        XCTAssertEqual(WatchSnapshot.clear(at: now).recoveryText, "暂无恢复分")
    }

    func testRoundedPhoneRecoveryCrossesEachLevelBeforeSleepMinutesChange() throws {
        let cases: [(TimeInterval, Int, Int, String)] = [
            (15695, 261, 54, "红区 · 恢复不足"), (15696, 261, 55, "黄区 · 恢复一般"),
            (20015, 333, 69, "黄区 · 恢复一般"), (20016, 333, 70, "绿区 · 恢复良好"),
            (24335, 405, 84, "绿区 · 恢复良好"), (24336, 405, 85, "绿区 · 黄金恢复")
        ]
        for (seconds, minutes, score, label) in cases {
            let report = RecoveryReport(newestFirst: [NightReading(seconds: seconds)])
            let values = readings(Dashboard(recovery: report))
            let sent = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar))
            let watch = try XCTUnwrap(WatchSnapshot.decode(sent.encoded(), at: now))
            XCTAssertEqual(report.level?.zoneLabel, label)
            XCTAssertEqual(watch.sleepMinutes, minutes)
            XCTAssertEqual(watch.recoveryScore, score)
            XCTAssertEqual(watch.recoveryText, label + " · 建立中")
            let entry = WatchSnapshotDisplay(date: now, snapshot: watch, calendar: calendar)
            XCTAssertEqual(entry.complicationLabel, "恢复分 \(score)，\(label) · 建立中")
        }
    }

    func testAllRecoveryScoresUseTheExpectedDisplayColorRegardlessOfStress() {
        let bands: [(ClosedRange<Int>, Color)] = [(0...54, .red), (55...69, .yellow), (70...100, .green)]
        for (range, color) in bands {
            for score in range {
                let packet = WatchSnapshot(recoveryScore: score, state: .high, sleepMinutes: nil, steps: nil,
                                           updatedAt: now, schemaVersion: 2, stressScore: 100 - score)
                let display = WatchSnapshotDisplay(date: now, snapshot: packet, calendar: calendar)
                XCTAssertEqual(packet.level?.zone.color, color, "恢复分 \(score)")
                XCTAssertEqual(display.zone?.color, color, "恢复分 \(score)")
            }
        }
    }

    func testZeroStressReplacementDropsOrphanedBuildingAndEmptyHints() throws {
        let later = now.addingTimeInterval(1)
        let wire = #"{"schemaVersion":2,"updatedAt":\#(later.timeIntervalSinceReferenceDate),"recoveryScore":null,"recoveryBuilding":true,"stressScore":0,"emptyReason":"failed"}"#
        let next = try XCTUnwrap(WatchSnapshot.decode(Data(wire.utf8), newerThan: full, at: later))
        XCTAssertNil(next.recoveryBuilding)
        XCTAssertNil(next.emptyReason)
        let display = WatchSnapshotDisplay(date: later, snapshot: next, calendar: calendar)
        XCTAssertNil(display.notice)
        XCTAssertNil(display.zone)
        XCTAssertNil(display.recoveryText)
        XCTAssertEqual(display.rectangularLabel, "暂无恢复分，压力参考 0")
    }

    func testExplicitV1AndMissingVersionGiveDurationAndStateFallbacks() throws {
        let date = Date(timeIntervalSinceReferenceDate: 123.5)
        for prefix in ["", "\"schemaVersion\":1,"] {
            let json = "{\(prefix)\"updatedAt\":123.5,\"sleepMinutes\":45,\"steps\":12,\"state\":\"压力很高\",\"recoveryScore\":0}"
            let packet = try XCTUnwrap(WatchSnapshot.decode(Data(json.utf8), at: date))
            XCTAssertEqual(packet.updatedAt, date)
            XCTAssertEqual(packet.sleepGlance, "45分钟")
            XCTAssertEqual(packet.thirdTitle, "今日状态")
            XCTAssertEqual(packet.thirdGlance, "压力很高")
            XCTAssertEqual(packet.timeTitle, "更新于")
            XCTAssertNil(packet.recoveryBuilding)
            XCTAssertEqual(packet.level, .low)
        }
    }

    func testNewPacketKeysAndLegacyDecoderIncludingClear() throws {
        let data = try full.encoded()
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["recoveryScore", "state", "sleepMinutes", "steps", "updatedAt", "schemaVersion",
                                              "readAt", "sleepScore", "recoveryBuilding", "stressScore", "dailyHRV"]))
        XCTAssertEqual(fields["schemaVersion"] as? Int, 2)
        let old = try JSONDecoder().decode(OldPacket.self, from: data)
        XCTAssertEqual(old.recoveryScore, 85)
        XCTAssertEqual(old.state, .high)
        XCTAssertEqual(old.steps, 0)
        XCTAssertEqual(old.sleepMinutes, 420)
        XCTAssertEqual(old.updatedAt, now)
        let clear = try WatchSnapshot.clear(at: now, reason: "failed").encoded()
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: clear) as? [String: Any])
        XCTAssertEqual(Set(keys.keys), Set(["updatedAt", "schemaVersion", "emptyReason"]))
        let cleared = try JSONDecoder().decode(OldPacket.self, from: clear)
        XCTAssertNil(cleared.recoveryScore)
        XCTAssertNil(cleared.state)
        XCTAssertNil(cleared.sleepMinutes)
        XCTAssertNil(cleared.steps)
    }

    func testOngoingPhonePacketKeepsActivityAndStressThroughCacheUntilClear() throws {
        let points = [30.0, 40, 50, 40].enumerated().map { index, value in
            MetricTrend.Point(day: now.addingTimeInterval(Double(index - 3) * 86400), value: value,
                              minimum: nil, maximum: nil, series: 0)
        }
        let report = RecoveryReport(newestFirst: [NightReading(seconds: 59, isOngoing: true)])
        let activity = ActivityReadings(calories: 125, minutes: 0, hours: 6, calorieGoal: 500, minuteGoal: 30, hourGoal: 12)
        let dashboard = Dashboard(recovery: report, activity: activity, readAt: now.addingTimeInterval(-60),
                                  stress: DailyStress(points: points, at: now, calendar: calendar))
        let packet = try XCTUnwrap(WatchSnapshot(readings: readings(dashboard), access: .requested, at: now, calendar: calendar))
        let data = try packet.encoded()
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["updatedAt", "schemaVersion", "readAt", "sleepMinutes", "sleepOngoing",
                                              "stressScore", "dailyHRV", "activity"]))
        let legacy = try JSONDecoder().decode(OldPacket.self, from: data)
        XCTAssertEqual(legacy.sleepMinutes, 0)
        XCTAssertNil(legacy.recoveryScore)
        XCTAssertNil(legacy.state)
        let cache = WatchSnapshotCache(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: cache.file) }
        XCTAssertEqual(try cache.update(data, current: nil, at: now, legacy: nil)?.snapshot, packet)
        let stored = try XCTUnwrap(cache.load(at: now, legacy: nil))
        XCTAssertEqual(stored.sleepText, "不足1分钟")
        XCTAssertEqual(stored.activity?.ringText, "活动 25%，锻炼 0%，站立 50%")
        XCTAssertEqual(stored.dailyHRV, 40)
        let entry = WatchSnapshotDisplay(date: now, snapshot: stored, calendar: calendar)
        XCTAssertEqual(entry.summary, "睡眠 记录中 · 压力参考 50")
        XCTAssertEqual(entry.timeLabel, "报告截至 11:59")
        XCTAssertNil(entry.zone)
        let later = now.addingTimeInterval(1)
        let clear = WatchSnapshot.clear(at: later, reason: "failed")
        XCTAssertEqual(try cache.update(clear.encoded(), current: stored, at: later, legacy: nil)?.snapshot, clear)
        let cleared = try XCTUnwrap(cache.load(at: later, legacy: data))
        XCTAssertEqual(cleared, clear)
        let expired = WatchSnapshotDisplay(date: later.addingTimeInterval(86400), snapshot: cleared, calendar: calendar)
        XCTAssertEqual(expired.notice, .expired)
        XCTAssertNil(expired.timeLabel)
        XCTAssertNil(expired.summary)
        XCTAssertFalse(expired.rectangularLabel.contains("失败"))
    }

    func testNewZeroScoresRemainVisibleAndDoNotInventLegacyReadings() throws {
        for sleepOnly in [true, false] {
            var packet = WatchSnapshot.clear(at: now)
            if sleepOnly { packet.sleepScore = 0 } else { packet.stressScore = 0 }
            let data = try packet.encoded()
            let decoded = try XCTUnwrap(WatchSnapshot.decode(data, at: now))
            XCTAssertTrue(decoded.isVisible(at: now))
            XCTAssertEqual(decoded.accessoryReadings?.summary, sleepOnly ? "睡眠 0 分" : "压力参考 0")
            XCTAssertNil(WatchSnapshotDisplay(date: now, snapshot: decoded).zone)
            let old = try JSONDecoder().decode(OldPacket.self, from: data)
            XCTAssertNil(old.recoveryScore)
            XCTAssertNil(old.state)
        }
        var metadata = WatchSnapshot.clear(at: now)
        metadata.sleepOngoing = true
        metadata.recoveryBuilding = true
        metadata.readAt = now
        XCTAssertFalse(metadata.isVisible(at: now))
    }

    func testBadPacketCannotReplaceGoodCache() throws {
        let stamp = now.addingTimeInterval(1).timeIntervalSinceReferenceDate
        for field in ["\"schemaVersion\":3", "\"schemaVersion\":0", "\"schemaVersion\":2,\"sleepScore\":101",
                      "\"schemaVersion\":2,\"stressScore\":-1", "\"schemaVersion\":2,\"stressScore\":\"50\"",
                      "\"schemaVersion\":2,\"sleepOngoing\":true,\"sleepScore\":88", "\"schemaVersion\":2,\"dailyHRV\":0",
                      "\"schemaVersion\":2,\"sleepOngoing\":true,\"recoveryScore\":0",
                      "\"schemaVersion\":2,\"sleepOngoing\":true,\"state\":\"状态平稳\""] {
            let data = Data("{\"updatedAt\":\(stamp),\(field)}".utf8)
            XCTAssertNil(WatchSnapshot.decode(data, newerThan: full, at: now), field)
        }
        let valid = Data("{\"updatedAt\":\(stamp),\"schemaVersion\":2,\"stressScore\":null,\"extra\":12}".utf8)
        XCTAssertEqual(WatchSnapshot.decode(valid, newerThan: full, at: now), .clear(at: now.addingTimeInterval(1)))
    }

    func testThreeScoresPrivacyAndReplacementOnOlderProtocol() throws {
        let packet = try XCTUnwrap(WatchSnapshot.decode(full.encoded(), at: now))
        XCTAssertEqual(packet, full)
        XCTAssertEqual(packet.sleepGlance, "92 分")
        XCTAssertEqual(packet.thirdTitle, "压力参考")
        XCTAssertEqual(packet.thirdGlance, "0 分")
        XCTAssertEqual(packet.timeTitle, "报告截至")
        let display = WatchSnapshotDisplay(date: now, snapshot: packet)
        XCTAssertEqual(display.readAt, now.addingTimeInterval(-300))
        XCTAssertEqual(display.rectangularLabel, "恢复分 85，绿区 · 黄金恢复 · 建立中，睡眠 92 分 · 压力参考 0")
        let later = now.addingTimeInterval(2)
        let old = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: 0, updatedAt: later)
        let next = try XCTUnwrap(WatchSnapshot.decode(old.encoded(), newerThan: packet, at: later))
        XCTAssertEqual(next.accessoryReadings?.summary, "0 步")
        XCTAssertEqual(next.partialReading, "0 步")
        XCTAssertNil(packet.partialReading)
        XCTAssertNil(next.stressScore)
        let expired = WatchSnapshotDisplay(date: now.addingTimeInterval(86400), snapshot: packet)
        XCTAssertNil(expired.summary)
        XCTAssertNil(expired.readAt)
        XCTAssertNil(expired.zone)
        XCTAssertFalse(expired.rectangularLabel.contains("85"))
        XCTAssertTrue(expired.hint?.contains("可能已过期") == true)
    }

    func testEmptyHintsDistinguishKnownFailuresWithoutGuessingDenial() {
        let cases: [(HealthAccess, String, String)] = [
            (.needsRequest, "读取权限", "请检查读取权限"), (.failed, "稍后", "手机读取失败"),
            (.unavailable, "无法读取", "健康数据不可用")
        ]
        for (access, hint, compact) in cases {
            let packet = WatchSnapshot.clear(for: access, at: now)
            let display = WatchSnapshotDisplay(date: now, snapshot: packet)
            XCTAssertEqual(display.notice, .empty)
            XCTAssertTrue(display.complicationLabel.contains(hint))
            XCTAssertEqual(display.compactHint, compact)
            XCTAssertNil(display.updatedAt)
        }
        let unknown = WatchSnapshotDisplay(date: now, snapshot: .clear(at: now, reason: "future"))
        XCTAssertEqual(unknown.hint, WatchSnapshotDisplay.Notice.empty.hint)
        XCTAssertEqual(unknown.compactHint, "请检查健康记录")
        XCTAssertNil(WatchSnapshotDisplay(date: now, snapshot: full).compactHint)
        XCTAssertTrue(WatchSnapshotDisplay(date: now).hint?.contains("配对手机") == true)
    }

    func testPublicationRebuildAndObserverComparisonIncludeNewReadings() {
        let later = now.addingTimeInterval(1)
        var duplicate = full.published(at: later)
        duplicate.readAt = now
        XCTAssertEqual(WatchPublication(duplicate, after: full, observer: true, at: later, calendar: calendar), .skip)
        let changes: [(inout WatchSnapshot) -> Void] = [
            { $0.sleepScore = nil }, { $0.stressScore = 85 }, { $0.recoveryBuilding = nil }, { $0.dailyHRV = nil },
            { $0.activity = WatchActivity(move: 0.5, exercise: nil, stand: nil, moveValue: 200, usesMoveTime: false, hasReference: false) }
        ]
        for change in changes {
            var packet = full
            change(&packet)
            XCTAssertEqual(WatchPublication(packet, after: full, observer: true, at: later, calendar: calendar),
                           .send(packet.published(at: later)))
        }
        let empty = WatchSnapshot.clear(at: later)
        XCTAssertEqual(WatchPublication(empty, after: .empty(at: now), observer: true, at: later), .send(empty))
        XCTAssertEqual(WatchPublication(empty, after: .clear(at: now, reason: "failed"), observer: true, at: later), .send(empty))
    }

    func testRepublishedSleepGoalCannotMoveReportAcrossLocalMidnight() throws {
        var east = calendar
        east.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let read = try XCTUnwrap(east.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 7, minute: 30)))
        let sent = read.addingTimeInterval(7200)
        let start = try XCTUnwrap(east.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 20)))
        let night = SleepSummary(segments: [.init(stage: .asleepCore, start: start, end: start.addingTimeInterval(21600))],
                                 within: DateInterval(start: start.addingTimeInterval(-3600), end: read))
        let report = RecoveryReport(newestFirst: [NightReading(seconds: 21600)], sleepSummaries: [night])
        var values = TodayReadings()
        values.prepare(for: DashboardDay(at: read, calendar: east), access: .requested)
        values.dashboard = Dashboard(recovery: report, readAt: read)
        for identifier in [HKQuantityTypeIdentifier.stepCount, .restingHeartRate] {
            values.snapshots[identifier.rawValue] = MetricSnapshot(latest: .empty, today: .empty)
        }
        var goals = DailyGoals()
        goals[.sleep] = 360
        let first = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: read, calendar: east, goals: goals))
        goals[.sleep] = 480
        let updated = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: sent, calendar: east, goals: goals))
        XCTAssertEqual(first.sleepScore, 80)
        XCTAssertEqual(updated.sleepScore, 68)
        XCTAssertEqual(first.sleepDebtMinutes, 0)
        XCTAssertEqual(first.suggestedSleepMinutes, 360)
        XCTAssertEqual(updated.sleepDebtMinutes, 120)
        XCTAssertEqual(updated.suggestedSleepMinutes, 540)
        XCTAssertEqual(updated.suggestionCapped, true)
        XCTAssertEqual(WatchPublication(updated, after: first, observer: true, at: sent, calendar: east), .send(updated))
        let saved = try XCTUnwrap(WatchSnapshot.decode(try updated.encoded(), at: sent))
        XCTAssertEqual(saved.reportingDay, "2026-12-30")
        XCTAssertTrue(saved.isVisible(at: sent, calendar: east))
        XCTAssertFalse(saved.isVisible(at: sent, calendar: calendar))
        let plan = WatchComplicationTimeline(snapshot: saved, at: sent, calendar: calendar)
        let entry = try XCTUnwrap(plan.entries.first)
        XCTAssertNil(entry.score)
        XCTAssertNil(entry.summary)
        XCTAssertNil(entry.timeLabel)
        XCTAssertFalse(entry.rectangularLabel.contains("68"))
        XCTAssertFalse(entry.rectangularLabel.contains("待补"))
        XCTAssertNil(plan.nextReload)
        XCTAssertNil(plan.relevanceInterval)
    }

    func testConfirmedSleepGoalUsesSameNightAsPhoneWithoutMovingReadTime() throws {
        let start = now.addingTimeInterval(-10 * 3600)
        let night = SleepSummary(segments: [.init(stage: .asleepCore, start: start, end: start.addingTimeInterval(6 * 3600))],
                                 within: DateInterval(start: start.addingTimeInterval(-3600), end: now))
        let report = RecoveryReport(newestFirst: [NightReading(seconds: 21600)], sleepSummaries: [night])
        let readAt = now.addingTimeInterval(-300)
        let values = readings(Dashboard(recovery: report, readAt: readAt))
        var scores: [Int] = []
        for minutes in [360, 480] {
            var goals = DailyGoals()
            goals[.sleep] = minutes
            let packet = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar, goals: goals))
            XCTAssertEqual(packet.sleepScore, SleepData(summaries: [night]).score(goal: goals.sleep, calendar: calendar)?.total)
            XCTAssertEqual(packet.sleepMinutes, 360)
            XCTAssertEqual(packet.recoveryBuilding, true)
            XCTAssertEqual(packet.readAt, readAt)
            scores.append(try XCTUnwrap(packet.sleepScore))
        }
        XCTAssertEqual(scores, [80, 68])
        let waiting = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar,
                                                  pending: [HKQuantityTypeIdentifier.heartRate.rawValue]))
        XCTAssertNil(waiting.recoveryBuilding)
    }

    private var previousNight: SleepSummary {
        SleepSummary(segments: [.init(stage: .asleepCore, start: now.addingTimeInterval(-108000),
                                      end: now.addingTimeInterval(-86400))],
                     within: DateInterval(start: now.addingTimeInterval(-110000), end: now.addingTimeInterval(-82800)))
    }

    private func debtReport(_ seconds: [TimeInterval?]) -> RecoveryReport {
        let windows = SleepSummary.windows(at: now, count: seconds.count, calendar: calendar)
        let nights = zip(windows, seconds).map { window, duration -> SleepSummary in
            guard let duration else { return SleepSummary(segments: [], within: window) }
            let end = window.end.addingTimeInterval(-3600)
            let segment = SleepSummary.Segment(stage: .asleepCore, start: end.addingTimeInterval(-duration), end: end)
            return SleepSummary(segments: [segment], within: window, asOf: now)
        }
        return Dashboard.aggregateRecovery(sleep: .value(nights)).0
    }

    private func debtPacket(_ seconds: [TimeInterval?], goal: Int = 420) throws -> WatchSnapshot {
        let values = readings(Dashboard(recovery: debtReport(seconds), readAt: now))
        var goals = DailyGoals()
        goals[.sleep] = goal
        let packet = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar, goals: goals))
        return try XCTUnwrap(WatchSnapshot.decode(packet.encoded(), at: now))
    }

    func testWatchDebtExtensionPreservesV1AndPreviousV2WireFormatsBothWays() throws {
        let packet = try debtPacket([32341], goal: 540)
        let bytes = try packet.encoded()
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["updatedAt", "schemaVersion", "reportingDay", "readAt", "recoveryScore",
                                              "recoveryBuilding", "sleepMinutes", "sleepScore", "sleepDebtMinutes",
                                              "sleepDebtNights", "suggestedSleepMinutes", "debtUnderMinute", "suggestionCapped",
                                              "nightHRVBand", "nightPulseBand"]))
        XCTAssertEqual(packet.nightHRVBand, .unavailable)
        XCTAssertEqual(packet.nightPulseBand, .unavailable)
        let original = try JSONDecoder().decode(OldPacket.self, from: bytes)
        XCTAssertEqual(original.sleepMinutes, 539)
        XCTAssertEqual(original.recoveryScore, packet.recoveryScore)
        XCTAssertEqual(original.updatedAt, now)
        let previous = try JSONDecoder().decode(PreviousV2Packet.self, from: bytes)
        XCTAssertEqual(previous.schemaVersion, 2)
        XCTAssertEqual(previous.sleepScore, packet.sleepScore)
        XCTAssertEqual(previous.readAt, now)
        XCTAssertEqual(previous.reportingDay, "1970-1-1")
        for suffix in ["", ",\"schemaVersion\":1", ",\"schemaVersion\":2,\"sleepScore\":0"] {
            let fixture = Data("{\"updatedAt\":123.5,\"sleepMinutes\":45\(suffix)}".utf8)
            let stamp = Date(timeIntervalSinceReferenceDate: 123.5)
            let old = try XCTUnwrap(WatchSnapshot.decode(fixture, at: stamp))
            XCTAssertEqual(old.updatedAt, stamp)
            XCTAssertEqual(old.sleepMinutes, 45)
            XCTAssertNil(old.sleepDebt)
            let entry = WatchSnapshotDisplay(date: stamp, snapshot: old, calendar: calendar)
            XCTAssertEqual(entry.summary, old.schemaVersion == 2 ? "睡眠 0 分" : "睡眠 45分钟")
            XCTAssertFalse(entry.rectangularLabel.contains("待补"))
        }
        let legacyOnly = try JSONDecoder().decode(OldPacket.self, from: debtPacket([nil, 21600]).encoded())
        XCTAssertNil(legacyOnly.sleepMinutes)
        XCTAssertNil(legacyOnly.recoveryScore)
        XCTAssertNil(legacyOnly.state)
        XCTAssertNil(legacyOnly.steps)
    }

    func testWatchDebtCacheReplacementClearsAllFieldsAndSpokenHints() throws {
        let packet = try debtPacket([32341], goal: 540)
        let bytes = try packet.encoded()
        let later = now.addingTimeInterval(1)
        let clear = WatchSnapshot.clear(at: later, reason: "pending")
        let previous = try JSONDecoder().decode(PreviousV2Packet.self, from: clear.encoded())
        XCTAssertNil(previous.sleepMinutes)
        XCTAssertNil(previous.sleepScore)
        XCTAssertEqual(previous.emptyReason, "pending")
        let nulls: [String: Any] = ["updatedAt": later.timeIntervalSinceReferenceDate, "schemaVersion": 2,
                                    "sleepDebtMinutes": NSNull(), "sleepDebtNights": NSNull(),
                                    "suggestedSleepMinutes": NSNull(), "debtUnderMinute": NSNull(), "suggestionCapped": NSNull()]
        let replacements = try [clear.encoded(), WatchSnapshot.empty(at: later).encoded(), full.published(at: later).encoded(),
                                JSONSerialization.data(withJSONObject: nulls)]
        for replacement in replacements {
            let cache = WatchSnapshotCache(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            defer { try? FileManager.default.removeItem(at: cache.file) }
            let accepted = try XCTUnwrap(cache.update(bytes, current: nil, at: now, legacy: nil)?.snapshot)
            let stored = try XCTUnwrap(cache.load(at: now, legacy: nil))
            XCTAssertEqual(accepted, packet)
            XCTAssertEqual(stored, packet)
            XCTAssertTrue(WatchSnapshotDisplay(date: now, snapshot: stored, calendar: calendar).rectangularLabel.contains("封顶"))
            let newer = try XCTUnwrap(cache.update(replacement, current: stored, at: later, legacy: nil)?.snapshot)
            XCTAssertEqual(try cache.load(at: later, legacy: bytes), newer)
            XCTAssertNil(newer.sleepDebtNights)
            XCTAssertNil(newer.sleepDebtMinutes)
            XCTAssertNil(newer.suggestedSleepMinutes)
            XCTAssertNil(newer.debtUnderMinute)
            XCTAssertNil(newer.suggestionCapped)
            XCTAssertFalse(WatchSnapshotDisplay(date: later, snapshot: newer, calendar: calendar).rectangularLabel.contains("待补"))
            XCTAssertNil(try cache.update(bytes, current: newer, at: later, legacy: nil))
        }
    }

    func testWatchDebtRejectsIncompleteImpossibleAndOngoingGroupsWithoutOverwritingCache() throws {
        let valid = try debtPacket([nil, 21600])
        let cache = WatchSnapshotCache(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: cache.file) }
        XCTAssertEqual(try cache.update(valid.encoded(), current: nil, at: now, legacy: nil)?.snapshot, valid)
        let later = now.addingTimeInterval(1)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: valid.published(at: later).encoded()) as? [String: Any])
        let invalid: [(String, Any)] = [
            ("sleepDebtNights", 0), ("sleepDebtNights", 8), ("sleepDebtNights", "1"), ("sleepDebtMinutes", -1),
            ("sleepDebtMinutes", 541), ("suggestedSleepMinutes", 299), ("suggestedSleepMinutes", 541),
            ("suggestedSleepMinutes", 479), ("sleepDebtMinutes", 61),
            ("sleepDebtNights", NSNull()), ("sleepDebtMinutes", NSNull()), ("suggestedSleepMinutes", NSNull()),
            ("sleepOngoing", true), ("debtUnderMinute", true), ("suggestionCapped", true), ("suggestionCapped", 1)
        ]
        for (key, value) in invalid {
            var bad = fields
            bad[key] = value
            let bytes = try JSONSerialization.data(withJSONObject: bad)
            XCTAssertNil(WatchSnapshot.decode(bytes, at: later), key)
            XCTAssertNil(try cache.update(bytes, current: valid, at: later, legacy: nil), key)
        }
        XCTAssertEqual(try cache.load(at: later, legacy: nil), valid)
    }

    func testWatchDebtPublicationDeduplicatesOnlyTimeAndRebuildsAllFieldsAfterRollback() throws {
        let exact = try debtPacket([18000])
        let zero = try debtPacket([25200])
        let later = now.addingTimeInterval(2)
        let changes: [(WatchSnapshot, (inout WatchSnapshot) -> Void)] = [
            (exact, { $0.sleepDebtNights = 2 }), (exact, { $0.sleepDebtMinutes = 90 }),
            (exact, { $0.suggestedSleepMinutes = 510 }), (exact, { $0.suggestionCapped = true }),
            (zero, { $0.debtUnderMinute = true })
        ]
        for (base, change) in changes {
            var changed = base
            change(&changed)
            XCTAssertEqual(WatchSnapshot.decode(try changed.encoded(), at: now), changed)
            XCTAssertEqual(WatchPublication(changed, after: base, observer: true, at: later, calendar: calendar),
                           .send(changed.published(at: later)))
            let old = WatchComplicationTimeline(snapshot: base, at: now, calendar: calendar)
            let updated = WatchComplicationTimeline(snapshot: changed, at: now, calendar: calendar)
            XCTAssertTrue(updated.requiresReload(comparedTo: old))
        }
        let capped = try debtPacket([32341], goal: 540)
        var duplicate = capped.published(at: later)
        duplicate.readAt = later
        XCTAssertEqual(WatchPublication(duplicate, after: capped, observer: true, at: later, calendar: calendar), .skip)
        XCTAssertEqual(WatchPublication(duplicate, after: capped, observer: false, at: later, calendar: calendar), .send(duplicate))
        var removed = duplicate
        removed.sleepDebtNights = nil
        removed.sleepDebtMinutes = nil
        removed.suggestedSleepMinutes = nil
        removed.debtUnderMinute = nil
        removed.suggestionCapped = nil
        XCTAssertEqual(WatchPublication(removed, after: capped, observer: true, at: later, calendar: calendar), .send(removed))
        XCTAssertFalse(WatchSnapshotDisplay(date: later, snapshot: removed, calendar: calendar).rectangularLabel.contains("待补"))
        let previous = full.published(at: now.addingTimeInterval(1))
        XCTAssertEqual(WatchPublication(capped, after: previous, observer: true, at: now, calendar: calendar), .wait(1))
        guard case .send(let rebuilt) = WatchPublication(capped, after: previous, observer: true, at: later, calendar: calendar)
        else { return XCTFail("回拨等待后应重新发布") }
        XCTAssertEqual(rebuilt.updatedAt, later)
        XCTAssertEqual(rebuilt.readAt, now)
        XCTAssertEqual(rebuilt.sleepDebtNights, 1)
        XCTAssertEqual(rebuilt.sleepDebtMinutes, 1)
        XCTAssertEqual(rebuilt.suggestedSleepMinutes, 540)
        XCTAssertEqual(rebuilt.debtUnderMinute, true)
        XCTAssertEqual(rebuilt.suggestionCapped, true)
    }

    func testWatchDebtCountsOnlyRecordedSlotsWithoutBorrowingTheEighthNight() throws {
        let sparse = try debtPacket([21600, nil, nil, nil, nil, nil, nil, 60])
        let week = try debtPacket([21600, 25200, 25200, 25200, 25200, 25200, 25200, 60])
        XCTAssertEqual(sparse.sleepDebtNights, 1)
        XCTAssertEqual(week.sleepDebtNights, 7)
        XCTAssertEqual(sparse.sleepDebt?.suggestionTitle, "目标加待补（试算）")
        XCTAssertEqual(week.sleepDebt?.suggestionTitle, "建议时长（估算）")
        for packet in [sparse, week] {
            XCTAssertEqual(packet.sleepDebtMinutes, 60)
            XCTAssertEqual(packet.suggestedSleepMinutes, 480)
            XCTAssertEqual(packet.sleepDebt?.missing, "60 分钟")
            XCTAssertEqual(packet.sleepDebt?.suggestion, "480 分钟")
            XCTAssertNil(packet.suggestionCapped)
        }
        XCTAssertEqual(try debtPacket([nil, nil, nil, nil, nil, nil, nil, 21600]), .clear(at: now))
    }

    func testWatchDebtAllGoalStepsRoundOnlyAfterSummingAndKeepCeilingFlags() throws {
        for goal in stride(from: 300, through: 540, by: 30) {
            let threshold = (540 - goal) * 60
            let deficits = [0, 1, 29, 30, 59, 60, threshold + 29, threshold + 30, goal * 60 - 1]
            for seconds in deficits {
                let packet = try debtPacket([Double(goal * 60 - seconds)], goal: goal)
                let minutes = (seconds + 30) / 60
                XCTAssertEqual(packet.sleepDebtMinutes, minutes)
                XCTAssertEqual(packet.suggestedSleepMinutes, min(540, goal + minutes))
                XCTAssertEqual(packet.debtUnderMinute == true, (1...59).contains(seconds))
                XCTAssertEqual(packet.suggestionCapped == true, goal + minutes > 540)
                XCTAssertEqual(packet.sleepDebt?.capped, goal + minutes > 540)
            }
        }
        let combined = try debtPacket([25180, nil, 25180, 25180])
        XCTAssertEqual(combined.sleepDebtNights, 3)
        XCTAssertEqual(combined.sleepDebt?.missing, "1 分钟")
        XCTAssertEqual(combined.suggestedSleepMinutes, 421)
        let maximum = try debtPacket([1, 1, 1, 1, 1, 1, 1], goal: 540)
        XCTAssertEqual(maximum.sleepDebt?.missing, "3780 分钟")
        XCTAssertEqual(maximum.suggestedSleepMinutes, 540)
        XCTAssertEqual(maximum.suggestionCapped, true)
    }

    func testWatchDebtOnlyMigratesFromLegacyCacheWithoutInventingOldClientReadings() throws {
        let packet = try debtPacket([nil, 21600])
        let wire = try packet.encoded()
        let old = try JSONDecoder().decode(PreviousV2Packet.self, from: wire)
        XCTAssertFalse(old.hasReadings)
        XCTAssertNil(old.emptyReason)
        XCTAssertEqual(old.readAt, now)
        let stamp = now.addingTimeInterval(-1).timeIntervalSinceReferenceDate
        for prefix in ["", "\"schemaVersion\":1,", "\"schemaVersion\":2,"] {
            let legacy = Data("{\(prefix)\"updatedAt\":\(stamp),\"steps\":0,\"sleepMinutes\":45}".utf8)
            let cache = WatchSnapshotCache(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            defer { try? FileManager.default.removeItem(at: cache.file) }
            let prior = try XCTUnwrap(cache.load(at: now, legacy: legacy))
            XCTAssertNil(prior.sleepDebt)
            XCTAssertEqual(prior.steps, 0)
            let received = try XCTUnwrap(cache.update(wire, current: prior, at: now, legacy: legacy))
            XCTAssertEqual(received.snapshot, packet)
            let read = WatchSnapshotRead(at: now) { try cache.bytes(legacy: legacy) }
            let cached = WatchComplicationTimeline(read: read, at: now, calendar: calendar)
            let direct = WatchComplicationTimeline(snapshot: packet, at: now, calendar: calendar)
            XCTAssertEqual(cached.entries, direct.entries)
            XCTAssertEqual(cached.entries.first?.compactRectangularText, "待补60分钟")
            XCTAssertEqual(cached.entries.last?.notice, .expired)
            XCTAssertNil(cached.entries.last?.summary)
            XCTAssertFalse(cached.requiresReload(comparedTo: direct))
        }
    }

    func testWatchDebtTonightCheckWithdrawsHistoryOnlyPacketAndPreservesIndependentZero() throws {
        let original = try debtPacket([nil, 21600])
        let evening = now.addingTimeInterval(9.5 * 3600)
        for failed in [false, true] {
            let check: QueryResult<Bool> = failed ? .failed : .value(true)
            let dashboard = Dashboard(recovery: debtReport([nil, 21600]), readAt: evening, tonightOngoing: check)
            var values = readings(dashboard)
            let clear = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: evening, calendar: calendar))
            XCTAssertEqual(clear, .clear(at: evening, reason: failed ? "failed" : nil))
            XCTAssertEqual(WatchPublication(clear, after: original, observer: true, at: evening, calendar: calendar), .send(clear))
            let accepted = try XCTUnwrap(WatchSnapshot.decode(clear.encoded(), newerThan: original, at: evening))
            let empty = WatchSnapshotDisplay(date: evening, snapshot: accepted, calendar: calendar)
            XCTAssertEqual(empty.notice, .empty)
            XCTAssertFalse(empty.rectangularLabel.contains("待补"))
            values.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .steps)))
            let partial = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: evening, calendar: calendar))
            XCTAssertEqual(partial.steps, 0)
            XCTAssertNil(partial.sleepDebt)
            XCTAssertNil(partial.emptyReason)
            XCTAssertEqual(partial.accessoryReadings?.summary, "0 步")
        }
    }

    func testWatchDebtUsesConfirmedGoalAndSameCeilingAsBedtime() throws {
        let baseline = try debtPacket([21600, 25200, 25200], goal: 360)
        XCTAssertEqual(baseline.sleepDebtMinutes, 0)
        XCTAssertEqual(baseline.suggestedSleepMinutes, 360)
        for seconds in [21600, 18000, 17940] {
            let nights: [TimeInterval?] = [Double(seconds), 25200, 25200]
            let packet = try debtPacket(nights)
            let data = SleepData(summaries: debtReport(nights).recentSleep)
            let debt = try XCTUnwrap(data.debt(goal: SleepGoal()))
            let estimate = BedtimeSuggestion(debt: debt, through: now, at: now, wakeGoal: WakeGoal(), calendar: calendar)
            guard case .estimate(let bedtime, let wake) = try XCTUnwrap(estimate) else { return XCTFail("应能倒推入睡时间") }
            XCTAssertEqual(packet.suggestedSleepMinutes, seconds == 21600 ? 480 : 540)
            XCTAssertEqual(packet.suggestedSleepMinutes, Int(wake.timeIntervalSince(bedtime) / 60))
            XCTAssertEqual(packet.sleepDebt?.capped, seconds < 18000)
            XCTAssertEqual(packet.sleepDebt?.limit.contains("封顶"), seconds < 18000)
            XCTAssertEqual(packet.readAt, baseline.readAt)
        }
    }

    func testWatchDebtSeparatesZeroFromBothRoundingDirectionsUnderOneMinute() throws {
        for deficit in [0, 1, 29, 30, 59, 60] {
            let packet = try debtPacket([Double(25200 - deficit)])
            let rounded = deficit < 30 ? 0 : 1
            XCTAssertEqual(packet.sleepDebtMinutes, rounded)
            XCTAssertEqual(packet.suggestedSleepMinutes, 420 + rounded)
            let label = (1...59).contains(deficit) ? "不足 1 分钟" : "\(rounded) 分钟"
            XCTAssertEqual(packet.sleepDebt?.missing, label)
            XCTAssertTrue(packet.accessoryReadings?.spoken?.contains("待补 " + label) == true)
        }
        let tiny = try debtPacket([32341], goal: 540)
        XCTAssertEqual(tiny.debtUnderMinute, true)
        XCTAssertEqual(tiny.suggestionCapped, true)
        XCTAssertEqual(tiny.suggestedSleepMinutes, 540)
    }

    func testWatchDebtOnlyKeepsSleepPageAndRectangleUntilLocalMidnight() throws {
        let packet = try debtPacket([nil, 21600])
        XCTAssertTrue(packet.hasReadings)
        XCTAssertNil(packet.sleepMinutes)
        XCTAssertNil(packet.sleepScore)
        XCTAssertNil(packet.recoveryScore)
        XCTAssertTrue(WatchPage.pages(hasReadings: packet.hasReadings).contains(.sleep))
        let plan = WatchComplicationTimeline(snapshot: packet, at: now, calendar: calendar)
        let entry = try XCTUnwrap(plan.entries.first)
        XCTAssertNil(entry.notice)
        XCTAssertEqual(entry.summary, "待补 60 分钟 · 近 7 晚有 1 晚有效")
        XCTAssertEqual(entry.summary, packet.partialReading)
        XCTAssertEqual(entry.compactRectangularText, "待补60分钟")
        XCTAssertTrue(entry.rectangularLabel.contains("试算"))
        XCTAssertTrue(entry.rectangularLabel.contains("480 分钟"))
        let expired = try XCTUnwrap(plan.entries.last)
        XCTAssertEqual(expired.notice, .expired)
        XCTAssertNil(expired.summary)
        XCTAssertFalse(expired.rectangularLabel.contains("待补"))
    }

    func testWatchDebtNeverUsesBlockedSleepOrHistoryDuringOngoingSleep() throws {
        let window = try XCTUnwrap(SleepSummary.windows(at: now, count: 1, calendar: calendar).first)
        let current = SleepSummary(segments: [.init(stage: .asleepCore, start: now.addingTimeInterval(-600),
                                                    end: now.addingTimeInterval(60))], within: window, asOf: now)
        let report = Dashboard.aggregateRecovery(sleep: .value([current, previousNight])).0
        let ongoing = try XCTUnwrap(WatchSnapshot(readings: readings(Dashboard(recovery: report)), access: .requested,
                                                  at: now, calendar: calendar))
        XCTAssertEqual(ongoing.sleepOngoing, true)
        XCTAssertEqual(ongoing.sleepMinutes, 10)
        XCTAssertNil(ongoing.sleepDebt)
        XCTAssertNil(ongoing.suggestedSleepMinutes)
        XCTAssertEqual(WatchSnapshot.decode(try ongoing.encoded(), at: now), ongoing)
        let history = debtReport([nil, 21600])
        let waiting = readings(Dashboard(recovery: history))
        let failed = readings(Dashboard(recovery: history, failedRecovery: [HealthMetric.sleep.id]))
        XCTAssertEqual(WatchSnapshot(readings: waiting, access: .requested, at: now, calendar: calendar,
                                     pending: [HealthMetric.sleep.id]), .clear(at: now, reason: "pending"))
        XCTAssertEqual(WatchSnapshot(readings: failed, access: .requested, at: now, calendar: calendar),
                       .clear(at: now, reason: "failed"))
    }

    func testWatchDebtChecksTonightEvenForOneNightWithoutReplacingLastNight() throws {
        let evening = now.addingTimeInterval(9.5 * 3600)
        for count in [1, 2, 3] {
            let report = debtReport(Array<TimeInterval?>(repeating: 21600, count: count))
            let sleep = SleepData(summaries: report.recentSleep)
            XCTAssertEqual(sleep.tonightWindow(through: now, at: evening, calendar: calendar) != nil, count >= 3)
            XCTAssertNil(sleep.tonightWindow(through: now, at: now, calendar: calendar, minimumNights: 1))
            let window = try XCTUnwrap(sleep.tonightWindow(through: now, at: evening, calendar: calendar, minimumNights: 1))
            XCTAssertEqual(window.start, now.addingTimeInterval(6 * 3600))
            let tonight = SleepSummary(segments: [.init(stage: .asleepCore, start: evening.addingTimeInterval(-1800),
                                                        end: evening.addingTimeInterval(27000))], within: window, asOf: evening)
            XCTAssertTrue(tonight.isOngoing)
            func packet(_ check: QueryResult<Bool>) throws -> WatchSnapshot {
                let dashboard = Dashboard(recovery: report, readAt: evening, tonightOngoing: check)
                return try XCTUnwrap(WatchSnapshot(readings: readings(dashboard), access: .requested, at: evening, calendar: calendar))
            }
            let finished = try packet(.value(false))
            XCTAssertEqual(finished.sleepDebtNights, count)
            XCTAssertEqual(finished.sleepDebt?.isTrial, count < 3)
            XCTAssertEqual(try packet(.empty), finished)
            for blocked in [try packet(.value(tonight.isOngoing)), try packet(.failed)] {
                XCTAssertNil(blocked.sleepDebt)
                XCTAssertNil(blocked.sleepDebtMinutes)
                XCTAssertEqual(blocked.sleepMinutes, 360)
                XCTAssertEqual(blocked.sleepScore, finished.sleepScore)
                XCTAssertEqual(blocked.recoveryScore, finished.recoveryScore)
            }
        }
    }

    func testMissingCurrentNightCannotUseOnlyScorableHistoryAsTodaysScore() throws {
        let report = RecoveryReport(newestFirst: [NightReading()], sleepSummaries: [previousNight])
        let history = SleepData(summaries: report.recentSleep)
        XCTAssertNotNil(history.score(goal: SleepGoal(), calendar: calendar))
        var values = readings(Dashboard(recovery: report))
        values.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .value(.quantity(123, .steps)))
        let packet = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar))
        XCTAssertNil(packet.sleepScore)
        XCTAssertNil(packet.sleepMinutes)
        XCTAssertFalse(packet.hasNightBands)
        XCTAssertEqual(packet.accessoryReadings?.summary, "123 步")
    }

    private func nightBandPacket(pending: Set<String> = [], failures: Set<String> = [],
                                 durations: [TimeInterval?] = [21600, 25200, 25200, 25200], goal: Int = 420,
                                 tonight: QueryResult<Bool> = .empty) throws -> WatchSnapshot {
        let nights = debtReport(durations).recentSleep
        func samples(_ values: [Double], id: HKQuantityTypeIdentifier) -> QueryResult<[TimedReading]> {
            if failures.contains(id.rawValue) { return .failed }
            return .value(zip(nights, values).map { night, value in
                TimedReading(date: night.endDate.addingTimeInterval(-7200), value: value)
            })
        }
        let (report, failed) = Dashboard.aggregateRecovery(
            sleep: .value(nights), hrv: samples([29, 30, 40, 50], id: .heartRateVariabilitySDNN),
            heartRate: samples([40, 30, 40, 50], id: .heartRate),
            restingHeartRate: samples([51, 30, 40, 50], id: .restingHeartRate)
        )
        var values = readings(Dashboard(recovery: report, failedRecovery: failed, readAt: now, tonightOngoing: tonight))
        values.snapshots[HKQuantityTypeIdentifier.restingHeartRate.rawValue] = MetricSnapshot(
            latest: .empty, today: .value(.quantity(35, .perMinute))
        )
        var goals = DailyGoals()
        goals[.sleep] = goal
        let packet = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now,
                                                calendar: calendar, goals: goals, pending: pending))
        return try XCTUnwrap(WatchSnapshot.decode(packet.encoded(), at: now))
    }

    func testNightBandsAndAllFiveDebtFieldsShareOnePacketWithoutChangingLegacyReadings() throws {
        var packet = try nightBandPacket(durations: [32341, 32400, 32400, 32400], goal: 540)
        packet.stressScore = 0
        packet.dailyHRV = 40
        packet.activity = WatchActivity(move: 0.5, exercise: 0, stand: nil, moveValue: 250,
                                        usesMoveTime: false, hasReference: true)
        let wire = try packet.encoded()
        let original = try JSONDecoder().decode(OldPacket.self, from: wire)
        let previous = try JSONDecoder().decode(PreviousV2Packet.self, from: wire)
        XCTAssertEqual(original.sleepMinutes, 539)
        XCTAssertEqual(previous.sleepMinutes, original.sleepMinutes)
        XCTAssertEqual(previous.recoveryScore, original.recoveryScore)
        XCTAssertEqual(previous.state, original.state)
        XCTAssertEqual(previous.steps, original.steps)
        XCTAssertEqual(previous.updatedAt, original.updatedAt)
        XCTAssertEqual(previous.sleepScore, packet.sleepScore)
        XCTAssertEqual(previous.recoveryBuilding, true)
        XCTAssertNil(previous.sleepOngoing)
        XCTAssertEqual(previous.stressScore, 0)
        XCTAssertEqual(previous.dailyHRV, 40)
        XCTAssertEqual(previous.activity, packet.activity)
        let decoded = try XCTUnwrap(WatchPublicationQueue.contextSnapshot(wire))
        XCTAssertEqual(decoded, packet)
        XCTAssertEqual(decoded.sleepDebtNights, 4)
        XCTAssertEqual(decoded.sleepDebtMinutes, 1)
        XCTAssertEqual(decoded.suggestedSleepMinutes, 540)
        XCTAssertEqual(decoded.debtUnderMinute, true)
        XCTAssertEqual(decoded.suggestionCapped, true)
        XCTAssertEqual(decoded.nightHRVBand, .below)
        XCTAssertEqual(decoded.nightPulseBand, .above)
        let entry = WatchSnapshotDisplay(date: now, snapshot: decoded, calendar: calendar)
        XCTAssertEqual(entry.readings?.second, "压力参考 0")
        XCTAssertTrue(entry.rectangularLabel.contains("待补 不足 1 分钟"))
        XCTAssertTrue(entry.rectangularLabel.contains("不必一晚补足。个人过往范围，夜间心率变异性 偏低，静息心率 偏高"))
        XCTAssertFalse(entry.rectangularLabel.contains("。，"))
        let clear = try WatchSnapshot.clear(at: now.addingTimeInterval(1), reason: "failed").encoded()
        let cleared = try JSONDecoder().decode(PreviousV2Packet.self, from: clear)
        XCTAssertFalse(cleared.hasReadings)
        XCTAssertEqual(cleared.emptyReason, "failed")
    }

    func testNightBandsSurviveWithdrawalOfDebtButNotAChangeOfReportingDay() throws {
        let original = try nightBandPacket()
        let originalEntry = WatchSnapshotDisplay(date: now, snapshot: original, calendar: calendar)
        XCTAssertTrue(originalEntry.rectangularLabel.contains("最多 9 小时。个人过往范围"))
        let evening = now.addingTimeInterval(9.5 * 3600)
        var east = calendar
        east.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let checks: [QueryResult<Bool>] = [.value(true), .failed]
        for check in checks {
            var packet = try nightBandPacket(tonight: check).published(at: evening)
            packet.readAt = evening
            let received = try XCTUnwrap(WatchSnapshot.decode(packet.encoded(), newerThan: original, at: evening))
            XCTAssertNil(received.sleepDebt)
            XCTAssertEqual(received.sleepScore, original.sleepScore)
            XCTAssertEqual(received.nightHRVBand, .below)
            XCTAssertEqual(received.nightPulseBand, .above)
            let entry = WatchSnapshotDisplay(date: evening, snapshot: received, calendar: calendar)
            XCTAssertTrue(entry.rectangularLabel.contains("个人过往范围"))
            XCTAssertFalse(entry.rectangularLabel.contains("待补"))
            let abroad = WatchComplicationTimeline(snapshot: received, at: evening, calendar: east)
            XCTAssertNil(abroad.nextReload)
            XCTAssertNil(abroad.relevanceInterval)
            for hidden in abroad.entries {
                XCTAssertNil(hidden.readings)
                XCTAssertNil(hidden.timeLabel)
                XCTAssertFalse(hidden.rectangularLabel.contains("个人过往范围"))
            }
        }
    }

    func testNightBandOnlyPacketIsEmptyToOldReadersAndDowngradeKeepsOnlyDebt() throws {
        var bands = WatchSnapshot.clear(at: now)
        bands.nightHRVBand = .above
        bands.nightPulseBand = .below
        let bytes = try bands.encoded()
        let original = try JSONDecoder().decode(OldPacket.self, from: bytes)
        XCTAssertNil(original.recoveryScore)
        XCTAssertNil(original.state)
        XCTAssertNil(original.sleepMinutes)
        XCTAssertNil(original.steps)
        XCTAssertFalse(try JSONDecoder().decode(PreviousV2Packet.self, from: bytes).hasReadings)
        let newer = try nightBandPacket()
        let later = now.addingTimeInterval(1)
        let fields: [String: Any] = ["schemaVersion": 2, "updatedAt": later.timeIntervalSinceReferenceDate,
                                     "sleepDebtNights": 4, "sleepDebtMinutes": 60, "suggestedSleepMinutes": 480]
        let debtOnly = try JSONSerialization.data(withJSONObject: fields)
        let accepted = try XCTUnwrap(WatchSnapshot.decode(debtOnly, newerThan: newer, at: later))
        XCTAssertFalse(accepted.hasNightBands)
        XCTAssertEqual(accepted.sleepDebt, newer.sleepDebt)
        let projection = WatchSnapshotDisplay(date: later, snapshot: accepted, calendar: calendar)
        XCTAssertEqual(projection.compactRectangularText, "待补60分钟")
        XCTAssertTrue(projection.rectangularLabel.contains("480 分钟"))
        XCTAssertFalse(projection.rectangularLabel.contains("个人过往范围"))
    }

    func testNightBandPacketSeparatesDirectionsFailuresAndPendingSources() throws {
        let variability = HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        let pulse = HKQuantityTypeIdentifier.heartRate.rawValue
        let complete = try nightBandPacket()
        XCTAssertEqual(complete.nightHRVBand, .below)
        XCTAssertEqual(complete.nightPulseBand, .above)
        XCTAssertEqual(complete.sleepDebtMinutes, 60)
        XCTAssertNil(complete.dailyHRV)
        let spoken = try XCTUnwrap(complete.accessoryReadings?.spoken)
        XCTAssertTrue(spoken.contains("个人过往范围，夜间心率变异性 偏低，静息心率 偏高"))
        XCTAssertTrue(spoken.contains("待补 60 分钟"))
        XCTAssertFalse(spoken.contains("平稳"))
        for identifier in [variability, resting, pulse] {
            let waiting = try nightBandPacket(pending: [identifier])
            let failed = try nightBandPacket(failures: [identifier])
            for packet in [waiting, failed] {
                XCTAssertEqual(packet.nightHRVBand, identifier == variability ? .unavailable : .below)
                XCTAssertEqual(packet.nightPulseBand, identifier == resting ? .unavailable : .above)
                XCTAssertEqual(packet.sleepScore, complete.sleepScore)
                if identifier == resting { XCTAssertEqual(packet.recoveryScore, complete.recoveryScore) }
            }
        }
        let blocked = try nightBandPacket(pending: [variability], failures: [resting])
        XCTAssertEqual(blocked.nightHRVBand, .unavailable)
        XCTAssertEqual(blocked.nightPulseBand, .unavailable)
        XCTAssertTrue(blocked.accessoryReadings?.spoken?.contains("静息心率 不可评估") == true)
        XCTAssertEqual(try nightBandPacket(pending: [HealthMetric.sleep.id]), .clear(at: now, reason: "pending"))
    }

    func testNightBandWireAddsOnlyTwoCodesAndPreservesBothOldDecoders() throws {
        let packet = try nightBandPacket()
        let data = try packet.encoded()
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["updatedAt", "schemaVersion", "reportingDay", "readAt", "recoveryScore",
                                              "recoveryBuilding", "sleepMinutes", "sleepScore", "sleepDebtMinutes",
                                              "sleepDebtNights", "suggestedSleepMinutes", "nightHRVBand", "nightPulseBand"]))
        XCTAssertEqual(fields["nightHRVBand"] as? String, "below")
        XCTAssertEqual(fields["nightPulseBand"] as? String, "above")
        let original = try JSONDecoder().decode(OldPacket.self, from: data)
        XCTAssertEqual(original.recoveryScore, packet.recoveryScore)
        XCTAssertEqual(original.sleepMinutes, 360)
        XCTAssertNil(original.state)
        XCTAssertNil(original.steps)
        let previous = try JSONDecoder().decode(PreviousV2Packet.self, from: data)
        XCTAssertEqual(previous.schemaVersion, 2)
        XCTAssertEqual(previous.sleepScore, packet.sleepScore)
        XCTAssertEqual(previous.readAt, now)
        for prefix in ["", "\"schemaVersion\":1,"] {
            let fixture = Data("{\(prefix)\"updatedAt\":123.5,\"steps\":0,\"nightHRVBand\":70,\"nightPulseBand\":\"above\"}".utf8)
            let stamp = Date(timeIntervalSinceReferenceDate: 123.5)
            let decoded = try XCTUnwrap(WatchSnapshot.decode(fixture, at: stamp))
            XCTAssertFalse(decoded.hasNightBands)
            XCTAssertEqual(decoded.accessoryReadings?.summary, "0 步")
        }
        let previousV2 = try XCTUnwrap(WatchSnapshot.decode(full.encoded(), at: now))
        XCTAssertFalse(previousV2.hasNightBands)
        XCTAssertEqual(previousV2.dailyHRV, 40)
        XCTAssertEqual(previousV2.sleepScore, 92)
    }

    func testNightBandOnlyVisibilityDistinguishesAssessmentFromUnavailableAndRetainsZero() throws {
        var packet = WatchSnapshot.clear(at: now, reason: "failed")
        packet.nightHRVBand = .unavailable
        packet.nightPulseBand = .unavailable
        XCTAssertFalse(packet.hasReadings)
        XCTAssertNil(packet.accessoryReadings)
        XCTAssertEqual(WatchSnapshotDisplay(date: now, snapshot: packet, calendar: calendar).notice, .empty)
        packet.nightPulseBand = .within
        let decoded = try XCTUnwrap(WatchSnapshot.decode(packet.encoded(), at: now))
        XCTAssertTrue(decoded.hasReadings)
        XCTAssertNil(decoded.emptyReason)
        let entry = WatchSnapshotDisplay(date: now, snapshot: decoded, calendar: calendar)
        XCTAssertNil(entry.notice)
        XCTAssertNil(entry.score)
        XCTAssertEqual(entry.compactRectangularText, "静息心率 范围内")
        XCTAssertTrue(entry.rectangularLabel.contains("夜间心率变异性 不可评估"))
        XCTAssertTrue(entry.rectangularLabel.contains("静息心率 范围内"))
        packet.nightHRVBand = nil
        XCTAssertEqual(WatchSnapshot.decode(try packet.encoded(), at: now)?.partialReading, "静息心率 范围内")
        var zero = full
        zero.nightHRVBand = .within
        zero.nightPulseBand = .within
        XCTAssertEqual(zero.thirdGlance, "0 分")
        XCTAssertEqual(zero.accessoryReadings?.summary, full.accessoryReadings?.summary)
        XCTAssertFalse(try XCTUnwrap(zero.accessoryReadings?.spoken).contains("平稳"))
    }

    func testNightBandNarrowRectangleAlwaysPrefersAnAssessedDirectionAcrossAllPairs() throws {
        let bands: [WatchNightBand?] = [nil, .unavailable, .below, .within, .above]
        for variability in bands {
            for resting in bands {
                var packet = WatchSnapshot.clear(at: now)
                packet.nightHRVBand = variability
                packet.nightPulseBand = resting
                let decoded = try XCTUnwrap(WatchSnapshot.decode(packet.encoded(), at: now))
                let entry = WatchSnapshotDisplay(date: now, snapshot: decoded, calendar: calendar)
                let assessed = [variability, resting].compactMap { $0 }.filter { $0 != .unavailable }
                XCTAssertEqual(entry.notice == nil, !assessed.isEmpty)
                if let first = assessed.first {
                    let title = variability == first ? "夜间心率变异性" : "静息心率"
                    XCTAssertEqual(entry.compactRectangularText, "\(title) \(first.label)")
                    XCTAssertEqual(entry.readings?.first, entry.compactRectangularText)
                    XCTAssertTrue(entry.rectangularLabel.contains("个人过往范围"))
                    for band in assessed { XCTAssertTrue(entry.rectangularLabel.contains(band.label)) }
                } else {
                    XCTAssertNil(entry.readings)
                    XCTAssertFalse(entry.rectangularLabel.contains("个人过往范围"))
                }
            }
        }
    }

    func testNightBandCacheRejectsMalformedAndOngoingPacketsThenClearsOnReplacementAndExpiry() throws {
        let packet = try nightBandPacket()
        let bytes = try packet.encoded()
        let later = now.addingTimeInterval(1)
        let invalid: [(String, Any)] = [("nightHRVBand", 29), ("nightPulseBand", [30, 50]),
                                        ("nightHRVBand", "normal"), ("nightPulseBand", "unknown"), ("sleepOngoing", true)]
        let clear = WatchSnapshot.clear(at: later, reason: "failed")
        let nulls: [String: Any] = ["updatedAt": later.timeIntervalSinceReferenceDate, "schemaVersion": 2,
                                    "nightHRVBand": NSNull(), "nightPulseBand": NSNull(), "steps": 0]
        let replacements = try [clear.encoded(), WatchSnapshot.empty(at: later).encoded(), full.published(at: later).encoded(),
                                JSONSerialization.data(withJSONObject: nulls)]
        for replacement in replacements {
            let cache = WatchSnapshotCache(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            defer { try? FileManager.default.removeItem(at: cache.file) }
            XCTAssertEqual(try cache.update(bytes, current: nil, at: now, legacy: nil)?.snapshot, packet)
            let stored = try XCTUnwrap(cache.load(at: now, legacy: nil))
            XCTAssertEqual(stored, packet)
            for (key, value) in invalid {
                var fields: [String: Any] = ["schemaVersion": 2, "updatedAt": later.timeIntervalSinceReferenceDate,
                                             "nightHRVBand": "below", "nightPulseBand": "above"]
                fields[key] = value
                let bad = try JSONSerialization.data(withJSONObject: fields)
                XCTAssertNil(try cache.update(bad, current: stored, at: later, legacy: nil), key)
            }
            XCTAssertEqual(try cache.load(at: later, legacy: nil), packet)
            let updated = try XCTUnwrap(cache.update(replacement, current: stored, at: later, legacy: nil)?.snapshot)
            XCTAssertFalse(updated.hasNightBands)
            XCTAssertEqual(try cache.load(at: later, legacy: bytes), updated)
            let entry = WatchSnapshotDisplay(date: later, snapshot: updated, calendar: calendar)
            XCTAssertFalse(entry.rectangularLabel.contains("个人过往范围"))
            XCTAssertNil(try cache.update(bytes, current: updated, at: later, legacy: nil))
        }
        let expired = WatchSnapshotDisplay(date: now.addingTimeInterval(86400), snapshot: packet, calendar: calendar)
        XCTAssertNil(expired.summary)
        XCTAssertFalse(expired.rectangularLabel.contains("个人过往范围"))
    }

    func testNightBandChangesPublishRebuildAndReloadEvenWithUnchangedScores() throws {
        let original = try nightBandPacket()
        let later = now.addingTimeInterval(2)
        let before = WatchComplicationTimeline(snapshot: original, at: now, calendar: calendar)
        let mutations: [(inout WatchSnapshot) -> Void] = [
            { $0.nightHRVBand = .within }, { $0.nightPulseBand = .below }, { $0.nightHRVBand = nil },
            { $0.nightPulseBand = nil }, { $0.nightHRVBand = .unavailable }, { $0.nightPulseBand = .unavailable }
        ]
        for change in mutations {
            var packet = original
            change(&packet)
            XCTAssertEqual(WatchPublication(packet, after: original, observer: true, at: now, calendar: calendar), .wait(0))
            guard case .send(let rebuilt) = WatchPublication(packet, after: original, observer: true, at: later, calendar: calendar)
            else { return XCTFail("方向变化后应重建并发布") }
            XCTAssertEqual(rebuilt.updatedAt, later)
            XCTAssertEqual(rebuilt.readAt, now)
            XCTAssertEqual(rebuilt.nightHRVBand, packet.nightHRVBand)
            XCTAssertEqual(rebuilt.nightPulseBand, packet.nightPulseBand)
            XCTAssertEqual(rebuilt.sleepDebt, original.sleepDebt)
            let after = WatchComplicationTimeline(snapshot: rebuilt, at: later, calendar: calendar)
            XCTAssertTrue(after.requiresReload(comparedTo: before))
        }
        var duplicate = original.published(at: later)
        duplicate.readAt = later
        XCTAssertEqual(WatchPublication(duplicate, after: original, observer: true, at: later, calendar: calendar), .skip)
        XCTAssertEqual(WatchPublication(duplicate, after: original, observer: false, at: later, calendar: calendar), .send(duplicate))
    }

    func testNoSleepScoreBorrowedFromAnEarlierNight() throws {
        for stage in [HKCategoryValueSleepAnalysis.awake, .asleepUnspecified] {
            let current = SleepSummary(segments: [.init(stage: stage, start: now.addingTimeInterval(-2000), end: now.addingTimeInterval(-300))],
                                       within: DateInterval(start: now.addingTimeInterval(-3600), end: now))
            let report = RecoveryReport(newestFirst: [NightReading()], sleepSummaries: [previousNight, current])
            let packet = try XCTUnwrap(WatchSnapshot(readings: readings(Dashboard(recovery: report)), access: .requested,
                                                      at: now, calendar: calendar))
            XCTAssertNil(packet.sleepScore)
            XCTAssertNil(packet.sleepMinutes)
        }
    }

    func testStressUsesAnalysisWindowWithRealGapsAndValidToday() throws {
        func point(_ daysAgo: Int, _ value: Double) -> MetricTrend.Point {
            MetricTrend.Point(day: now.addingTimeInterval(-86400 * Double(daysAgo)), value: value, minimum: nil, maximum: nil, series: 0)
        }
        let history = [point(28, 30), point(2, 40), point(1, 50), point(3, -1)]
        for (current, score) in [(20.0, 100), (40.0, 50), (60.0, 0)] {
            let points = history + [point(0, current)]
            let stress = DailyStress(points: points, at: now, calendar: calendar)
            XCTAssertEqual(stress.score, score)
            let analysis = AnalysisHistory(at: now, calendar: calendar, daily: [.variability: points])
            let today = try XCTUnwrap(analysis.series(.stress, in: .week).dailyValues.last)
            XCTAssertEqual(today, Double(score))
            let values = readings(Dashboard(stress: stress))
            let packet = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar))
            XCTAssertEqual(packet.dailyHRV, current)
            XCTAssertEqual(packet.stressScore, score)
            let pending = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar,
                                                       pending: [HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue]))
            XCTAssertNil(pending.stressScore)
            XCTAssertNil(pending.dailyHRV)
        }
        XCTAssertNil(DailyStress(points: history, at: now, calendar: calendar).score)
        let sparse = [point(29, 30), point(2, 40), point(1, 50), point(0, 20)]
        XCTAssertNil(DailyStress(points: sparse, at: now, calendar: calendar).score)
    }

    func testActivityRingsDoNotSubstituteCaloriesForMoveTime() throws {
        let active = ActivityReadings(calories: 250, minutes: 30, hours: 0, calorieGoal: 500, minuteGoal: 30, hourGoal: 12)
        let packet = try XCTUnwrap(WatchSnapshot(readings: readings(Dashboard(activity: active)), access: .requested,
                                                  at: now, calendar: calendar))
        XCTAssertEqual(packet.activity?.moveText, "活动 250 千卡")
        XCTAssertEqual(packet.activity?.ringText, "活动 50%，锻炼 100%，站立 0%")
        XCTAssertEqual(WatchSnapshot.decode(try packet.encoded(), at: now), packet)
        let timed = ActivityReadings(usesMoveTime: true, moveMinutes: 13, moveMinuteGoal: 26)
        let result = try XCTUnwrap(WatchActivity(rings: timed.rings(energy: 300, exercise: nil)))
        XCTAssertEqual(result.moveText, "活动 13 分钟")
        XCTAssertEqual(result.ringText, "活动 50%，锻炼 暂无，站立 暂无")
        XCTAssertNil(WatchActivity(rings: ActivityReadings().rings(energy: nil, exercise: nil)))
    }

    func testBlockedActivitySourcesKeepOnlyIndependentReadings() throws {
        let summaryID = HKObjectType.activitySummaryType().identifier
        let standID = HKCategoryTypeIdentifier.appleStandHour.rawValue
        let energyID = HKQuantityTypeIdentifier.activeEnergyBurned.rawValue
        let exerciseID = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        let activity = ActivityReadings(calories: 250, minutes: 30, hours: 6, standFromSamples: true)
        var values = readings(Dashboard(activity: activity))
        values.snapshots[energyID] = MetricSnapshot(latest: .empty, today: .value(.quantity(120, .kilocalories)))
        values.snapshots[exerciseID] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .minutes)))
        func packet(_ pending: Set<String>) throws -> WatchSnapshot {
            try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar, pending: pending))
        }
        let fallback = try XCTUnwrap(packet([summaryID, energyID]).activity)
        XCTAssertNil(fallback.moveText)
        XCTAssertEqual(fallback.ringText, "活动 暂无，锻炼 0%，站立 50%")
        XCTAssertTrue(fallback.hasProgress)
        XCTAssertTrue(fallback.hasReference)
        let summary = try XCTUnwrap(packet([standID, exerciseID, energyID]).activity)
        XCTAssertEqual(summary.moveText, "活动 250 千卡")
        XCTAssertEqual(summary.ringText, "活动 50%，锻炼 100%，站立 暂无")
        XCTAssertEqual(try packet([summaryID, standID, exerciseID, energyID]), .clear(at: now, reason: "pending"))
        values.dashboard?.activity.summaryFailed = true
        values.dashboard?.activity.standFailed = true
        values.snapshots[energyID] = nil
        values.snapshots[exerciseID] = nil
        XCTAssertEqual(try packet([]), .clear(at: now, reason: "failed"))
    }

    func testOnlyWatchDependenciesDetermineEmptyPacketReason() throws {
        let unrelated = HKQuantityTypeIdentifier.bodyMass.rawValue
        var values = readings(Dashboard(failedHistory: [unrelated]))
        values.snapshots[unrelated] = MetricSnapshot(latest: .failed, today: .failed)
        let empty = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar))
        XCTAssertEqual(empty, .clear(at: now))
        for identifier in [HKObjectType.activitySummaryType().identifier, HKCategoryTypeIdentifier.appleStandHour.rawValue,
                           HKQuantityTypeIdentifier.activeEnergyBurned.rawValue, HKQuantityTypeIdentifier.appleExerciseTime.rawValue] {
            let pending = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar,
                                                       pending: [identifier]))
            XCTAssertEqual(pending, .clear(at: now, reason: "pending"), identifier)
        }
    }

    func testMoveTimePacketsPreserveTinyPositiveWithAndWithoutGoal() throws {
        let cases: [(Double?, String?, String)] = [
            (nil, nil, "—"), (0, "活动 0 分钟", "0"), (0.25, "活动不足 1 分钟", "不足1"), (12, "活动 12 分钟", "12")
        ]
        let goals: [Double?] = [nil, 0, 30]
        for goal in goals {
            for (minutes, expected, phone) in cases {
                let source = ActivityReadings(usesMoveTime: true, moveMinutes: minutes, moveMinuteGoal: goal)
                let rings = source.rings(energy: nil, exercise: nil)
                XCTAssertEqual(MetricFormatter.progressValue(rings.move), phone)
                let packet = try XCTUnwrap(WatchSnapshot(readings: readings(Dashboard(activity: source)), access: .requested,
                                                          at: now, calendar: calendar))
                let decoded = try XCTUnwrap(WatchSnapshot.decode(try packet.encoded(), at: now))
                XCTAssertEqual(decoded, packet)
                XCTAssertEqual(decoded.activity?.moveText, expected)
                XCTAssertEqual(decoded.accessoryReadings?.summary, expected)
                XCTAssertEqual(decoded.activity?.moveBelowUnit == true, minutes == 0.25)
                XCTAssertEqual(decoded.activity?.hasProgress == true, goal == 30 && minutes != nil)
                XCTAssertEqual(decoded.activity?.move, rings.move.fraction)
                if minutes == nil { XCTAssertNil(decoded.activity) }
            }
        }
    }

    func testLegacyMoveZeroAndPositiveFractionAndInvalidPrecisionMarker() throws {
        var packet = WatchSnapshot.clear(at: now)
        for fraction: Double? in [nil, 0, 0.001] {
            packet.activity = WatchActivity(move: fraction, exercise: nil, stand: nil, moveValue: 0,
                                            usesMoveTime: true, hasReference: false)
            let legacy = try XCTUnwrap(WatchSnapshot.decode(try packet.encoded(), at: now))
            XCTAssertNil(legacy.activity?.moveBelowUnit)
            XCTAssertEqual(legacy.activity?.moveText, fraction == 0.001 ? "活动不足 1 分钟" : "活动 0 分钟")
        }
        packet.activity = WatchActivity(move: nil, exercise: nil, stand: nil, moveValue: 12,
                                        usesMoveTime: true, hasReference: false, moveBelowUnit: true)
        XCTAssertNil(WatchSnapshot.decode(try packet.encoded(), at: now))
    }

    func testStandingOnlyReferenceIsVisibleInGlanceBothRectanglesAndVoiceOver() throws {
        func snapshot(goal: Double?) throws -> WatchSnapshot {
            let source = ActivityReadings(hours: 6, hourGoal: goal)
            let packet = try XCTUnwrap(WatchSnapshot(readings: readings(Dashboard(activity: source)), access: .requested,
                                                      at: now, calendar: calendar))
            return try XCTUnwrap(WatchSnapshot.decode(try packet.encoded(), at: now))
        }
        let reference = try snapshot(goal: nil)
        let actual = try snapshot(goal: 12)
        XCTAssertEqual(reference.partialReading, "站立 50%（参考）")
        XCTAssertEqual(actual.partialReading, "站立 50%")
        let fallback = WatchComplicationTimeline(snapshot: reference, at: now, calendar: calendar)
        let system = WatchComplicationTimeline(snapshot: actual, at: now, calendar: calendar)
        let entry = try XCTUnwrap(fallback.entries.first)
        XCTAssertEqual(entry.readings?.first, "站立 50%（参考）")
        XCTAssertEqual(entry.compactRectangularText, "站立50%（参考）")
        XCTAssertEqual(system.entries.first?.compactRectangularText, "站立50%")
        XCTAssertTrue(entry.rectangularLabel.contains("活动 暂无，锻炼 暂无，站立 50%，采用参考目标"))
        XCTAssertFalse(try XCTUnwrap(system.entries.first).rectangularLabel.contains("参考"))
        XCTAssertTrue(system.requiresReload(comparedTo: fallback))
    }

    func testMixedRingSummaryKeepsTrueZeroAndTinyFractionWithoutGuessingReferenceRing() throws {
        let rings = WatchActivity(move: nil, exercise: 0, stand: 0.001, moveValue: nil,
                                  usesMoveTime: false, hasReference: true)
        let labels = try XCTUnwrap(rings.ringReadings)
        XCTAssertEqual(labels.first, "锻炼 0%（含参考）")
        XCTAssertEqual(labels.second, "站立 不足 1%")
        XCTAssertEqual(labels.compact, "锻炼0%等（含参考）")
        XCTAssertEqual(labels.spoken, "活动 暂无，锻炼 0%，站立 不足 1%，部分圆环采用参考目标")
        let missing = WatchActivity(move: nil, exercise: nil, stand: nil, moveValue: nil,
                                    usesMoveTime: false, hasReference: true)
        XCTAssertNil(missing.ringReadings)
        let steps = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: 0,
                                  updatedAt: now, schemaVersion: 2, activity: rings)
        XCTAssertEqual(steps.partialReading, "0 步")
        XCTAssertNil(steps.accessoryReadings?.spoken)
    }

    func testMissingMoveGoalDoesNotDrawZeroProgressOrRoundUpToCompletion() throws {
        let timed = ActivityReadings(usesMoveTime: true, moveMinutes: 12)
        let activity = try XCTUnwrap(WatchActivity(rings: timed.rings(energy: nil, exercise: nil)))
        XCTAssertEqual(activity.moveText, "活动 12 分钟")
        XCTAssertFalse(activity.hasProgress)
        let progress = WatchActivity(move: 0.29, exercise: Double(1).nextDown, stand: 0, moveValue: 145,
                                     usesMoveTime: false, hasReference: false)
        XCTAssertTrue(progress.hasProgress)
        XCTAssertEqual(progress.ringText, "活动 29%，锻炼 99%，站立 0%")
    }

    func testUnavailableSleepDoesNotPublishCachedZeroOrTime() throws {
        let report = RecoveryReport(newestFirst: [NightReading(seconds: 1)])
        XCTAssertEqual(report.score, 0)
        let failed = Dashboard(recovery: report, failedRecovery: [HealthMetric.sleep.id], readAt: now)
        let packet = try XCTUnwrap(WatchSnapshot(readings: readings(failed), access: .requested, at: now, calendar: calendar))
        XCTAssertEqual(packet, .clear(at: now, reason: "failed"))
        let waiting = try XCTUnwrap(WatchSnapshot(readings: readings(Dashboard(recovery: report)), access: .requested,
                                                  at: now, calendar: calendar, pending: [HealthMetric.sleep.id]))
        XCTAssertEqual(waiting, .clear(at: now, reason: "pending"))
        let display = WatchSnapshotDisplay(date: now, snapshot: waiting, calendar: calendar)
        XCTAssertNil(display.score)
        XCTAssertNil(display.summary)
        XCTAssertNil(display.readAt)
        XCTAssertNil(display.updatedAt)
    }

    func testPendingStepCountAndFailedStressDoNotHideARealZeroFromOtherSources() throws {
        let point = MetricTrend.Point(day: now, value: 40, minimum: nil, maximum: nil, series: 0)
        let stress = DailyStress(points: [point], at: now, calendar: calendar)
        XCTAssertEqual(stress.variability, 40)
        let failed = Dashboard(failedHistory: [HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue], stress: stress)
        var values = readings(failed)
        let stepID = HKQuantityTypeIdentifier.stepCount.rawValue
        values.snapshots[stepID] = MetricSnapshot(latest: .empty, today: .value(.quantity(0, .steps)))
        let zero = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar))
        XCTAssertEqual(zero.steps, 0)
        XCTAssertNil(zero.dailyHRV)
        XCTAssertNil(zero.emptyReason)
        XCTAssertEqual(zero.accessoryReadings?.summary, "0 步")
        let waiting = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar,
                                                  pending: [stepID]))
        XCTAssertNil(waiting.steps)
        XCTAssertFalse(waiting.isVisible(at: now, calendar: calendar))
    }

    func testSmallPositiveReadingsRemainDistinctFromZeroAndMissing() {
        let activity = WatchActivity(move: 0.0004, exercise: 0, stand: nil, moveValue: 0, usesMoveTime: false, hasReference: true)
        XCTAssertEqual(activity.moveText, "活动不足 1 千卡")
        XCTAssertEqual(activity.ringText, "活动 不足 1%，锻炼 0%，站立 暂无")
        var packet = WatchSnapshot.clear(at: now)
        XCTAssertNil(packet.dailyHRVText)
        packet.dailyHRV = 0.04
        XCTAssertEqual(packet.dailyHRVText, "心率变异性日均不足 0.1 毫秒")
        XCTAssertEqual(packet.accessoryReadings?.summary, packet.dailyHRVText)
        packet.dailyHRV = 40.24
        XCTAssertEqual(packet.partialReading, "心率变异性日均 40.2 毫秒")
    }

    func testInvalidOrEmptyActivityCannotReplaceEarlierGoodPacket() throws {
        let invalid: [Double?] = [nil, -0.01, 1.01]
        for fraction in invalid {
            var packet = WatchSnapshot.clear(at: now.addingTimeInterval(1))
            packet.activity = WatchActivity(move: fraction, exercise: nil, stand: nil, moveValue: nil,
                                            usesMoveTime: false, hasReference: false)
            XCTAssertNil(WatchSnapshot.decode(try packet.encoded(), newerThan: full, at: now))
        }
    }

    func testGoalRepublishRequiresBothPartsOfTheCurrentRevision() {
        var gate = WatchSnapshotGate()
        XCTAssertFalse(gate.finishMetrics(currentRevision: 1))
        XCTAssertFalse(gate.isReady(revision: 1))
        XCTAssertTrue(gate.finishDashboard(revision: 1))
        XCTAssertTrue(gate.isReady(revision: 1))
        XCTAssertFalse(gate.isReady(revision: 2))
        XCTAssertFalse(gate.finishDashboard(revision: 2))
        XCTAssertFalse(gate.isReady(revision: 2))
        XCTAssertTrue(gate.finishMetrics(currentRevision: 2))
        XCTAssertTrue(gate.isReady(revision: 2))
    }

    func testPendingSyncKeepsRecordsAccessibleAndNewReadingsDoNotStealSelection() {
        XCTAssertEqual(WatchPage.pages(hasReadings: false), [.recovery, .records])
        XCTAssertEqual(WatchPage.pages(hasReadings: true), [.recovery, .sleep, .today, .records])
        for page in WatchPage.allCases {
            XCTAssertEqual(page.selection(hasReadings: true), page)
            XCTAssertEqual(page.selection(hasReadings: false), page == .records ? .records : .recovery)
        }
    }
}
