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

    func testWatchDisplayTextNeverAddsWireKeysForAnyCombinationOfMissingValues() throws {
        for mask in 0..<16 {
            let value = snapshot(score: mask & 1 == 0 ? nil : 0, state: mask & 2 == 0 ? nil : .steady,
                                 minutes: mask & 4 == 0 ? nil : 0, steps: mask & 8 == 0 ? nil : 0)
            let data = try value.encoded()
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var expected: Set<String> = ["updatedAt"]
            if value.recoveryScore != nil { expected.insert("recoveryScore") }
            if value.state != nil { expected.insert("state") }
            if value.sleepMinutes != nil { expected.insert("sleepMinutes") }
            if value.steps != nil { expected.insert("steps") }
            XCTAssertEqual(Set(fields.keys), expected)
            XCTAssertEqual(WatchSnapshot.decode(data, at: now), value)
            let display = WatchSnapshotDisplay(date: now, snapshot: value)
            XCTAssertEqual(display.notice == .empty, mask == 0)
            XCTAssertEqual(display.updatedAt, mask == 0 ? nil : now)
            XCTAssertEqual(display.score, value.recoveryScore)
        }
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
        XCTAssertEqual(snapshot(minutes: nil).sleepText, "暂无记录")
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
        XCTAssertEqual(empty.compactText, "无数据")
        XCTAssertNil(empty.updatedAt)
        let partial = WatchSnapshotDisplay(date: now, snapshot: snapshot(score: nil, state: nil, minutes: nil, steps: 0))
        XCTAssertNil(partial.notice)
        XCTAssertEqual(partial.scoreText, "暂无恢复分")
        XCTAssertEqual(partial.compactText, "暂无分")
        XCTAssertEqual(partial.updatedAt, now)
        let zero = WatchSnapshotDisplay(date: now, snapshot: snapshot(score: 0))
        XCTAssertEqual(zero.scoreText, "恢复分 0")
        XCTAssertEqual(zero.compactText, "0")
    }

    func testSmallWatchKeepsThreeDigitScoreSixDigitStepsAndSleepUnits() {
        let value = snapshot(score: 100, state: nil, minutes: 659, steps: 123456)
        let display = WatchSnapshotDisplay(date: now, snapshot: value)
        XCTAssertEqual(value.stateText, "暂未评估")
        XCTAssertEqual(value.sleepText, "10小时59分")
        XCTAssertEqual(value.stepsText, "123456 步")
        XCTAssertEqual(display.compactText, "100")
        XCTAssertEqual(display.compactInlineText, "恢复 100")
        XCTAssertEqual(display.complicationLabel, "恢复分 100，绿区 · 黄金恢复")
        XCTAssertEqual(display.updatedAt, now)
    }

    func testCompactScoreKeepsAllDigitsAndNeverReusesThemAfterExpiry() {
        for score in 0...100 {
            let value = snapshot(score: score, state: nil, minutes: nil, steps: nil)
            let display = WatchSnapshotDisplay(date: now, snapshot: value)
            XCTAssertEqual(display.compactText, String(score))
            XCTAssertTrue(display.compactInlineText.hasSuffix(" \(score)"))
            XCTAssertEqual(display.complicationLabel, "恢复分 \(score)，\(value.recoveryText)")
            XCTAssertEqual(display.updatedAt, now)
            let expired = WatchSnapshotDisplay(date: now.addingTimeInterval(2 * 86400), snapshot: value)
            XCTAssertEqual(expired.compactText, "已过期")
            XCTAssertNil(expired.updatedAt)
        }
    }

    func testComplicationHintsAndShortLabelsDistinguishEmptyPartialAndZero() {
        let waiting = WatchSnapshotDisplay(date: now)
        let empty = WatchSnapshotDisplay(date: now, snapshot: .empty(at: now))
        let stepsOnly = snapshot(score: nil, state: nil, minutes: nil, steps: 0)
        let partial = WatchSnapshotDisplay(date: now, snapshot: stepsOnly)
        let zero = WatchSnapshotDisplay(date: now, snapshot: snapshot(score: 0, steps: nil))
        XCTAssertEqual(stepsOnly.stepsText, "0 步")
        XCTAssertEqual(snapshot(steps: nil).stepsText, "暂无记录")
        XCTAssertEqual([waiting, empty, partial, zero].map(\.compactInlineText), ["待同步", "无数据", "暂无恢复分", "恢复 0"])
        XCTAssertEqual(waiting.notice?.complicationHint, "请打开手机应用")
        XCTAssertEqual(empty.notice?.complicationHint, "请检查健康记录")
        XCTAssertTrue(waiting.complicationLabel.contains("配对手机"))
        XCTAssertTrue(empty.complicationLabel.contains("读取权限"))
        XCTAssertEqual(partial.complicationLabel, "暂无恢复分")
        XCTAssertEqual(zero.complicationLabel, "恢复分 0，红区 · 恢复不足")
    }

    func testChangingWatchTimeZoneExpiresAllVisibleAndSpokenScoreDetailsAtLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midnight = Date(timeIntervalSince1970: 16 * 3600)
        let previous = WatchSnapshot(recoveryScore: 91, state: .great, sleepMinutes: 419, steps: 3200,
                                     updatedAt: midnight.addingTimeInterval(-1))
        XCTAssertEqual(WatchSnapshotDisplay(date: midnight, snapshot: previous, calendar: calendar).score, 91)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let entries = WatchSnapshotDisplay.timeline(snapshot: previous, at: previous.updatedAt, calendar: calendar)
        XCTAssertEqual(entries.map(\.date), [previous.updatedAt, midnight])
        let expired = try XCTUnwrap(entries.last)
        XCTAssertEqual(expired.notice, .expired)
        XCTAssertNil(expired.score)
        XCTAssertNil(expired.updatedAt)
        XCTAssertEqual(expired.compactInlineText, "已过期")
        XCTAssertEqual(expired.notice?.complicationHint, "请用手机刷新")
        XCTAssertEqual(expired.complicationLabel, "数据已过期。手表本地日期已变。请在手机上刷新“今日”。")
        XCTAssertEqual(WatchSnapshotDisplay.timeline(snapshot: previous, at: midnight, calendar: calendar), [expired])
        let clear = WatchSnapshot.empty(at: midnight)
        XCTAssertEqual(WatchSnapshotDisplay(date: midnight, snapshot: clear, calendar: calendar).notice, .empty)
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

    func testBackgroundWaitBacksOffAndStopsAtDeadlineForActivationOrContent() {
        for activating in [true, false] {
            var elapsed = Duration.zero
            var waits: [Duration] = []
            for _ in 0..<20 {
                let step = WatchReceiveWait(elapsed: elapsed, activating: activating, pending: !activating, cancelled: false)
                guard case .wait(let delay) = step else { break }
                waits.append(delay)
                elapsed += delay
            }
            XCTAssertEqual(waits.first, .milliseconds(100))
            XCTAssertTrue(waits.contains(.milliseconds(500)))
            XCTAssertLessThan(waits.count, 15)
            XCTAssertEqual(elapsed, .seconds(4))
            XCTAssertEqual(WatchReceiveWait(elapsed: elapsed, activating: activating, pending: !activating, cancelled: false), .timedOut)
        }
    }

    func testBackgroundWaitChangesDelayAtExactBoundariesAndClipsLastPoll() {
        let cases: [(Int, Int)] = [(199, 100), (200, 250), (999, 250), (1000, 500), (3500, 500), (3999, 1)]
        for (elapsed, delay) in cases {
            let step = WatchReceiveWait(elapsed: .milliseconds(elapsed), activating: false, pending: true, cancelled: false)
            XCTAssertEqual(step, .wait(.milliseconds(delay)))
        }
        XCTAssertEqual(WatchReceiveWait(elapsed: .seconds(4), activating: false, pending: false, cancelled: false), .finished)
        XCTAssertEqual(WatchReceiveWait(elapsed: .seconds(4), activating: true, pending: false, cancelled: true), .cancelled)
    }

    func testBackgroundWaitHonorsCancellationAndAllowsLateDeliveryOnlyOnce() throws {
        XCTAssertEqual(WatchReceiveWait(elapsed: .zero, activating: true, pending: true, cancelled: true), .cancelled)
        XCTAssertEqual(WatchReceiveWait(elapsed: .seconds(1), activating: false, pending: false, cancelled: false), .finished)
        XCTAssertEqual(WatchReceiveWait(elapsed: .seconds(5), activating: false, pending: true, cancelled: false), .timedOut)
        let later = now.addingTimeInterval(5)
        let incoming = try WatchSnapshot.empty(at: later).encoded()
        let accepted = try XCTUnwrap(WatchSnapshot.decode(incoming, newerThan: snapshot(), at: later))
        XCTAssertNil(WatchSnapshot.decode(incoming, newerThan: accepted, at: later))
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
        XCTAssertFalse(gate.finishDashboard(revision: 5))
        XCTAssertFalse(gate.finishDashboard(revision: 4))
        XCTAssertTrue(gate.finishMetrics(currentRevision: 5))
        XCTAssertFalse(gate.finishMetrics(currentRevision: 5))
        gate = WatchSnapshotGate()
        XCTAssertFalse(gate.finishDashboard(revision: 6))
        XCTAssertTrue(gate.finishMetrics(currentRevision: 6))
    }

    func testObserverMustPairNewDependenciesWithTheSameDashboardRevision() throws {
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now), access: .requested)
        readings.dashboard = Dashboard()
        let steps = HKQuantityTypeIdentifier.stepCount.rawValue
        readings.snapshots[steps] = MetricSnapshot(latest: .empty, today: .value(.quantity(100, .steps)))
        readings.snapshots[HKQuantityTypeIdentifier.restingHeartRate.rawValue] = MetricSnapshot(latest: .empty, today: .empty)
        var gate = WatchSnapshotGate()
        XCTAssertFalse(gate.finishMetrics(currentRevision: 1))
        XCTAssertTrue(gate.finishDashboard(revision: 1))
        XCTAssertEqual(WatchSnapshot(readings: readings, access: .requested, at: now)?.steps, 100)
        XCTAssertFalse(gate.finishDashboard(revision: 2))
        XCTAssertFalse(gate.finishDashboard(revision: 3))
        XCTAssertFalse(gate.finishMetrics(currentRevision: 2))
        readings.snapshots[steps] = MetricSnapshot(latest: .empty, today: .value(.quantity(500, .steps)))
        XCTAssertTrue(gate.finishMetrics(currentRevision: 3))
        let latest = try XCTUnwrap(WatchSnapshot(readings: readings, access: .requested, at: now))
        XCTAssertEqual(latest.steps, 500)
        XCTAssertFalse(gate.finishMetrics(currentRevision: 4))
        XCTAssertFalse(gate.finishDashboard(revision: 3))
        XCTAssertTrue(gate.finishDashboard(revision: 4))
        XCTAssertFalse(gate.finishDashboard(revision: 4))
    }

    func testClearingAfterSmallClockRollbackWaitsForStrictlyLaterTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let previous = snapshot()
        for seconds in [0.0, 120, 300] {
            let earlier = now.addingTimeInterval(-seconds)
            let clear = WatchSnapshot.empty(at: earlier)
            XCTAssertEqual(WatchPublication(clear, after: previous, observer: false, at: earlier, calendar: calendar), .wait(seconds))
            XCTAssertEqual(WatchPublication(clear, after: previous, observer: false, at: now, calendar: calendar), .wait(0))
            let later = now.addingTimeInterval(1)
            let result = WatchPublication(clear, after: previous, observer: false, at: later, calendar: calendar)
            XCTAssertEqual(result, .send(.empty(at: later)))
            let accepted = WatchSnapshot.decode(try WatchSnapshot.empty(at: later).encoded(), newerThan: previous, at: later)
            XCTAssertEqual(accepted, .empty(at: later))
        }
        let corrected = now.addingTimeInterval(-301)
        let clear = WatchSnapshot.empty(at: corrected)
        XCTAssertEqual(WatchPublication(clear, after: previous, observer: false, at: corrected), .send(clear))
    }

    func testNewReadingsCanReplaceWaitingClearWithoutPromotingTheOldPacket() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let earlier = now.addingTimeInterval(-120)
        let clear = WatchSnapshot.empty(at: earlier)
        let previous = snapshot(steps: 100)
        XCTAssertEqual(WatchPublication(clear, after: previous, observer: true, at: earlier, calendar: calendar), .wait(120))
        let latest = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: 500, updatedAt: earlier)
        let later = now.addingTimeInterval(2)
        let result = WatchPublication(latest, after: previous, observer: true, at: later, calendar: calendar)
        guard case .send(let packet) = result else { return XCTFail("应发送最新读数") }
        XCTAssertEqual(packet.updatedAt, later)
        XCTAssertEqual(packet.steps, 500)
        XCTAssertNil(WatchSnapshot.decode(try clear.encoded(), newerThan: packet, at: later))
    }

    func testOnlyUnchangedSameDayObserverIsSuppressed() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let previous = WatchSnapshot.empty(at: now.addingTimeInterval(-10))
        let current = WatchSnapshot.empty(at: now)
        XCTAssertEqual(WatchPublication(current, after: previous, observer: true, at: now, calendar: calendar), .skip)
        XCTAssertEqual(WatchPublication(current, after: previous, observer: false, at: now, calendar: calendar), .send(current))
        let populated = snapshot()
        let later = now.addingTimeInterval(30)
        let same = WatchSnapshot(recoveryScore: 86, state: .steady, sleepMinutes: 425, steps: 1234, updatedAt: later)
        XCTAssertEqual(WatchPublication(same, after: populated, observer: true, at: later, calendar: calendar), .skip)
        XCTAssertEqual(WatchPublication(same, after: populated, observer: false, at: later, calendar: calendar), .send(same))
        let clear = WatchSnapshot.empty(at: later)
        XCTAssertEqual(WatchPublication(clear, after: populated, observer: true, at: later, calendar: calendar), .send(clear))
        let tomorrow = now.addingTimeInterval(86400)
        let next = WatchSnapshot.empty(at: tomorrow)
        XCTAssertEqual(WatchPublication(next, after: current, observer: true, at: tomorrow, calendar: calendar), .send(next))
        XCTAssertEqual(WatchPublication(current, after: previous, observer: false, at: tomorrow, calendar: calendar), .skip)
    }

    func testObserverPublishesEverySingleFieldChangeIncludingZeroAndClearing() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let previous = snapshot()
        let later = now.addingTimeInterval(1)
        let changes = [
            snapshot(score: 0), snapshot(state: .high), snapshot(minutes: 0), snapshot(steps: 0),
            snapshot(score: nil), snapshot(state: nil), snapshot(minutes: nil), snapshot(steps: nil)
        ]
        for changed in changes {
            let next = WatchSnapshot(recoveryScore: changed.recoveryScore, state: changed.state,
                                     sleepMinutes: changed.sleepMinutes, steps: changed.steps, updatedAt: later)
            XCTAssertEqual(WatchPublication(next, after: previous, observer: true, at: later, calendar: calendar), .send(next))
            XCTAssertEqual(WatchSnapshot.decode(try next.encoded(), newerThan: previous, at: later), next)
            XCTAssertEqual(WatchPublication(next, after: next, observer: true, at: later, calendar: calendar), .skip)
        }
    }

    func testUnchangedObserverAfterRollbackCancelsQueuedClearEvenWhenItIsDeduplicated() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let previous = snapshot()
        var queue = WatchPublicationQueue()
        queue.replace(previous)
        XCTAssertEqual(queue.next(after: nil, at: now, calendar: calendar), .send(previous))
        XCTAssertNil(queue.finish(.send(previous), replacing: nil, water: .skip, replacingWater: nil,
                                  at: now, calendar: calendar))
        let rollback = now.addingTimeInterval(-120)
        queue.replace(.empty(at: rollback))
        XCTAssertEqual(queue.next(after: previous, at: rollback, calendar: calendar), .wait(120))
        let restored = WatchSnapshot(recoveryScore: 86, state: .steady, sleepMinutes: 425, steps: 1234,
                                     updatedAt: rollback.addingTimeInterval(1))
        queue.replace(restored)
        XCTAssertEqual(queue.next(after: previous, at: restored.updatedAt, calendar: calendar), .skip)
        let later = now.addingTimeInterval(1)
        XCTAssertEqual(queue.next(after: previous, at: later, calendar: calendar), .skip)
        let freshClear = WatchSnapshot.empty(at: later)
        queue.replace(freshClear)
        XCTAssertEqual(queue.next(after: previous, at: later, calendar: calendar), .send(freshClear))
    }

    func testReplacingWaitingManualRefreshDoesNotSuppressItBeforeSuccessfulSubmission() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let previous = snapshot()
        var queue = WatchPublicationQueue()
        queue.replace(previous)
        XCTAssertEqual(queue.next(after: previous, at: now, calendar: calendar), .wait(0))
        queue.replace(nil)
        XCTAssertEqual(queue.next(after: previous, at: now, calendar: calendar), .skip)
        let later = now.addingTimeInterval(2)
        let same = WatchSnapshot(recoveryScore: 86, state: .steady, sleepMinutes: 425, steps: 1234, updatedAt: later)
        queue.replace(same)
        XCTAssertEqual(queue.next(after: previous, at: later, calendar: calendar), .send(same))
        XCTAssertEqual(queue.next(after: previous, at: later, calendar: calendar), .send(same))
        XCTAssertNil(queue.finish(.send(same), replacing: previous, water: .skip, replacingWater: nil,
                                  at: later, calendar: calendar))
        queue.replace(same)
        XCTAssertEqual(queue.next(after: same, at: later, calendar: calendar), .skip)
        let clear = WatchSnapshot.empty(at: later.addingTimeInterval(1))
        queue.replace(clear)
        XCTAssertEqual(queue.next(after: same, at: clear.updatedAt, calendar: calendar), .send(clear))
    }

    func testDelayedEmptyIntentIsDiscardedIfSubmittedContextChangedDuringWait() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var queue = WatchPublicationQueue()
        let earlier = now.addingTimeInterval(-90)
        queue.replace(.empty(at: earlier))
        XCTAssertEqual(queue.next(after: snapshot(), at: earlier, calendar: calendar), .wait(90))
        let newer = WatchSnapshot(recoveryScore: 74, state: nil, sleepMinutes: nil, steps: 500, updatedAt: now.addingTimeInterval(1))
        let later = now.addingTimeInterval(2)
        XCTAssertEqual(queue.next(after: newer, at: later, calendar: calendar), .skip)
        XCTAssertEqual(queue.next(after: snapshot(), at: later, calendar: calendar), .skip)
        queue.replace(.empty(at: later))
        XCTAssertEqual(queue.next(after: newer, at: later, calendar: calendar), .send(.empty(at: later)))
    }

    func testWaitingAcrossMidnightDropsYesterdayButKeepsFirstNewDaySubmission() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midnight = Date(timeIntervalSince1970: 86400)
        let before = midnight.addingTimeInterval(-30)
        let previous = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: 0, updatedAt: midnight)
        var queue = WatchPublicationQueue()
        queue.replace(.empty(at: before))
        XCTAssertEqual(queue.next(after: previous, at: before, calendar: calendar), .wait(30))
        let later = midnight.addingTimeInterval(1)
        XCTAssertEqual(queue.next(after: previous, at: later, calendar: calendar), .skip)
        let today = WatchSnapshot.empty(at: later)
        queue.replace(today)
        XCTAssertEqual(queue.next(after: previous, at: later, calendar: calendar), .send(today))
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

    func testWatchMinuteTruncationNeverRoundsSleepBeforeRecoveryScoring() throws {
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now), access: .requested)
        let missing = MetricSnapshot(latest: .empty, today: .empty)
        readings.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] = missing
        readings.snapshots[HKQuantityTypeIdentifier.restingHeartRate.rawValue] = missing
        let cases: [(TimeInterval, Int)] = [(14543, 50), (14544, 51), (14545, 51)]
        for (seconds, score) in cases {
            let report = RecoveryReport(newestFirst: [NightReading(seconds: seconds)])
            readings.dashboard = Dashboard(recovery: report)
            let result = try XCTUnwrap(WatchSnapshot(readings: readings, access: .requested, at: now))
            XCTAssertEqual(report.score, score)
            XCTAssertEqual(result.recoveryScore, score)
            XCTAssertEqual(result.sleepMinutes, 242)
            XCTAssertEqual(result.sleepText, "4小时2分")
            XCTAssertNil(result.state)
        }
    }

    func testSnapshotUsesDailyStatisticsNotLatestRawSamplesOrFallbackValues() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        let steps = HKQuantityTypeIdentifier.stepCount.rawValue
        let prior = MetricTrend.Point(day: now.addingTimeInterval(-86400), value: 60, minimum: nil, maximum: nil, series: 0)
        let history = MetricHistory(points: [prior], at: now, calendar: calendar, positiveOnly: true)
        let report = RecoveryReport(newestFirst: [NightReading(hrv: 55, seconds: 21600), NightReading(hrv: 50)])
        let rawRate = MetricSample(id: UUID(), value: .quantity(100, .perMinute), endDate: now, sourceName: "合成设备")
        let rawSteps = MetricSample(id: UUID(), value: .quantity(999999, .steps), endDate: now, sourceName: "合成设备")
        var readings = TodayReadings()
        readings.prepare(for: DashboardDay(at: now, calendar: calendar), access: .requested)
        readings.dashboard = Dashboard(recovery: report, history: [resting: history])
        readings.snapshots[resting] = MetricSnapshot(latest: .value(rawRate), today: .value(.quantity(70, .perMinute)))
        readings.snapshots[steps] = MetricSnapshot(latest: .value(rawSteps), today: .value(.quantity(0, .steps)))
        let summary = try XCTUnwrap(WatchSnapshot(readings: readings, access: .requested, at: now, calendar: calendar))
        XCTAssertEqual(summary.state, .steady)
        XCTAssertEqual(summary.steps, 0)
        XCTAssertEqual(summary.recoveryScore, 82)
        XCTAssertEqual(summary.sleepMinutes, 360)
        readings.snapshots[resting] = MetricSnapshot(latest: .value(rawRate), today: .empty)
        readings.snapshots[steps] = MetricSnapshot(latest: .value(rawSteps), today: .failed)
        let partial = try XCTUnwrap(WatchSnapshot(readings: readings, access: .requested, at: now, calendar: calendar))
        XCTAssertNil(partial.state)
        XCTAssertNil(partial.steps)
        XCTAssertEqual(partial.recoveryScore, summary.recoveryScore)
        XCTAssertEqual(partial.sleepMinutes, summary.sleepMinutes)
        XCTAssertEqual(WatchSnapshot.decode(try partial.encoded(), at: now), partial)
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
        XCTAssertEqual(result.sleepOngoing, true)
        XCTAssertNil(result.sleepScore)
        XCTAssertEqual(result.sleepGlance, "记录中")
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
        XCTAssertEqual(WatchSnapshot(readings: readings, access: .requested, at: now), WatchSnapshot.clear(at: now))
        XCTAssertNil(WatchSnapshot(readings: readings, access: .failed, at: now))
        XCTAssertNil(WatchSnapshot(readings: readings, access: .requested, at: now.addingTimeInterval(86400)))
        readings.dashboard = nil
        XCTAssertNil(WatchSnapshot(readings: readings, access: .requested, at: now))
    }
}
