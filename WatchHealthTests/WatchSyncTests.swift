import Foundation
import WatchConnectivity
import XCTest
@testable import WatchHealth

final class WatchSyncTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 43200)

    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0) ?? result.timeZone
        return result
    }

    private var packet: WatchSnapshot {
        WatchSnapshot(recoveryScore: 80, state: .steady, sleepMinutes: 420, steps: 0, updatedAt: now,
                      schemaVersion: 2, readAt: now.addingTimeInterval(-20), sleepScore: 0, stressScore: 40)
    }

    private var cache: WatchSnapshotCache {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return WatchSnapshotCache(file: file)
    }

    func testMissingVersionAndExplicitOneReadOnlyTheOriginalFiveFields() throws {
        for prefix in ["", "\"schemaVersion\":1,"] {
            let wire = """
            {\(prefix)"updatedAt":43200,"steps":0,"sleepScore":"额外字段","readAt":999999,
             "sleepDebtNights":8,"sleepDebtMinutes":-1,"suggestedSleepMinutes":false,
             "debtUnderMinute":1,"suggestionCapped":1,"nightHRVBand":50,"nightPulseBand":"above"}
            """
            let legacy = try XCTUnwrap(WatchSnapshot.decode(Data(wire.utf8), at: now))
            XCTAssertEqual(legacy.updatedAt, now)
            XCTAssertEqual(legacy.steps, 0)
            XCTAssertNil(legacy.sleepScore)
            XCTAssertNil(legacy.readAt)
            XCTAssertNil(legacy.sleepDebtNights)
            XCTAssertNil(legacy.sleepDebtMinutes)
            XCTAssertNil(legacy.suggestedSleepMinutes)
            XCTAssertNil(legacy.debtUnderMinute)
            XCTAssertNil(legacy.suggestionCapped)
            XCTAssertFalse(legacy.hasNightBands)
            XCTAssertEqual(legacy.schemaVersion, prefix.isEmpty ? nil : 1)
        }
    }

    func testMalformedVersionIsNotAnUnversionedClear() {
        for value in ["null", "true", "0", "-1", "1.5", "3", "\"2\""] {
            let data = Data("{\"updatedAt\":43201,\"schemaVersion\":\(value)}".utf8)
            XCTAssertNil(WatchSnapshot.decode(data, newerThan: packet, at: now), value)
        }
    }

    func testV2NullsAndOmissionsClearEveryExtensionWithoutInheritingMetadata() throws {
        var previous = packet
        previous.dailyHRV = 45
        previous.recoveryBuilding = true
        previous.reportingDay = WatchReportingDay.key(at: now, timeZone: calendar.timeZone)
        previous.sleepDebtNights = 3
        previous.sleepDebtMinutes = 120
        previous.suggestedSleepMinutes = 540
        previous.suggestionCapped = true
        previous.nightHRVBand = .within
        previous.nightPulseBand = .above
        previous.activity = WatchActivity(move: 0.5, exercise: 0, stand: nil, moveValue: 250,
                                          usesMoveTime: false, hasReference: true)
        let later = now.addingTimeInterval(0.25)
        let keys = ["recoveryScore", "state", "sleepMinutes", "steps", "readAt", "emptyReason", "sleepScore",
                    "sleepOngoing", "recoveryBuilding", "stressScore", "dailyHRV", "activity", "reportingDay",
                    "sleepDebtNights", "sleepDebtMinutes", "suggestedSleepMinutes", "debtUnderMinute", "suggestionCapped",
                    "nightHRVBand", "nightPulseBand"]
        for explicit in [false, true] {
            var fields: [String: Any] = ["schemaVersion": 2, "updatedAt": 43200.25, "futureField": [1, 2]]
            if explicit { for key in keys { fields[key] = NSNull() } }
            let data = try JSONSerialization.data(withJSONObject: fields)
            let cleared = try XCTUnwrap(WatchSnapshot.decode(data, newerThan: previous, at: later))
            XCTAssertEqual(cleared, .clear(at: later))
            let display = WatchSnapshotDisplay(date: later, snapshot: cleared, calendar: calendar)
            XCTAssertEqual(display.notice, .empty)
            XCTAssertNil(display.timeLabel)
            XCTAssertNil(display.summary)
            XCTAssertFalse(display.rectangularLabel.contains("待补"))
            XCTAssertFalse(display.rectangularLabel.contains("个人过往范围"))
        }
    }

    func testDebtWireRequiresAllThreeNumbersEvenWithExplicitFalseFlagsAndIndependentZero() throws {
        let fields: [(String, Any)] = [("sleepDebtNights", 1), ("sleepDebtMinutes", 0), ("suggestedSleepMinutes", 420),
                                       ("debtUnderMinute", false), ("suggestionCapped", false)]
        for mask in 0..<32 {
            for useNull in [false, true] {
                var wire: [String: Any] = ["schemaVersion": 2, "updatedAt": 43200, "steps": 0, "nightHRVBand": "within"]
                for (index, field) in fields.enumerated() {
                    if mask & (1 << index) != 0 { wire[field.0] = field.1 }
                    else if useNull { wire[field.0] = NSNull() }
                }
                let bytes = try JSONSerialization.data(withJSONObject: wire)
                let decoded = WatchSnapshot.decode(bytes, at: now)
                if mask != 0 && mask & 7 != 7 {
                    XCTAssertNil(decoded, "残缺字段掩码：\(mask)")
                    continue
                }
                let accepted = try XCTUnwrap(decoded)
                XCTAssertEqual(accepted.steps, 0)
                XCTAssertEqual(accepted.nightHRVBand, .within)
                XCTAssertEqual(accepted.sleepDebt != nil, mask != 0)
                XCTAssertEqual(accepted.debtUnderMinute, mask & 8 == 0 ? nil : false)
                XCTAssertEqual(accepted.suggestionCapped, mask & 16 == 0 ? nil : false)
                if mask != 0 { XCTAssertEqual(accepted.sleepDebt?.missing, "0 分钟") }
            }
        }
    }

    func testNightBandPartialReplacementClearsOnlyOmittedWireValuesAndOldDebt() throws {
        var previous = packet
        previous.nightHRVBand = .above
        previous.nightPulseBand = .within
        previous.sleepDebtNights = 1
        previous.sleepDebtMinutes = 60
        previous.suggestedSleepMinutes = 480
        let fields: [String: Any] = ["schemaVersion": 2, "updatedAt": 43201, "nightHRVBand": NSNull(),
                                     "nightPulseBand": "below", "steps": 0, "futureNight": ["direction": "above"]]
        let wire = try JSONSerialization.data(withJSONObject: fields)
        let later = now.addingTimeInterval(1)
        let next = try XCTUnwrap(WatchSnapshot.decode(wire, newerThan: previous, at: later))
        XCTAssertNil(next.sleepDebt)
        XCTAssertNil(next.nightHRVBand)
        XCTAssertNil(next.recoveryScore)
        XCTAssertEqual(next.nightPulseBand, .below)
        XCTAssertEqual(next.steps, 0)
        let label = WatchSnapshotDisplay(date: later, snapshot: next, calendar: calendar).rectangularLabel
        XCTAssertTrue(label.contains("静息心率 偏低"))
        XCTAssertFalse(label.contains("心率变异性"))
        XCTAssertFalse(label.contains("待补"))
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: next.encoded()) as? [String: Any])
        XCTAssertEqual(Set(encoded.keys), ["schemaVersion", "updatedAt", "steps", "nightPulseBand"])
    }

    func testNightExtensionConflictCannotRepairMissingDiskUntilExactReplay() throws {
        let store = cache
        var current = packet
        current.sleepDebtNights = 2
        current.sleepDebtMinutes = 120
        current.suggestedSleepMinutes = 540
        current.nightHRVBand = .below
        current.nightPulseBand = .above
        var changedDebt = current
        changedDebt.sleepDebtNights = 3
        var changedBand = current
        changedBand.nightPulseBand = .within
        for changed in [changedDebt, changedBand] {
            let bytes = try changed.encoded()
            XCTAssertEqual(WatchSnapshot.decode(bytes, at: now), changed)
            XCTAssertNil(try store.update(bytes, current: current, at: now, legacy: nil))
            XCTAssertNil(try store.load(at: now, legacy: nil))
        }
        let repaired = try XCTUnwrap(store.update(current.encoded(), current: current, at: now, legacy: nil))
        XCTAssertTrue(repaired.repairedCache)
        XCTAssertEqual(try store.load(at: now, legacy: nil), current)
        let later = now.addingTimeInterval(1)
        let newer = changedBand.published(at: later)
        XCTAssertEqual(try store.update(newer.encoded(), current: current, at: later, legacy: nil)?.snapshot, newer)
        XCTAssertNil(try store.update(current.encoded(), current: newer, at: later, legacy: nil))
        XCTAssertEqual(try store.load(at: later, legacy: nil), newer)
    }

    func testNightBandOnlyChangeSupersedesRollbackRepairAndReloadsCachedSpokenProjection() throws {
        var initial = packet
        initial.sleepDebtNights = 4
        initial.sleepDebtMinutes = 60
        initial.suggestedSleepMinutes = 480
        initial.nightHRVBand = .below
        initial.nightPulseBand = .above
        let old = packet.published(at: now.addingTimeInterval(301))
        var queue = WatchPublicationQueue()
        queue.replace(initial)
        let plan = queue.next(after: old, at: now, calendar: calendar)
        XCTAssertEqual(plan, .send(initial))
        let firstWake = try XCTUnwrap(queue.finish(plan, replacing: old, water: .skip, replacingWater: nil,
                                                   at: now, calendar: calendar))
        let changedAt = now.addingTimeInterval(2)
        var changed = initial.published(at: changedAt)
        changed.nightPulseBand = .unavailable
        queue.replace(changed)
        XCTAssertFalse(queue.resume(firstWake))
        let next = queue.next(after: initial, at: changedAt, calendar: calendar)
        XCTAssertEqual(next, .send(changed))
        let wake = try XCTUnwrap(queue.finish(next, replacing: initial, water: .skip, replacingWater: nil,
                                              at: changedAt, calendar: calendar))
        XCTAssertTrue(queue.resume(wake))
        let context = try XCTUnwrap(WatchPublicationQueue.contextSnapshot(changed.encoded()))
        let later = old.updatedAt.addingTimeInterval(1)
        guard case .send(let repaired) = queue.next(after: context, at: later, calendar: calendar)
        else { return XCTFail("等待回拨水位后应补发最新方向") }
        XCTAssertEqual(repaired.updatedAt, later)
        XCTAssertEqual(repaired.readAt, initial.readAt)
        XCTAssertEqual(repaired.sleepDebt, initial.sleepDebt)
        XCTAssertEqual(repaired.nightHRVBand, .below)
        XCTAssertEqual(repaired.nightPulseBand, .unavailable)
        let store = cache
        let prior = try old.encoded()
        XCTAssertNil(try store.update(changed.encoded(), current: old, at: changedAt, legacy: prior))
        XCTAssertEqual(try store.update(repaired.encoded(), current: old, at: later, legacy: prior)?.snapshot, repaired)
        let read = WatchSnapshotRead(at: later) { try store.bytes(legacy: prior) }
        let cached = WatchComplicationTimeline(read: read, at: later, calendar: calendar)
        let before = WatchComplicationTimeline(snapshot: initial, at: later, calendar: calendar)
        XCTAssertEqual(cached.entries.first?.summary, before.entries.first?.summary)
        XCTAssertEqual(cached.entries.first?.timeLabel, before.entries.first?.timeLabel)
        XCTAssertTrue(cached.requiresReload(comparedTo: before))
        let entry = try XCTUnwrap(cached.entries.first)
        XCTAssertTrue(entry.rectangularLabel.contains("静息心率 不可评估"))
        XCTAssertFalse(entry.rectangularLabel.contains("静息心率 偏高"))
        XCTAssertFalse(try XCTUnwrap(cached.entries.last).rectangularLabel.contains("个人过往范围"))
    }

    func testDebtOnlyContextSurvivesQueueWaitAndCannotReappearAfterQueuedClear() throws {
        var debt = WatchSnapshot.clear(at: now)
        debt.readAt = now.addingTimeInterval(-60)
        debt.reportingDay = WatchReportingDay.key(at: now, timeZone: calendar.timeZone)
        debt.sleepDebtNights = 1
        debt.sleepDebtMinutes = 1
        debt.suggestedSleepMinutes = 540
        debt.debtUnderMinute = true
        debt.suggestionCapped = true
        let previous = packet.published(at: now.addingTimeInterval(2))
        let context = try XCTUnwrap(WatchPublicationQueue.contextSnapshot(previous.encoded()))
        var queue = WatchPublicationQueue()
        XCTAssertNil(queue.finish(.send(context), replacing: nil, water: .skip, replacingWater: nil,
                                  at: context.updatedAt, calendar: calendar))
        queue.replace(debt)
        XCTAssertEqual(queue.next(after: context, at: now, calendar: calendar), .wait(2))
        let wake = queue.schedule(after: 2.1)
        XCTAssertTrue(queue.resume(wake))
        let later = now.addingTimeInterval(3)
        let plan = queue.next(after: context, at: later, calendar: calendar)
        guard case .send(let rebuilt) = plan else { return XCTFail("等待后应发送睡眠债") }
        XCTAssertEqual(rebuilt.updatedAt, later)
        XCTAssertEqual(rebuilt.readAt, debt.readAt)
        XCTAssertEqual(rebuilt.reportingDay, debt.reportingDay)
        XCTAssertEqual(rebuilt.sleepDebt?.missing, "不足 1 分钟")
        XCTAssertEqual(rebuilt.sleepDebt?.capped, true)
        let wire = try rebuilt.encoded()
        let sent = try XCTUnwrap(WatchPublicationQueue.contextSnapshot(wire))
        XCTAssertEqual(sent, rebuilt)
        XCTAssertNil(queue.finish(plan, replacing: context, water: .skip, replacingWater: nil, at: later, calendar: calendar))
        queue.replace(debt.published(at: later))
        XCTAssertEqual(queue.next(after: sent, at: later, calendar: calendar), .skip)
        let clear = WatchSnapshot.clear(at: later, reason: "pending")
        queue.replace(clear)
        XCTAssertEqual(queue.next(after: sent, at: later, calendar: calendar), .wait(0))
        let clearedAt = later.addingTimeInterval(1)
        let cleared = WatchSnapshot.clear(at: clearedAt, reason: "pending")
        XCTAssertEqual(queue.next(after: sent, at: clearedAt, calendar: calendar), .send(cleared))
        let store = cache
        XCTAssertEqual(try store.update(cleared.encoded(), current: sent, at: clearedAt, legacy: wire)?.snapshot, cleared)
        XCTAssertNil(try store.update(wire, current: cleared, at: clearedAt, legacy: nil))
        XCTAssertEqual(try store.load(at: clearedAt, legacy: nil), cleared)
    }

    func testPublicationTreatsBothLegacyFormsAlikeButPublishesUpgrade() {
        let old = WatchSnapshot.empty(at: now)
        let later = now.addingTimeInterval(1)
        var value = old.published(at: later)
        value.schemaVersion = 1
        XCTAssertEqual(WatchPublication(value, after: old, observer: true, at: later, calendar: calendar), .skip)
        value.schemaVersion = 2
        XCTAssertEqual(WatchPublication(value, after: old, observer: true, at: later, calendar: calendar), .send(value))
        value.schemaVersion = 3
        XCTAssertEqual(WatchPublication(value, after: nil, observer: false, at: later, calendar: calendar), .skip)
    }

    func testReadTimeCannotStackTwoClockTolerances() throws {
        let limit = now.addingTimeInterval(300)
        var future = packet.published(at: limit)
        future.readAt = limit
        XCTAssertEqual(WatchSnapshot.decode(try future.encoded(), at: now), future)
        future.readAt = limit.addingTimeInterval(0.125)
        XCTAssertNil(WatchSnapshot.decode(try future.encoded(), at: now))
        future.readAt = limit
        future.updatedAt = now.addingTimeInterval(-1)
        XCTAssertNil(WatchSnapshot.decode(try future.encoded(), at: now))
        future.updatedAt = now.addingTimeInterval(301)
        XCTAssertNil(WatchSnapshot.decode(try future.encoded(), at: now))
        future.readAt = Date(timeIntervalSinceReferenceDate: .nan)
        XCTAssertFalse(future.hasValidTimestamp(at: future.updatedAt))
    }

    func testCacheMigratesLegacyBytesAndNewClearOverridesAllReadings() throws {
        let store = cache
        let legacy = Data(#"{"updatedAt":43199,"recoveryScore":55,"steps":100}"#.utf8)
        let original = try XCTUnwrap(store.load(at: now, legacy: legacy))
        XCTAssertEqual(original.recoveryScore, 55)
        let wire = try packet.encoded()
        XCTAssertEqual(try store.update(wire, current: original, at: now, legacy: legacy)?.snapshot, packet)
        XCTAssertEqual(try Data(contentsOf: store.file), wire)
        let otherReader = WatchSnapshotCache(file: store.file)
        XCTAssertEqual(try otherReader.load(at: now, legacy: legacy), packet)
        let clear = WatchSnapshot.clear(at: now.addingTimeInterval(1), reason: "pending")
        XCTAssertEqual(try store.update(clear.encoded(), current: packet, at: now, legacy: legacy)?.snapshot, clear)
        let saved = try XCTUnwrap(otherReader.load(at: now, legacy: legacy))
        XCTAssertEqual(saved, clear)
        XCTAssertFalse(saved.hasReadings)
        XCTAssertNil(WatchSnapshotDisplay(date: now, snapshot: saved, calendar: calendar).summary)
    }

    func testCacheRejectsDuplicateConflictingAndOutOfOrderPacketsAgainstDisk() throws {
        let store = cache
        let wire = try packet.encoded()
        XCTAssertEqual(try store.update(wire, current: nil, at: now, legacy: nil)?.snapshot, packet)
        let older = WatchSnapshot.empty(at: now.addingTimeInterval(-1))
        let conflict = WatchSnapshot.clear(at: now)
        for data in [wire, try older.encoded(), try conflict.encoded(), Data([0xff]),
                     try packet.published(at: now.addingTimeInterval(301)).encoded()] {
            XCTAssertNil(try store.update(data, current: packet, at: now, legacy: nil))
            XCTAssertEqual(try Data(contentsOf: store.file), wire)
        }
        XCTAssertEqual(try store.update(older.encoded(), current: older, at: now, legacy: nil)?.snapshot, packet)
        XCTAssertEqual(try store.update(nil, current: nil, at: now, legacy: nil)?.snapshot, packet)
        let newer = WatchSnapshot.empty(at: now.addingTimeInterval(2))
        XCTAssertNil(try store.update(packet.published(at: now.addingTimeInterval(1)).encoded(),
                                     current: newer, at: now, legacy: nil))
        XCTAssertEqual(try Data(contentsOf: store.file), wire)
    }

    func testCacheOrdersMixedVersionsByPublicationNotReportOrSchema() throws {
        let store = cache
        let later = now.addingTimeInterval(3)
        let legacy = Data(#"{"schemaVersion":1,"updatedAt":43202,"steps":0,"stressScore":99}"#.utf8)
        let original = try packet.encoded()
        let downgrade = try XCTUnwrap(store.update(legacy, current: packet, at: later, legacy: original))
        XCTAssertEqual(downgrade.snapshot.steps, 0)
        XCTAssertNil(downgrade.snapshot.stressScore)
        XCTAssertNil(downgrade.snapshot.readAt)
        for offset in [1.0, 2.0] {
            var delayed = packet.published(at: now.addingTimeInterval(offset))
            delayed.readAt = now
            XCTAssertNil(try store.update(delayed.encoded(), current: downgrade.snapshot, at: later, legacy: original))
            XCTAssertEqual(try Data(contentsOf: store.file), legacy)
        }
        var newest = packet.published(at: later)
        newest.readAt = now.addingTimeInterval(-3600)
        XCTAssertEqual(try store.update(newest.encoded(), current: downgrade.snapshot, at: later, legacy: nil)?.snapshot, newest)
        let lateClear = Data(#"{"updatedAt":43202.5}"#.utf8)
        XCTAssertNil(try store.update(lateClear, current: newest, at: later, legacy: nil))
        XCTAssertEqual(try store.load(at: later, legacy: legacy), newest)
    }

    func testInvalidNewerV2FieldsCannotAdvanceTheDiskWatermark() throws {
        let store = cache
        let wire = try packet.encoded()
        try wire.write(to: store.file)
        let later = now.addingTimeInterval(2)
        let invalid: [(String, Any)] = [
            ("schemaVersion", 3), ("readAt", "43200"), ("emptyReason", false), ("sleepOngoing", 1),
            ("recoveryBuilding", "true"), ("dailyHRV", [45]), ("activity", ["move": 0.5])
        ]
        for (key, value) in invalid {
            var fields: [String: Any] = ["updatedAt": 43202, "schemaVersion": 2, "steps": 0]
            fields[key] = value
            let corrupted = try JSONSerialization.data(withJSONObject: fields)
            XCTAssertNil(try store.update(corrupted, current: packet, at: later, legacy: nil), key)
            XCTAssertEqual(try Data(contentsOf: store.file), wire, key)
        }
        let valid = WatchSnapshot.clear(at: now.addingTimeInterval(1), reason: "pending")
        XCTAssertEqual(try store.update(valid.encoded(), current: packet, at: later, legacy: nil)?.snapshot, valid)
    }

    func testCacheAfterClockCorrectionAllowsNewerLocalDayAndHidesExpiredValues() throws {
        let store = cache
        let ahead = packet.published(at: now.addingTimeInterval(301))
        XCTAssertEqual(try store.update(ahead.encoded(), current: nil, at: ahead.updatedAt, legacy: nil)?.snapshot, ahead)
        XCTAssertNil(try store.load(at: now, legacy: nil))
        XCTAssertEqual(try store.update(packet.encoded(), current: ahead, at: now, legacy: nil)?.snapshot, packet)
        let tomorrow = now.addingTimeInterval(86400)
        let stale = try XCTUnwrap(store.load(at: tomorrow, legacy: nil))
        XCTAssertEqual(stale.updatedAt, now)
        let entry = WatchSnapshotDisplay(date: tomorrow, snapshot: stale, calendar: calendar)
        XCTAssertEqual(entry.notice, .expired)
        XCTAssertNil(entry.score)
        XCTAssertNil(entry.readings)
        let legacy = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: nil, steps: 0, updatedAt: tomorrow)
        XCTAssertEqual(try store.update(legacy.encoded(), current: stale, at: tomorrow, legacy: nil)?.snapshot, legacy)
        XCTAssertNil(try store.load(at: tomorrow, legacy: nil)?.stressScore)
    }

    func testCorruptFileDoesNotResurrectDefaultsAndWriteFailureIsReported() throws {
        let store = cache
        let legacy = try packet.encoded()
        try Data([0xff]).write(to: store.file)
        XCTAssertNil(try store.load(at: now, legacy: legacy))
        XCTAssertEqual(try store.update(legacy, current: nil, at: now, legacy: nil)?.snapshot, packet)
        let impossible = WatchSnapshotCache(file: cache.file.appendingPathComponent("missing"))
        XCTAssertNil(try impossible.load(at: now, legacy: nil))
        XCTAssertThrowsError(try impossible.update(legacy, current: nil, at: now, legacy: nil))
        XCTAssertEqual(try store.load(at: now, legacy: nil), packet)
    }

    func testExactReplayRepairsMissingCacheWithoutAcceptingSameTimeConflict() throws {
        let store = cache
        let clear = WatchSnapshot.clear(at: now, reason: "pending")
        let data = try clear.encoded()
        XCTAssertNil(try store.update(packet.encoded(), current: clear, at: now, legacy: nil))
        XCTAssertNil(try store.load(at: now, legacy: nil))
        let repair = try XCTUnwrap(store.update(data, current: clear, at: now, legacy: nil))
        XCTAssertEqual(repair.snapshot, clear)
        XCTAssertTrue(repair.repairedCache)
        XCTAssertEqual(try store.load(at: now, legacy: nil), clear)
        XCTAssertNil(try store.update(data, current: clear, at: now, legacy: nil))
        try Data([0xff]).write(to: store.file)
        XCTAssertEqual(try store.update(data, current: clear, at: now, legacy: nil)?.snapshot, clear)
        XCTAssertEqual(try Data(contentsOf: store.file), data)
    }

    func testSameProjectionNeedsReloadOnlyWhenNewPacketRepairsBrokenCache() throws {
        let store = cache
        let later = now.addingTimeInterval(1)
        let newer = packet.published(at: later)
        let previous = WatchComplicationTimeline(snapshot: packet, at: later, calendar: calendar)
        let next = WatchComplicationTimeline(snapshot: newer, at: later, calendar: calendar)
        XCTAssertFalse(next.requiresReload(comparedTo: previous))
        try packet.encoded().write(to: store.file)
        let normal = try XCTUnwrap(store.update(newer.encoded(), current: packet, at: later, legacy: nil))
        XCTAssertFalse(normal.repairedCache)
        try Data([0xff]).write(to: store.file)
        let repaired = try XCTUnwrap(store.update(newer.encoded(), current: packet, at: later, legacy: nil))
        XCTAssertTrue(repaired.repairedCache)
        XCTAssertEqual(try store.load(at: later, legacy: nil), newer)
    }

    func testOnlyRecoverableSessionErrorsRetry() {
        let temporary: [WCError.Code] = [.sessionNotActivated, .sessionInactive, .deliveryFailed, .transferTimedOut, .notReachable]
        let permanent: [WCError.Code] = [.deviceNotPaired, .watchAppNotInstalled, .payloadTooLarge, .payloadUnsupportedTypes]
        for code in temporary + permanent {
            let error = NSError(domain: WCErrorDomain, code: code.rawValue)
            XCTAssertEqual(WatchPublicationQueue.isRecoverable(error), temporary.contains(code))
        }
        XCTAssertFalse(WatchPublicationQueue.isRecoverable(NSError(domain: "编码失败", code: WCError.Code.genericError.rawValue)))
        var queue = WatchPublicationQueue()
        queue.replace(packet)
        XCTAssertNil(queue.retry(recoverable: false, at: now, calendar: calendar))
        XCTAssertFalse(queue.hasRequest)
    }

    func testRepeatedFailuresAllowExactlyThreeAttemptsForReadingsAndClear() throws {
        for value in [packet, .clear(at: now)] {
            var queue = WatchPublicationQueue()
            queue.replace(value)
            var clock = now
            for delay in [2.0, 8.0] {
                XCTAssertEqual(queue.next(after: nil, at: clock, calendar: calendar), .send(value))
                let wake = try XCTUnwrap(queue.retry(recoverable: true, at: clock, calendar: calendar))
                XCTAssertEqual(wake.delay, delay)
                XCTAssertNil(queue.retry(recoverable: true, at: clock, calendar: calendar))
                XCTAssertEqual(queue.next(after: nil, at: clock, calendar: calendar), .skip)
                clock = clock.addingTimeInterval(delay)
                XCTAssertTrue(queue.resume(wake))
                XCTAssertFalse(queue.resume(wake))
            }
            XCTAssertEqual(queue.next(after: nil, at: clock, calendar: calendar), .send(value))
            XCTAssertNil(queue.retry(recoverable: true, at: clock, calendar: calendar))
            XCTAssertFalse(queue.hasRequest)
            XCTAssertEqual(queue.next(after: nil, at: clock, calendar: calendar), .skip)
        }
    }

    func testActivationRetryAndSuccessfulSubmissionStopWithoutNewConnectivityEvent() throws {
        var queue = WatchPublicationQueue()
        queue.needsWater = true
        let startup = try XCTUnwrap(queue.retry(recoverable: true, at: now, calendar: calendar))
        XCTAssertEqual(startup.delay, 2)
        queue.replace(packet)
        let recovery = try XCTUnwrap(queue.retry(recoverable: true, at: now, calendar: calendar))
        XCTAssertFalse(queue.resume(startup))
        XCTAssertTrue(queue.resume(recovery))
        XCTAssertEqual(queue.next(after: nil, at: now.addingTimeInterval(2), calendar: calendar), .send(packet))
        XCTAssertNil(queue.finish(.send(packet), replacing: nil, water: .skip, replacingWater: nil,
                                  at: now.addingTimeInterval(2), calendar: calendar))
        XCTAssertNil(queue.retry(recoverable: true, at: now, calendar: calendar))
        XCTAssertFalse(queue.hasRequest)
        queue.replace(packet.published(at: now.addingTimeInterval(10)))
        XCTAssertEqual(queue.next(after: packet, at: now.addingTimeInterval(10), calendar: calendar), .skip)
    }

    func testWaterOnlySubmissionDoesNotConsumeFirstNightBandRefresh() {
        var previous = packet
        previous.nightHRVBand = .within
        let water = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: now)
        var queue = WatchPublicationQueue()
        queue.needsWater = true
        XCTAssertNil(queue.finish(.skip, replacing: previous, water: .send(water), replacingWater: nil,
                                  at: now, calendar: calendar))
        XCTAssertFalse(queue.hasRequest)
        let later = now.addingTimeInterval(1)
        let fresh = previous.published(at: later)
        queue.replace(fresh)
        let plan = queue.next(after: previous, at: later, calendar: calendar)
        XCTAssertEqual(plan, .send(fresh))
        XCTAssertNil(queue.finish(plan, replacing: previous, water: .skip, replacingWater: water,
                                  at: later, calendar: calendar))
        let next = later.addingTimeInterval(1)
        queue.replace(fresh.published(at: next))
        XCTAssertEqual(queue.next(after: fresh, at: next, calendar: calendar), .skip)
    }

    func testReplacementAndLossOfFocusInvalidateOldRetryTickets() throws {
        var queue = WatchPublicationQueue()
        queue.replace(.clear(at: now))
        let clear = try XCTUnwrap(queue.retry(recoverable: true, at: now, calendar: calendar))
        queue.replace(packet)
        let newer = try XCTUnwrap(queue.retry(recoverable: true, at: now, calendar: calendar))
        XCTAssertFalse(queue.resume(clear))
        XCTAssertEqual(queue.scheduled, newer)
        queue.replace(nil, resetRefresh: true)
        XCTAssertFalse(queue.resume(newer))
        XCTAssertEqual(queue.next(after: nil, at: now, calendar: calendar), .skip)
        let fresh = WatchSnapshot.clear(at: now.addingTimeInterval(10))
        queue.replace(fresh)
        XCTAssertEqual(queue.next(after: packet, at: fresh.updatedAt, calendar: calendar), .send(fresh))
    }

    func testRetryCannotPromoteStaleClearAfterContextChangedOrMidnight() throws {
        for previous in [nil, Optional(packet.published(at: now.addingTimeInterval(-1)))] {
            var queue = WatchPublicationQueue()
            let clear = WatchSnapshot.clear(at: now)
            queue.replace(clear)
            XCTAssertEqual(queue.next(after: previous, at: now, calendar: calendar), .send(clear))
            let wake = try XCTUnwrap(queue.retry(recoverable: true, at: now, calendar: calendar))
            XCTAssertTrue(queue.resume(wake))
            let next = packet.published(at: now.addingTimeInterval(1))
            XCTAssertEqual(queue.next(after: next, at: now.addingTimeInterval(2), calendar: calendar), .skip)
            XCTAssertFalse(queue.hasRequest)
        }
        var queue = WatchPublicationQueue()
        queue.replace(packet)
        let wake = try XCTUnwrap(queue.retry(recoverable: true, at: now, calendar: calendar))
        XCTAssertTrue(queue.resume(wake))
        XCTAssertEqual(queue.next(after: nil, at: now.addingTimeInterval(86400), calendar: calendar), .skip)
    }

    func testRollbackClearsReopenedCacheAndReordersWaterAcrossTransportDelays() throws {
        for lead in [300.0, 301, 302] {
            for delay in [0.0, 1, 2] {
                let store = cache
                let old = packet.published(at: now.addingTimeInterval(lead))
                let oldData = try old.encoded()
                try oldData.write(to: store.file)
                let oldWater = WatchWaterBalance(amount: 750, goal: 2000, updatedAt: old.updatedAt)
                let zero = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: now)
                let clear = WatchSnapshot.clear(at: now)
                var queue = WatchPublicationQueue()
                queue.replace(clear)
                let prior = WatchPublicationQueue.contextSnapshot(oldData)
                XCTAssertEqual(prior, old)
                let plan = queue.next(after: prior, at: now, calendar: calendar)
                let arrived = now.addingTimeInterval(delay)
                var baseline = old
                var water = oldWater
                if lead == 300 {
                    XCTAssertEqual(plan, .wait(300))
                } else {
                    XCTAssertEqual(plan, .send(clear))
                    _ = try store.update(clear.encoded(), current: old, at: arrived, legacy: nil)
                    let immediate = WatchWaterPublication(zero, after: oldWater, calendar: calendar)
                    XCTAssertEqual(immediate, .send(zero))
                    water = WatchWaterBalance.decode(try JSONEncoder().encode(zero), newerThan: oldWater,
                                                     at: arrived, calendar: calendar) ?? oldWater
                    let wake = try XCTUnwrap(queue.finish(plan, replacing: prior, water: immediate,
                                                          replacingWater: oldWater, at: now))
                    XCTAssertGreaterThan(wake.delay, lead)
                    XCTAssertTrue(queue.resume(wake))
                    baseline = clear
                }
                let later = old.updatedAt.addingTimeInterval(1)
                let correction = queue.next(after: baseline, at: later, calendar: calendar)
                guard case .send(let sent) = correction else { return XCTFail("必须在旧时间之后重新排序") }
                XCTAssertGreaterThan(sent.updatedAt, old.updatedAt)
                let reopened = try store.load(at: later, legacy: nil)
                XCTAssertEqual(try store.update(sent.encoded(), current: reopened, at: later, legacy: nil)?.snapshot, sent)
                XCTAssertFalse(sent.hasReadings)
                XCTAssertNil(try store.update(oldData, current: sent, at: later, legacy: nil))
                XCTAssertEqual(try store.load(at: later, legacy: nil), sent)
                let balance = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: later)
                let previous = lead == 300 ? oldWater : zero
                let force = queue.shouldRestoreWater(previous, at: later, calendar: calendar)
                let waterPlan = WatchWaterPublication(balance, after: previous, calendar: calendar, restoringOrder: force)
                XCTAssertEqual(waterPlan, .send(balance))
                XCTAssertEqual(WatchWaterBalance.decode(try JSONEncoder().encode(balance), newerThan: water,
                                                        at: later, calendar: calendar), balance)
                XCTAssertNil(WatchWaterBalance.decode(try JSONEncoder().encode(oldWater), newerThan: balance,
                                                      at: later, calendar: calendar))
                XCTAssertNil(queue.finish(correction, replacing: baseline, water: waterPlan, replacingWater: previous, at: later))
                XCTAssertFalse(queue.hasRequest)
            }
        }
    }

    func testWaterRollbackSurvivesHealthRefreshAndRechecksTheNewAmount() throws {
        let old = WatchWaterBalance(amount: 750, goal: 2000, updatedAt: now.addingTimeInterval(301))
        let zero = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: now)
        let refreshed = now.addingTimeInterval(2)
        let clear = WatchSnapshot.clear(at: refreshed)
        var queue = WatchPublicationQueue()
        let first = try XCTUnwrap(queue.finish(.skip, replacing: nil, water: .send(zero), replacingWater: old,
                                               at: now, calendar: calendar))
        queue.replace(nil, resetRefresh: true, preservingOrder: true)
        queue.replace(clear)
        XCTAssertFalse(queue.resume(first))
        let plan = queue.next(after: nil, at: refreshed, calendar: calendar)
        XCTAssertEqual(plan, .send(clear))
        let wake = try XCTUnwrap(queue.finish(plan, replacing: nil, water: .skip, replacingWater: zero,
                                              at: refreshed, calendar: calendar))
        XCTAssertEqual(wake.delay, 299.1, accuracy: 0.0001)
        XCTAssertTrue(queue.resume(wake))
        let later = old.updatedAt.addingTimeInterval(1)
        XCTAssertEqual(queue.next(after: clear, at: later, calendar: calendar), .skip)
        XCTAssertTrue(queue.shouldRestoreWater(zero, at: later, calendar: calendar))
        let updated = WatchWaterBalance(amount: 250, goal: 2000, updatedAt: later)
        XCTAssertFalse(queue.shouldRestoreWater(updated, at: later, calendar: calendar))
        XCTAssertEqual(WatchWaterBalance.decode(try JSONEncoder().encode(updated), newerThan: old,
                                                at: later, calendar: calendar), updated)
        XCTAssertNil(queue.finish(.skip, replacing: clear, water: .send(updated), replacingWater: zero,
                                  at: later, calendar: calendar))
        XCTAssertFalse(queue.hasRequest)
    }

    func testRollbackReplacementRestoresOnlyTheLatestMatchingContext() throws {
        let old = packet.published(at: now.addingTimeInterval(302))
        let clear = WatchSnapshot.clear(at: now)
        let refreshed = now.addingTimeInterval(2)
        let latest = packet.published(at: refreshed)
        let later = old.updatedAt.addingTimeInterval(1)
        var queue = WatchPublicationQueue()
        let first = try XCTUnwrap(queue.finish(.send(clear), replacing: old, water: .skip, replacingWater: nil,
                                               at: now, calendar: calendar))
        queue.replace(nil, resetRefresh: true, preservingOrder: true)
        XCTAssertNil(queue.finish(.skip, replacing: clear, water: .skip, replacingWater: nil,
                                  at: refreshed, calendar: calendar))
        XCTAssertFalse(queue.hasRequest)
        queue.replace(latest)
        XCTAssertFalse(queue.resume(first))
        let plan = queue.next(after: clear, at: refreshed, calendar: calendar)
        XCTAssertEqual(plan, .send(latest))
        let wake = try XCTUnwrap(queue.finish(plan, replacing: clear, water: .skip, replacingWater: nil,
                                              at: refreshed, calendar: calendar))
        queue.replace(latest)
        XCTAssertFalse(queue.resume(wake))
        XCTAssertEqual(queue.next(after: latest, at: refreshed, calendar: calendar), .wait(300))
        XCTAssertEqual(queue.next(after: latest, at: later, calendar: calendar), .send(latest.published(at: later)))
        queue.replace(nil, resetRefresh: true)
        queue.replace(latest)
        XCTAssertEqual(queue.next(after: latest, at: refreshed, calendar: calendar), .wait(0))
    }

    func testRollbackRetryRetainsOriginalContextButDropsChangedExpiredOrDistantBaselines() throws {
        let clear = WatchSnapshot.clear(at: now)
        let old = packet.published(at: now.addingTimeInterval(301))
        let bytes = try old.encoded()
        var queue = WatchPublicationQueue()
        queue.replace(clear)
        XCTAssertEqual(queue.next(after: WatchPublicationQueue.contextSnapshot(bytes), at: now, calendar: calendar), .send(clear))
        let retry = try XCTUnwrap(queue.retry(recoverable: true, at: now, calendar: calendar))
        XCTAssertTrue(queue.resume(retry))
        XCTAssertEqual(queue.next(after: WatchPublicationQueue.contextSnapshot(bytes), at: now.addingTimeInterval(2),
                                  calendar: calendar), .wait(299))
        let later = old.updatedAt.addingTimeInterval(1)
        XCTAssertEqual(queue.next(after: old, at: later, calendar: calendar), .send(clear.published(at: later)))
        for replacement in [false, true] {
            let wake = try XCTUnwrap(queue.finish(.send(clear), replacing: old, water: .skip, replacingWater: nil, at: now))
            if replacement { queue.replace(packet) }
            XCTAssertEqual(queue.resume(wake), !replacement)
            if !replacement { XCTAssertEqual(queue.next(after: packet, at: later, calendar: calendar), .skip) }
        }
        let ticket = try XCTUnwrap(queue.finish(.send(clear), replacing: old, water: .skip, replacingWater: nil, at: now))
        XCTAssertTrue(queue.resume(ticket))
        XCTAssertEqual(queue.next(after: clear, at: now.addingTimeInterval(86400), calendar: calendar), .skip)
        let far = packet.published(at: now.addingTimeInterval(86400))
        XCTAssertNil(queue.finish(.send(clear), replacing: far, water: .skip, replacingWater: nil, at: now))
        XCTAssertFalse(queue.hasRequest)
    }

    func testRollbackWaitsBeyondBothChannelTimestampsButNotBeyondTheRecoveryLimit() throws {
        let zero = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: now)
        let leads: [(health: TimeInterval, water: TimeInterval)] = [(300.25, 600), (600, 300.25)]
        for lead in leads {
            var queue = WatchPublicationQueue()
            let old = WatchSnapshot.clear(at: now.addingTimeInterval(lead.health))
            let balance = WatchWaterBalance(amount: 500, goal: 2000, updatedAt: now.addingTimeInterval(lead.water))
            let wake = try XCTUnwrap(queue.finish(.send(packet), replacing: old, water: .send(zero),
                                                  replacingWater: balance, at: now, calendar: calendar))
            XCTAssertEqual(wake.delay, 600.1, accuracy: 0.0001)
            XCTAssertTrue(queue.resume(wake))
            let boundary = now.addingTimeInterval(600)
            XCTAssertEqual(queue.next(after: packet, at: boundary, calendar: calendar), .wait(0))
            XCTAssertFalse(queue.shouldRestoreWater(zero, at: boundary, calendar: calendar))
            let later = boundary.addingTimeInterval(0.25)
            let correction = queue.next(after: packet, at: later, calendar: calendar)
            XCTAssertEqual(correction, .send(packet.published(at: later)))
            let updated = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: later)
            let restore = queue.shouldRestoreWater(zero, at: later, calendar: calendar)
            XCTAssertTrue(restore)
            XCTAssertEqual(WatchWaterPublication(updated, after: zero, calendar: calendar), .skip)
            let water = WatchWaterPublication(updated, after: zero, calendar: calendar, restoringOrder: restore)
            XCTAssertEqual(water, .send(updated))
            XCTAssertNil(queue.finish(correction, replacing: packet, water: water, replacingWater: zero,
                                      at: later, calendar: calendar))
            XCTAssertFalse(queue.hasRequest)
        }
        var queue = WatchPublicationQueue()
        let distant = now.addingTimeInterval(600.25)
        let oldWater = WatchWaterBalance(amount: 500, goal: 2000, updatedAt: distant)
        XCTAssertNil(queue.finish(.send(packet), replacing: .clear(at: distant), water: .send(zero),
                                  replacingWater: oldWater, at: now, calendar: calendar))
        XCTAssertFalse(queue.hasRequest)
    }

    func testWaterChangeDuringRefreshInheritsDeadlineWithoutReplayingSuspendedHealth() throws {
        let old = now.addingTimeInterval(320)
        let clear = WatchSnapshot.clear(at: now)
        let prior = WatchWaterBalance(amount: 500, goal: 2000, updatedAt: old)
        let zero = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: now)
        var queue = WatchPublicationQueue()
        let first = try XCTUnwrap(queue.finish(.send(clear), replacing: packet.published(at: old), water: .send(zero),
                                               replacingWater: prior, at: now, calendar: calendar))
        queue.replace(nil, resetRefresh: true, preservingOrder: true)
        let change = now.addingTimeInterval(25)
        let current = WatchWaterBalance(amount: 250, goal: 2200, updatedAt: change)
        let wake = try XCTUnwrap(queue.finish(.skip, replacing: clear, water: .send(current), replacingWater: zero,
                                              at: change, calendar: calendar))
        XCTAssertFalse(queue.resume(first))
        XCTAssertEqual(wake.delay, 295.1, accuracy: 0.0001)
        XCTAssertTrue(queue.resume(wake))
        let later = old.addingTimeInterval(1)
        XCTAssertEqual(queue.next(after: clear, at: later, calendar: calendar), .skip)
        XCTAssertFalse(queue.shouldRestoreWater(zero, at: later, calendar: calendar))
        XCTAssertTrue(queue.shouldRestoreWater(current, at: later, calendar: calendar))
        queue.replace(nil, resetRefresh: true)
        XCTAssertFalse(queue.shouldRestoreWater(current, at: later, calendar: calendar))
        XCTAssertFalse(queue.hasRequest)
    }

    func testMidnightDropsBothRollbackCorrectionsButAcceptsTheNewDaysZero() throws {
        let midnight = now.addingTimeInterval(43200)
        let before = midnight.addingTimeInterval(-60)
        let ahead = midnight.addingTimeInterval(241)
        let clear = WatchSnapshot.clear(at: before, reason: "pending")
        let old = WatchWaterBalance(amount: 500, goal: 2000, updatedAt: ahead)
        let previous = WatchWaterBalance(amount: 250, goal: 2000, updatedAt: before)
        var queue = WatchPublicationQueue()
        let wake = try XCTUnwrap(queue.finish(.send(clear), replacing: packet.published(at: ahead), water: .send(previous),
                                              replacingWater: old, at: before, calendar: calendar))
        XCTAssertTrue(queue.resume(wake))
        let later = ahead.addingTimeInterval(1)
        XCTAssertEqual(queue.next(after: clear, at: later, calendar: calendar), .skip)
        XCTAssertFalse(queue.shouldRestoreWater(previous, at: later, calendar: calendar))
        let zero = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: later)
        let water = WatchWaterPublication(zero, after: previous, calendar: calendar)
        XCTAssertEqual(water, .send(zero))
        XCTAssertNil(queue.finish(.skip, replacing: clear, water: water, replacingWater: previous,
                                  at: later, calendar: calendar))
        XCTAssertFalse(queue.hasRequest)
    }

    func testClockWaitDoesNotSpendFailureBudgetOrLoseReportTime() throws {
        var queue = WatchPublicationQueue()
        queue.replace(packet)
        let previous = WatchSnapshot.empty(at: now.addingTimeInterval(30))
        XCTAssertEqual(queue.next(after: previous, at: now, calendar: calendar), .wait(30))
        let clock = queue.schedule(after: 30.1)
        XCTAssertTrue(queue.resume(clock))
        let later = now.addingTimeInterval(31)
        XCTAssertEqual(queue.next(after: previous, at: later, calendar: calendar), .send(packet.published(at: later)))
        XCTAssertEqual(queue.retry(recoverable: true, at: later, calendar: calendar)?.delay, 2)
    }

    func testOngoingFlagAloneSurvivesClockWaitAndItsRemovalIsPublished() throws {
        let earlier = now.addingTimeInterval(-2)
        let previous = WatchSnapshot(recoveryScore: nil, state: nil, sleepMinutes: 0, steps: 0,
                                     updatedAt: now, schemaVersion: 2, readAt: earlier, stressScore: 0, dailyHRV: 40)
        var ongoing = previous.published(at: earlier)
        ongoing.sleepOngoing = true
        XCTAssertEqual(WatchPublication(ongoing, after: previous, observer: true, at: earlier, calendar: calendar), .wait(2))
        let later = now.addingTimeInterval(0.125)
        let result = WatchPublication(ongoing, after: previous, observer: true, at: later, calendar: calendar)
        guard case .send(let sent) = result else { return XCTFail("记录中标记改变后应重新发布") }
        XCTAssertEqual(sent.updatedAt, later)
        XCTAssertEqual(sent.readAt, earlier)
        XCTAssertEqual(sent.sleepGlance, "记录中")
        XCTAssertEqual(sent.stressScore, 0)
        XCTAssertEqual(WatchSnapshot.decode(try sent.encoded(), newerThan: previous, at: later), sent)
        let ended = previous.published(at: later.addingTimeInterval(1))
        XCTAssertEqual(WatchPublication(ended, after: sent, observer: true, at: ended.updatedAt, calendar: calendar), .send(ended))
    }

    func testWaterRollbackWaitsForStrictOrderingAndRechecksLatestAmount() {
        let previous = WatchWaterBalance(amount: 250, goal: 2000, updatedAt: now)
        let earlier = now.addingTimeInterval(-300)
        let unchanged = WatchWaterBalance(amount: 250, goal: 2000, updatedAt: earlier)
        let drink = WatchWaterBalance(amount: 500, goal: 2000, updatedAt: earlier)
        let goal = WatchWaterBalance(amount: 250, goal: 2200, updatedAt: now)
        XCTAssertEqual(WatchWaterPublication(unchanged, after: previous, calendar: calendar), .skip)
        XCTAssertEqual(WatchWaterPublication(drink, after: previous, calendar: calendar), .wait(300))
        XCTAssertEqual(WatchWaterPublication(goal, after: previous, calendar: calendar), .wait(0))
        let updated = WatchWaterBalance(amount: 600, goal: 2200, updatedAt: now.addingTimeInterval(0.1))
        XCTAssertEqual(WatchWaterPublication(updated, after: previous, calendar: calendar), .send(updated))
    }

    func testWaterIgnoresBrokenClockAndYesterdayButNeverPublishesInvalidGoal() {
        let current = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: now)
        for offset in [301.0, -86400] {
            let old = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: now.addingTimeInterval(offset))
            XCTAssertEqual(WatchWaterPublication(current, after: old, calendar: calendar), .send(current))
        }
        let invalid = WatchWaterBalance(amount: 0, goal: 1010, updatedAt: now)
        XCTAssertEqual(WatchWaterPublication(invalid, after: current, calendar: calendar), .skip)
    }

    func testWaterClockLeadAcrossMidnightIsStoredButNotShownOrOverwrittenEarly() throws {
        let midnight = now.addingTimeInterval(43200)
        let before = midnight.addingTimeInterval(-300)
        let current = WatchWaterBalance(amount: 750, goal: 2000, updatedAt: before)
        let tomorrow = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: midnight)
        let data = try JSONEncoder().encode(tomorrow)
        let saved = try XCTUnwrap(WatchWaterBalance.decode(data, newerThan: current, at: before, calendar: calendar))
        XCTAssertFalse(saved.isCurrent(at: before, calendar: calendar))
        XCTAssertTrue(saved.isCurrent(at: midnight, calendar: calendar))
        XCTAssertEqual(WatchWaterPublication(current, after: saved, calendar: calendar), .wait(300))
        XCTAssertNil(WatchWaterBalance.decode(try JSONEncoder().encode(current), newerThan: saved, at: before, calendar: calendar))
        XCTAssertNil(WatchWaterBalance.decode(data, newerThan: saved, at: midnight, calendar: calendar))
        XCTAssertNil(WatchWaterBalance.decode(data, newerThan: nil, at: before.addingTimeInterval(-1), calendar: calendar))
        XCTAssertNil(WatchWaterBalance.decode(try JSONEncoder().encode(current), newerThan: nil, at: midnight, calendar: calendar))
    }

    func testWaterDecoderRejectsSameTimeConflictsButRecoversFromInvalidBaselines() throws {
        let previous = WatchWaterBalance(amount: 750, goal: 2000, updatedAt: now)
        let reset = WatchWaterBalance(amount: 0, goal: 2100, updatedAt: now)
        let data = try JSONEncoder().encode(reset)
        XCTAssertNil(WatchWaterBalance.decode(data, newerThan: previous, at: now, calendar: calendar))
        let invalid = [WatchWaterBalance(amount: -1, goal: 2000, updatedAt: now.addingTimeInterval(1)),
                       WatchWaterBalance(amount: 750, goal: 2050, updatedAt: now.addingTimeInterval(1)),
                       WatchWaterBalance(amount: 750, goal: 2000, updatedAt: now.addingTimeInterval(300.125))]
        for bad in invalid {
            let wire = try JSONEncoder().encode(bad)
            XCTAssertNil(WatchWaterBalance.decode(wire, newerThan: previous, at: now, calendar: calendar))
            XCTAssertEqual(WatchWaterBalance.decode(data, newerThan: bad, at: now, calendar: calendar), reset)
        }
    }

    func testStatusScheduleIncludesOnlyDistinctHealthAndWaterBoundaries() {
        let midnight = now.addingTimeInterval(43200)
        let before = midnight.addingTimeInterval(-60)
        let water = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: before)
        let future = WatchWaterBalance(amount: 0, goal: 2000, updatedAt: midnight)
        func dates(_ snapshot: WatchSnapshot?, _ balance: WatchWaterBalance?, at date: Date) -> [Date] {
            WatchSnapshotDisplay.statusDates(snapshot: snapshot, water: balance, at: date, calendar: calendar)
        }
        XCTAssertEqual(dates(nil, nil, at: before), [before])
        XCTAssertEqual(dates(nil, water, at: before), [before, midnight])
        XCTAssertEqual(dates(.clear(at: before), water, at: before), [before, midnight])
        XCTAssertEqual(dates(packet, future, at: before), [before, midnight, midnight.addingTimeInterval(86400)])
        XCTAssertEqual(dates(packet, water, at: midnight), [midnight])
        XCTAssertEqual(dates(packet, future, at: midnight), [midnight, midnight.addingTimeInterval(86400)])
    }

    @MainActor
    func testLostReceiptResendsSameEventAndPhoneConfirmsExactlyOneDrink() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let log = DailyLog(defaults: defaults, now: now, timeZone: calendar.timeZone)
        let event = WatchCheckIn(kind: .water, occurredAt: now, timeZoneID: "GMT", milliliters: 350)
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(event, at: now))
        XCTAssertNil(queue.receive(WatchReceipt(eventID: event.eventID, accepted: true)))
        let live = try XCTUnwrap(queue.transfers(at: now, outstanding: [], reachable: true).first)
        XCTAssertEqual(live.delivery, .live)
        let lost = try XCTUnwrap(log.receive(live.event, at: now))
        let due = try XCTUnwrap(queue.nextRetry(at: now, outstanding: []))
        XCTAssertEqual(due, now.addingTimeInterval(60))
        let retry = try XCTUnwrap(queue.transfers(at: due, outstanding: [], reachable: true).first)
        XCTAssertEqual(retry.delivery, .queued)
        XCTAssertEqual(retry.event, event)
        let receipt = try XCTUnwrap(log.receive(retry.event, at: due))
        XCTAssertTrue(receipt.accepted)
        XCTAssertEqual(receipt, lost)
        XCTAssertEqual(queue.receive(receipt), event)
        XCTAssertNil(queue.receive(lost))
        XCTAssertNil(queue.nextRetry(at: due, outstanding: []))
        XCTAssertEqual(log.counts?.cups, 1)
        XCTAssertEqual(log.counts?.water().value, 350)
    }

    func testRecordRetryExcludesOutstandingExpiredAndExhaustedEvents() throws {
        var queue = WatchOutbox()
        let event = WatchCheckIn(kind: .breathing, occurredAt: now, timeZoneID: "GMT", activeSeconds: 60)
        let old = WatchCheckIn(kind: .water, occurredAt: now.addingTimeInterval(1 - WatchCheckIn.lifetime),
                               timeZoneID: "GMT", milliliters: 100)
        XCTAssertTrue(queue.enqueue(event, at: now))
        XCTAssertTrue(queue.enqueue(old, at: now))
        XCTAssertEqual(queue.transfers(at: now, outstanding: []).count, 2)
        XCTAssertNil(queue.nextRetry(at: now, outstanding: [event.eventID]))
        XCTAssertTrue(queue.finishTransfer(event.eventID, attemptedAt: now, success: false))
        for seconds in [60.0, 120.0] {
            let due = try XCTUnwrap(queue.nextRetry(at: now, outstanding: []))
            XCTAssertEqual(due, now.addingTimeInterval(seconds))
            XCTAssertEqual(queue.transfers(at: due, outstanding: []).map(\.event), [event])
        }
        XCTAssertNil(queue.nextRetry(at: now.addingTimeInterval(180), outstanding: []))
        XCTAssertEqual(queue.pending.first?.attempts, 3)
    }
}
