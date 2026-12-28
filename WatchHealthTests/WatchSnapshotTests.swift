import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class WatchSnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 43200)

    private func snapshot(score: Int? = 86, state: DailyState? = .steady,
                          minutes: Int? = 425, steps: Int? = 1234) -> WatchSnapshot {
        WatchSnapshot(recoveryScore: score, state: state, sleepMinutes: minutes, steps: steps, updatedAt: now)
    }

    func testWatchSnapshotRoundTripCarriesOnlySummaryFields() throws {
        let original = snapshot(state: .elevated)
        let data = try original.encoded()
        let object = try JSONSerialization.jsonObject(with: data)
        let fields = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["recoveryScore", "state", "sleepMinutes", "steps", "updatedAt"]))
        XCTAssertEqual(WatchSnapshot.decode(data), original)
    }

    func testWatchV1WireFixtureUsesChineseStateAndReferenceDateSeconds() throws {
        let timestamp = Date(timeIntervalSinceReferenceDate: 123.5)
        let fixture = #"{"updatedAt":123.5,"state":"压力很高","sleepMinutes":45,"recoveryScore":0,"steps":12,"extra":1}"#
        let decoded = try XCTUnwrap(WatchSnapshot.decode(Data(fixture.utf8), at: timestamp))
        XCTAssertEqual(WatchSnapshot.key, "WatchHealth.snapshot.v1")
        XCTAssertEqual(decoded, WatchSnapshot(recoveryScore: 0, state: .high, sleepMinutes: 45, steps: 12, updatedAt: timestamp))
        let object = try JSONSerialization.jsonObject(with: decoded.encoded())
        let fields = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(fields["state"] as? String, "压力很高")
        XCTAssertEqual(fields["updatedAt"] as? Double, 123.5)
        XCTAssertEqual(fields["recoveryScore"] as? Int, 0)
        XCTAssertNil(fields["extra"])
    }

    func testExplicitNullsAndOmittedFieldsBothClearThePreviousWatchSnapshot() throws {
        let timestamp = Date(timeIntervalSinceReferenceDate: 600)
        let fixtures = [
            #"{"updatedAt":600}"#,
            #"{"updatedAt":600,"recoveryScore":null,"state":null,"sleepMinutes":null,"steps":null}"#
        ]
        for fixture in fixtures {
            let decoded = try XCTUnwrap(WatchSnapshot.decode(Data(fixture.utf8), newerThan: snapshot(), at: timestamp))
            XCTAssertEqual(decoded, WatchSnapshot.empty(at: timestamp))
            let display = WatchSnapshotDisplay(date: timestamp, snapshot: decoded)
            XCTAssertEqual(display.notice, .empty)
            XCTAssertNil(display.score)
            XCTAssertNil(display.updatedAt)
            let object = try JSONSerialization.jsonObject(with: decoded.encoded())
            let fields = try XCTUnwrap(object as? [String: Any])
            XCTAssertEqual(Set(fields.keys), Set(["updatedAt"]))
        }
    }

    func testInvalidWireFieldsRejectTheEntireSnapshotInsteadOfProducingAnEmptyUpdate() {
        let timestamp = Date(timeIntervalSinceReferenceDate: 600)
        let fixtures = [
            #"{"updatedAt":null,"steps":5}"#,
            #"{"updatedAt":"600","steps":5}"#,
            #"{"updatedAt":600,"state":"未知档位","steps":5}"#,
            #"{"updatedAt":600,"recoveryScore":72.5,"steps":5}"#,
            #"{"updatedAt":600,"sleepMinutes":[],"steps":5}"#,
            #"{"updatedAt":600,"steps":"5"}"#
        ]
        for fixture in fixtures {
            XCTAssertNil(WatchSnapshot.decode(Data(fixture.utf8), newerThan: snapshot(), at: timestamp), fixture)
        }
    }

    func testMissingReadingsStayDistinctFromZeroAfterDecoding() throws {
        let partial = snapshot(score: nil, state: nil, minutes: nil, steps: 0)
        let data = try partial.encoded()
        let decoded = try XCTUnwrap(WatchSnapshot.decode(data))
        XCTAssertNil(decoded.recoveryScore)
        XCTAssertNil(decoded.state)
        XCTAssertNil(decoded.sleepMinutes)
        XCTAssertEqual(decoded.steps, 0)
        XCTAssertTrue(decoded.isVisible(at: now))
        let zero = snapshot(score: 0, state: nil, minutes: nil, steps: nil)
        XCTAssertTrue(zero.isVisible(at: now))
        XCTAssertEqual(WatchSnapshot.decode(try zero.encoded()), zero)
    }

    func testCorruptOrOutOfRangeWatchPayloadIsRejected() throws {
        XCTAssertNil(WatchSnapshot.decode(Data([0xff])))
        XCTAssertNil(WatchSnapshot.decode(Data("{}".utf8)))
        for invalid in [snapshot(score: -1), snapshot(score: 101), snapshot(minutes: -1), snapshot(steps: -1)] {
            XCTAssertNil(WatchSnapshot.decode(try invalid.encoded()))
        }
        let maximum = snapshot(score: 100)
        XCTAssertEqual(WatchSnapshot.decode(try maximum.encoded()), maximum)
    }

    func testNewEmptySnapshotClearsOldScoresAndRejectsDelayedContext() throws {
        let previous = snapshot()
        let clear = WatchSnapshot.empty(at: now.addingTimeInterval(1))
        let data = try clear.encoded()
        let replacement = try XCTUnwrap(WatchSnapshot.decode(data, newerThan: previous))
        XCTAssertEqual(replacement, clear)
        XCTAssertFalse(replacement.isVisible(at: now))
        XCTAssertNil(WatchSnapshot.decode(try previous.encoded(), newerThan: replacement))
        XCTAssertNil(WatchSnapshot.decode(try clear.encoded(), newerThan: replacement))
    }

    func testEqualTimestampCannotClearReadingsButNewerStateOnlyPayloadReplacesThem() throws {
        let prior = snapshot()
        let clear = WatchSnapshot.empty(at: now)
        XCTAssertNil(WatchSnapshot.decode(try clear.encoded(), newerThan: prior, at: now))
        let later = now.addingTimeInterval(0.125)
        let incoming = WatchSnapshot(recoveryScore: nil, state: .great, sleepMinutes: nil, steps: nil, updatedAt: later)
        let accepted = try XCTUnwrap(WatchSnapshot.decode(try incoming.encoded(), newerThan: prior, at: later))
        XCTAssertEqual(accepted, incoming)
        let display = WatchSnapshotDisplay(date: later, snapshot: accepted)
        XCTAssertNil(display.notice)
        XCTAssertEqual(display.updatedAt, later)
        XCTAssertEqual(display.scoreText, "暂无恢复分")
        XCTAssertNil(WatchSnapshot.decode(try prior.encoded(), newerThan: accepted, at: later))
    }

    func testWatchStateTextUsesPhoneLevelsWithoutInferringFromScore() {
        let levels: [(DailyState?, String)] = [(.great, "状态很棒"), (.steady, "状态平稳"),
                                              (.elevated, "压力偏高"), (.high, "压力很高"), (nil, "暂未评估")]
        for (level, text) in levels {
            XCTAssertEqual(snapshot(score: 100, state: level).stateText, text)
        }
    }

    func testWatchSleepTextKeepsMinuteBoundariesAndMissingValue() {
        XCTAssertEqual(snapshot(minutes: nil).sleepText, "—")
        XCTAssertEqual(snapshot(minutes: 0).sleepText, "不足1分钟")
        XCTAssertEqual(snapshot(minutes: 59).sleepText, "59分钟")
        XCTAssertEqual(snapshot(minutes: 60).sleepText, "1小时")
        XCTAssertEqual(snapshot(minutes: 425).sleepText, "7小时5分")
    }

    func testWatchSnapshotExpiresAtLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let midnight = now.addingTimeInterval(4 * 3600)
        XCTAssertTrue(snapshot().isVisible(at: midnight.addingTimeInterval(-1), calendar: calendar))
        XCTAssertFalse(snapshot().isVisible(at: midnight, calendar: calendar))
    }

    func testWatchDisplayDistinguishesWaitingEmptyAndPartialReadings() {
        let waiting = WatchSnapshotDisplay(date: now)
        XCTAssertEqual(waiting.notice, .waiting)
        XCTAssertEqual(waiting.scoreText, "等待手机同步")
        XCTAssertEqual(waiting.compactText, "待同步")
        XCTAssertEqual(WatchSnapshotDisplay.timeline(snapshot: nil, at: now), [waiting])

        let empty = WatchSnapshotDisplay(date: now, snapshot: .empty(at: now))
        XCTAssertEqual(empty.notice, .empty)
        XCTAssertEqual(empty.scoreText, "今日暂无数据")
        XCTAssertNil(empty.updatedAt)
        let partial = WatchSnapshotDisplay(date: now, snapshot: snapshot(score: nil, state: nil, minutes: nil, steps: 0))
        XCTAssertNil(partial.notice)
        XCTAssertEqual(partial.scoreText, "暂无恢复分")
        XCTAssertEqual(partial.updatedAt, now)
        let zero = WatchSnapshotDisplay(date: now, snapshot: snapshot(score: 0))
        XCTAssertEqual(zero.scoreText, "恢复分 0")
        XCTAssertEqual(zero.compactText, "0")
    }

    func testComplicationTimelineExpiresWithoutLeakingOldScoreOnShortDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10)))
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 11)))
        let original = WatchSnapshot(recoveryScore: 87, state: .great, sleepMinutes: 420, steps: 0, updatedAt: start)
        let entries = WatchSnapshotDisplay.timeline(snapshot: original, at: start, calendar: calendar)
        XCTAssertEqual(entries.map(\.date), [start, midnight])
        XCTAssertEqual(midnight.timeIntervalSince(start), 23 * 3600)
        XCTAssertEqual(entries.first?.scoreText, "恢复分 87")
        let expired = try XCTUnwrap(entries.last)
        XCTAssertEqual(expired.notice, .expired)
        XCTAssertEqual(expired.scoreText, "数据已过期")
        XCTAssertEqual(expired.compactText, "已过期")
        XCTAssertNil(expired.score)
        XCTAssertNil(expired.updatedAt)
        XCTAssertEqual(WatchSnapshotDisplay.timeline(snapshot: original, at: midnight, calendar: calendar), [expired])
    }

    func testComplicationWaitsForLocalMidnightWhenPhoneClockIsSlightlyAhead() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midnight = Date(timeIntervalSince1970: 86400)
        let before = midnight.addingTimeInterval(-60)
        let nextDay = midnight.addingTimeInterval(86400)
        let incoming = WatchSnapshot(recoveryScore: 72, state: .steady, sleepMinutes: 390, steps: 0,
                                     updatedAt: midnight.addingTimeInterval(60))
        let accepted = try XCTUnwrap(WatchSnapshot.decode(try incoming.encoded(), at: before))
        let entries = WatchSnapshotDisplay.timeline(snapshot: accepted, at: before, calendar: calendar)
        XCTAssertEqual(entries.map(\.date), [before, midnight, nextDay])
        XCTAssertEqual(entries.map(\.notice), [.waiting, nil, .expired])
        XCTAssertEqual(entries.map(\.score), [nil, 72, nil])
        XCTAssertNil(entries.first?.updatedAt)
        let tooEarly = midnight.addingTimeInterval(-301)
        XCTAssertEqual(WatchSnapshotDisplay.timeline(snapshot: incoming, at: tooEarly, calendar: calendar),
                       [WatchSnapshotDisplay(date: tooEarly)])
    }

    func testEmptyWatchTimelineAtClockToleranceExpiresAfterTheLongLocalDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 3)))
        let end = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 4)))
        let before = start.addingTimeInterval(-300)
        let data = try WatchSnapshot.empty(at: start).encoded()
        let accepted = try XCTUnwrap(WatchSnapshot.decode(data, at: before))
        let entries = WatchSnapshotDisplay.timeline(snapshot: accepted, at: before, calendar: calendar)
        XCTAssertEqual(end.timeIntervalSince(start), 25 * 3600)
        XCTAssertEqual(entries.map(\.date), [before, start, end])
        XCTAssertEqual(entries.map(\.notice), [.waiting, .empty, .expired])
        XCTAssertTrue(entries.allSatisfy { $0.score == nil && $0.updatedAt == nil })
        XCTAssertNil(WatchSnapshot.decode(data, at: before.addingTimeInterval(-0.125)))
    }

    func testIncorrectFutureTimeCannotBlockAValidSnapshotAfterClockCorrection() throws {
        let future = WatchSnapshot.empty(at: now.addingTimeInterval(301))
        let near = WatchSnapshot.empty(at: now.addingTimeInterval(300))
        XCTAssertNil(WatchSnapshot.decode(try future.encoded(), at: now))
        XCTAssertEqual(WatchSnapshot.decode(try near.encoded(), at: now), near)
        let current = snapshot()
        let data = try current.encoded()
        XCTAssertNil(WatchSnapshot.decode(data, at: Date(timeIntervalSinceReferenceDate: .nan)))
        XCTAssertEqual(WatchSnapshot.decode(data, newerThan: future, at: now), current)
        XCTAssertNil(WatchSnapshot.decode(data, newerThan: near, at: now))
    }

    func testWatchSendGatePublishesOnceRegardlessOfWhichReadFinishesFirst() {
        var dashboardFirst = WatchSnapshotGate()
        XCTAssertFalse(dashboardFirst.finishDashboard(revision: 3))
        XCTAssertTrue(dashboardFirst.finishMetrics(currentRevision: 3))
        XCTAssertFalse(dashboardFirst.finishMetrics(currentRevision: 3))
        XCTAssertFalse(dashboardFirst.finishDashboard(revision: 3))

        var metricsFirst = WatchSnapshotGate()
        XCTAssertFalse(metricsFirst.finishMetrics(currentRevision: 3))
        XCTAssertTrue(metricsFirst.finishDashboard(revision: 3))
        XCTAssertFalse(metricsFirst.finishDashboard(revision: 3))
    }

    func testWatchSendGateWaitsForInvalidatedReportAndAcceptsObserverRevision() {
        var gate = WatchSnapshotGate()
        XCTAssertFalse(gate.finishDashboard(revision: 2))
        XCTAssertFalse(gate.finishMetrics(currentRevision: 4))
        XCTAssertFalse(gate.finishDashboard(revision: 3))
        XCTAssertTrue(gate.finishDashboard(revision: 4))
        XCTAssertTrue(gate.finishDashboard(revision: 5))
        XCTAssertFalse(gate.finishDashboard(revision: 4))
        gate = WatchSnapshotGate()
        XCTAssertFalse(gate.finishDashboard(revision: 6))
        XCTAssertTrue(gate.finishMetrics(currentRevision: 6))
    }

    func testPhoneSnapshotUsesDashboardScoreAndTodayQuantities() throws {
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        let point = MetricTrend.Point(day: now.addingTimeInterval(-86400), value: 60,
                                      minimum: nil, maximum: nil, series: 0)
        let history = MetricHistory(points: [point], at: now, calendar: .current)
        let report = RecoveryReport(newestFirst: [NightReading(hrv: 55, seconds: 25259), NightReading(hrv: 50)])
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now), access: .requested)
        readings.dashboard = Dashboard(recovery: report, history: [resting: history])
        readings.snapshots[resting] = MetricSnapshot(latest: .empty, today: .value(.quantity(60, .perMinute)))
        readings.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(
            latest: .empty, today: .value(.quantity(1234.7, .steps)))
        let result = try XCTUnwrap(WatchSnapshot(readings: readings, access: .requested, at: now))
        XCTAssertEqual(result.recoveryScore, 86)
        XCTAssertEqual(result.state, .great)
        XCTAssertEqual(result.sleepMinutes, 420)
        XCTAssertEqual(result.steps, 1235)
        XCTAssertEqual(result.updatedAt, now)
    }

    func testOngoingSubminuteSleepRemainsVisibleWithoutPrematureWatchScores() throws {
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        let point = MetricTrend.Point(day: now.addingTimeInterval(-86400), value: 60,
                                      minimum: nil, maximum: nil, series: 0)
        let history = MetricHistory(points: [point], at: now, calendar: .current)
        let night = NightReading(hrv: 55, seconds: 59, isOngoing: true)
        let report = RecoveryReport(newestFirst: [night, NightReading(hrv: 50)])
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now), access: .requested)
        readings.dashboard = Dashboard(recovery: report, history: [resting: history])
        readings.snapshots[resting] = MetricSnapshot(latest: .empty, today: .value(.quantity(60, .perMinute)))
        readings.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = MetricSnapshot(latest: .empty, today: .failed)
        let result = try XCTUnwrap(WatchSnapshot(readings: readings, access: .requested, at: now))
        XCTAssertNil(result.recoveryScore)
        XCTAssertNil(result.state)
        XCTAssertNil(result.steps)
        XCTAssertEqual(result.sleepMinutes, 0)
        XCTAssertEqual(result.sleepText, "不足1分钟")
        XCTAssertTrue(result.isVisible(at: now))
    }

    func testWatchStepConversionRejectsInvalidQuantitiesAndStaleLocalDayContext() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let steps = HKQuantityTypeIdentifier.stepCount.rawValue
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now, calendar: calendar), access: .requested)
        readings.dashboard = Dashboard()
        readings.snapshots[HKQuantityTypeIdentifier.restingHeartRate.rawValue] = MetricSnapshot(latest: .empty, today: .empty)
        let cases: [(Double, Int?)] = [(-1, nil), (.nan, nil), (.infinity, nil), (.greatestFiniteMagnitude, nil),
                                       (0, 0), (0.49, 0), (0.5, 1)]
        for (quantity, expected) in cases {
            readings.snapshots[steps] = MetricSnapshot(latest: .empty, today: .value(.quantity(quantity, .steps)))
            let result = try XCTUnwrap(WatchSnapshot(readings: readings, access: .requested, at: now, calendar: calendar))
            XCTAssertEqual(result.steps, expected, "步数输入：\(quantity)")
            XCTAssertEqual(result.isVisible(at: now, calendar: calendar), expected != nil)
        }
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        XCTAssertNil(WatchSnapshot(readings: readings, access: .requested, at: now, calendar: calendar))
    }

    func testPhoneSnapshotWaitsForBothReadsAndRejectsStaleOrUnauthorizedDashboard() {
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now), access: .requested)
        readings.dashboard = Dashboard()
        let missing = MetricSnapshot(latest: .empty, today: .empty)
        readings.snapshots[HKQuantityTypeIdentifier.restingHeartRate.rawValue] = missing
        XCTAssertNil(WatchSnapshot(readings: readings, access: .requested, at: now))
        readings.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = missing
        XCTAssertEqual(WatchSnapshot(readings: readings, access: .requested, at: now), WatchSnapshot.empty(at: now))
        XCTAssertNil(WatchSnapshot(readings: readings, access: .failed, at: now))
        XCTAssertNil(WatchSnapshot(readings: readings, access: .requested, at: now.addingTimeInterval(86400)))
        readings.dashboard = nil
        XCTAssertNil(WatchSnapshot(readings: readings, access: .requested, at: now))
    }
}
