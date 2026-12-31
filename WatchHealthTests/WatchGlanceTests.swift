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

    func testMissingCurrentNightCannotUseOnlyScorableHistoryAsTodaysScore() throws {
        let report = RecoveryReport(newestFirst: [NightReading()], sleepSummaries: [previousNight])
        let history = SleepData(summaries: report.recentSleep)
        XCTAssertNotNil(history.score(goal: SleepGoal(), calendar: calendar))
        var values = readings(Dashboard(recovery: report))
        values.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .value(.quantity(123, .steps)))
        let packet = try XCTUnwrap(WatchSnapshot(readings: values, access: .requested, at: now, calendar: calendar))
        XCTAssertNil(packet.sleepScore)
        XCTAssertNil(packet.sleepMinutes)
        XCTAssertEqual(packet.accessoryReadings?.summary, "123 步")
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
