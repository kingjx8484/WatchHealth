import Foundation
import XCTest
@testable import WatchHealth

final class WatchRecordTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 43200)

    private func drink(_ amount: Int, offset: TimeInterval = 0) -> WatchCheckIn {
        WatchCheckIn(kind: .water, occurredAt: now.addingTimeInterval(offset), timeZoneID: "GMT", milliliters: amount)
    }

    func testPresetSelectionKeepsOnlyWatchOptionsAndAcceptsPhoneIntegers() {
        XCTAssertEqual(WaterServing.presets, [100, 200, 250, 350, 500])
        for amount in WaterServing.presets {
            XCTAssertEqual(WaterServing.watchSelection(amount), amount)
            XCTAssertEqual(GoalSetting.cup.validated(amount), amount)
        }
        for amount in [10, 11, 251, 999, 2000] {
            XCTAssertEqual(WaterServing.parse(" \(amount) "), amount)
            XCTAssertEqual(GoalSetting.cup.validated(amount), amount)
            XCTAssertEqual(WaterServing.watchSelection(amount), 250)
        }
        for input in ["", " ", "0", "9", "2001", "-100", "+250", "25.0", "2 50", "12毫升", String(repeating: "9", count: 80)] {
            XCTAssertNil(WaterServing.parse(input), input)
        }
    }

    @MainActor
    func testCardAndSettingsShareOneSavedSelectionIndependentOfWatch() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let card = GoalPreferences(defaults: defaults)
        card[.cup] = 350
        let settings = GoalPreferences(defaults: defaults)
        XCTAssertEqual(settings[.cup], 350)
        var draft = GoalChange(setting: .cup, goals: settings.values)
        draft.proposed = 317
        XCTAssertEqual(GoalPreferences(defaults: defaults)[.cup], 350)
        settings.confirm(draft)
        defaults.set(500, forKey: WaterServing.watchKey)
        let saved = GoalPreferences(defaults: defaults)
        XCTAssertEqual(saved[.cup], 317)
        XCTAssertEqual(CheckIns().waterLabels(using: saved.values).add, "+ 317 毫升")
        XCTAssertEqual(WaterServing.watchSelection(defaults.integer(forKey: WaterServing.watchKey)), 500)
        XCTAssertEqual(WaterServing.watchSelection(0), 250)
    }

    func testMixedVolumesUndoByActualTimeNotDeliveryOrderOrNewSelection() {
        var counts = CheckIns()
        counts.drink(137, at: now)
        counts.drink(500, at: now.addingTimeInterval(20))
        counts.drink(350, at: now.addingTimeInterval(10))
        counts.drink(9)
        counts.drink(2001)
        var goals = DailyGoals()
        goals[.cup] = 100
        XCTAssertEqual(counts.cups, 3)
        XCTAssertEqual(counts.water(using: goals).value, 987)
        for expected in [487.0, 137.0, 0.0, 0.0] {
            counts.undoDrink()
            XCTAssertEqual(counts.water(using: goals).value, expected)
        }
        XCTAssertFalse(counts.canUndoDrink)
    }

    @MainActor
    func testLegacyCountsFreezeAtOriginalCapacityAcrossRestartsAndDays() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let yesterday = now.addingTimeInterval(-86400)
        defaults.set(375, forKey: GoalSetting.cup.configuration.key)
        for day in [now, yesterday] {
            let key = CheckIns.dayKey(at: day, timeZone: zone)
            defaults.set(2, forKey: key + ".cups")
            defaults.set(1, forKey: key + ".breaths")
        }
        let log = DailyLog(defaults: defaults, now: now, timeZone: zone)
        XCTAssertEqual(log.counts?.water().value, 750)
        defaults.set(150, forKey: GoalSetting.cup.configuration.key)
        log.record(at: now, timeZone: zone) { $0.drink(113) }
        let restored = DailyLog(defaults: defaults, now: now, timeZone: zone)
        XCTAssertEqual(restored.counts?.water().value, 863)
        for expected in [750.0, 375.0, 0.0] {
            restored.record(at: now, timeZone: zone) { $0.undoDrink() }
            XCTAssertEqual(restored.counts?.water().value, expected)
        }
        XCTAssertEqual(restored.counts?.breaths, 1)
        XCTAssertEqual(restored.previewCounts(at: yesterday, timeZone: zone)?.water().value, 750)
    }

    func testWatchPayloadRoundTripsActualVolumeAndRejectsMalformedEvents() throws {
        for amount in WaterServing.presets {
            let event = drink(amount)
            let data = try JSONEncoder().encode(event)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(fields["milliliters"] as? Int, amount)
            XCTAssertEqual(fields["version"] as? Int, 1)
            XCTAssertEqual(try JSONDecoder().decode(WatchCheckIn.self, from: data), event)
        }
        var wrong = drink(250)
        wrong.version = 2
        var extra = drink(350)
        extra.activeSeconds = 60
        let badZone = WatchCheckIn(kind: .water, occurredAt: now, timeZoneID: "Unknown/Invalid", milliliters: 350)
        var counts = CheckIns()
        for invalid in [wrong, extra, badZone, drink(251), drink(0), drink(500, offset: 301), drink(200, offset: -604801)] {
            XCTAssertFalse(counts.merge(invalid, at: now))
        }
        XCTAssertEqual(counts, CheckIns())
        XCTAssertNotNil(drink(100, offset: -604800).validatedZone(at: now))
        XCTAssertNotNil(drink(200, offset: 300).validatedZone(at: now))
    }

    @MainActor
    func testDuplicateAfterRestartOrUndoReturnsReceiptWithoutRecounting() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let log = DailyLog(defaults: defaults, now: now, timeZone: zone)
        let earlier = drink(100, offset: -30)
        let later = drink(350, offset: -10)
        log.record(at: now, timeZone: zone) { $0.drink(223, at: self.now.addingTimeInterval(-20)) }
        for event in [later, earlier, earlier] {
            XCTAssertEqual(log.receive(event, at: now), WatchReceipt(eventID: event.eventID, accepted: true))
        }
        XCTAssertEqual(log.counts?.cups, 3)
        XCTAssertEqual(log.counts?.water().value, 673)
        log.record(at: now, timeZone: zone) { $0.undoDrink() }
        let restored = DailyLog(defaults: defaults, now: now, timeZone: zone)
        XCTAssertEqual(restored.receive(later, at: now)?.accepted, true)
        XCTAssertEqual(restored.counts?.water().value, 323)
        XCTAssertEqual(restored.receive(earlier, at: now)?.accepted, true)
        XCTAssertEqual(restored.counts?.cups, 2)
    }

    @MainActor
    func testLateRecordUsesEventTimeZoneAndNeverSwitchesLoadedDay() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let west = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let instant = Date(timeIntervalSince1970: 3600)
        let log = DailyLog(defaults: defaults, now: now, timeZone: utc)
        log.record(at: now, timeZone: utc) { $0.drink(125) }
        let event = WatchCheckIn(kind: .water, occurredAt: instant, timeZoneID: west.identifier, milliliters: 500)
        XCTAssertEqual(log.receive(event, at: now)?.accepted, true)
        XCTAssertTrue(log.isCurrent(at: now, timeZone: utc))
        XCTAssertEqual(log.date, now)
        XCTAssertEqual(log.counts?.water().value, 125)
        XCTAssertEqual(log.previewCounts(at: instant, timeZone: west)?.water().value, 500)
    }

    @MainActor
    func testUnreadableDayDoesNotAcknowledgeOrReplaceExistingRecords() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let key = CheckIns.dayKey(at: now, timeZone: zone) + ".records"
        let unreadable = Data([0, 1, 2])
        defaults.set(unreadable, forKey: key)
        let log = DailyLog(defaults: defaults, now: now, timeZone: zone)
        XCTAssertNil(log.counts)
        XCTAssertNil(log.previewCounts(at: now, timeZone: zone))
        XCTAssertFalse(log.record(at: now, timeZone: zone) { $0.finishBreathing() })
        XCTAssertNil(log.receive(drink(500), at: now))
        XCTAssertEqual(log.receive(drink(0), at: now)?.accepted, false)
        XCTAssertEqual(defaults.data(forKey: key), unreadable)
    }

    @MainActor
    func testMissingDayIsZeroButMalformedStorageCannotReviveLegacyCups() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let log = DailyLog(defaults: defaults, now: now, timeZone: zone)
        XCTAssertEqual(log.counts?.water().value, 0)
        let tomorrow = now.addingTimeInterval(86400)
        let key = CheckIns.dayKey(at: tomorrow, timeZone: zone)
        defaults.set(3, forKey: key + ".cups")
        defaults.set("损坏的记录", forKey: key + ".records")
        XCTAssertNil(log.previewCounts(at: tomorrow, timeZone: zone))
        XCTAssertEqual(log.counts?.cups, 0)
        XCTAssertFalse(log.record(at: tomorrow, timeZone: zone) { $0.drink(350) })
        XCTAssertNil(log.counts)
        XCTAssertEqual(defaults.string(forKey: key + ".records"), "损坏的记录")
        defaults.set(try JSONEncoder().encode(CheckIns(cups: 1)), forKey: key + ".records")
        log.load(at: tomorrow, timeZone: zone)
        XCTAssertEqual(log.counts?.water().value, 250)
    }

    func testDayDecoderRejectsInvalidAmountsChronologyAndCounterOverflow() throws {
        var counts = CheckIns()
        counts.drink(350, at: now)
        counts.drink(200, at: now.addingTimeInterval(1))
        let data = try JSONEncoder().encode(counts)
        XCTAssertEqual(CheckIns.decode(data), counts)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let drinks = try XCTUnwrap(original["drinks"] as? [[String: Any]])
        var invalid = try XCTUnwrap(drinks.first)
        invalid["milliliters"] = 0
        for values in [[invalid], Array(drinks.reversed())] {
            var edited = original
            edited["drinks"] = values
            XCTAssertNil(CheckIns.decode(try JSONSerialization.data(withJSONObject: edited)))
        }
        for (field, value) in [("breaths", -1), ("legacyCups", Int.max), ("legacyCapacity", 2001)] {
            var edited = original
            edited[field] = value
            XCTAssertNil(CheckIns.decode(try JSONSerialization.data(withJSONObject: edited)), field)
        }
    }

    func testUnavailableLogHasNoHabitProgressOrInventedWaterPreview() {
        let habits = DailyHabits(sleepSeconds: nil, steps: 0, daylight: nil, exercise: nil, breaths: nil)
        XCTAssertNil(habits.breathing.fraction)
        XCTAssertEqual(MetricFormatter.progressValue(habits.breathing), "—")
        XCTAssertEqual(MetricFormatter.progressValue(habits.steps), "0")
        var change = GoalChange(setting: .cup, goals: DailyGoals())
        change.proposed = 350
        XCTAssertEqual(change.waterImpact(counts: nil), "今日喝水记录读取失败。下一杯：250 → 350 毫升")
    }

    func testOutboxPersistsAndRetriesSameIDOnlyOutsideOutstandingTransfers() throws {
        let event = drink(350)
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(event, at: now))
        XCTAssertFalse(queue.enqueue(event, at: now))
        XCTAssertEqual(queue.transfers(at: now, outstanding: []).map(\.event), [event])
        let data = try JSONEncoder().encode(queue)
        var restored = try JSONDecoder().decode(WatchOutbox.self, from: data)
        XCTAssertEqual(restored.pending.count, 1)
        XCTAssertTrue(restored.transfers(at: now.addingTimeInterval(59), outstanding: []).isEmpty)
        XCTAssertTrue(restored.transfers(at: now.addingTimeInterval(60), outstanding: [event.eventID], manual: true).isEmpty)
        for seconds in [60.0, 120.0] {
            XCTAssertEqual(restored.transfers(at: now.addingTimeInterval(seconds), outstanding: []).map(\.event), [event])
        }
        XCTAssertTrue(restored.transfers(at: now.addingTimeInterval(180), outstanding: []).isEmpty)
        XCTAssertEqual(restored.transfers(at: now.addingTimeInterval(180), outstanding: [], manual: true).map(\.event), [event])
        XCTAssertNil(restored.receive(WatchReceipt(eventID: UUID(), accepted: true)))
        XCTAssertEqual(restored.receive(WatchReceipt(eventID: event.eventID, accepted: true)), event)
        XCTAssertTrue(restored.pending.isEmpty)
    }

    func testOutboxRetiresOnlyExpiredOrExplicitlyRejectedEvents() {
        var queue = WatchOutbox()
        let old = drink(100, offset: -604800)
        let current = drink(200)
        XCTAssertTrue(queue.enqueue(old, at: now))
        XCTAssertTrue(queue.enqueue(current, at: now))
        XCTAssertEqual(queue.removeExpired(at: now), 0)
        XCTAssertEqual(queue.removeExpired(at: now.addingTimeInterval(1)), 1)
        XCTAssertEqual(queue.pending.map(\.event), [current])
        XCTAssertNil(queue.receive(WatchReceipt(eventID: current.eventID, accepted: false)))
        XCTAssertEqual(queue.transfers(at: now.addingTimeInterval(1), outstanding: []).map(\.event), [current])
        XCTAssertNil(queue.receive(WatchReceipt(version: 2, eventID: current.eventID, accepted: true)))
        XCTAssertEqual(queue.receive(WatchReceipt(eventID: current.eventID, accepted: false)), current)
        XCTAssertTrue(queue.pending.isEmpty)
    }

    func testPhoneBalanceCapsRingAndHidesAfterMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let balance = WatchWaterBalance(amount: 350, goal: 2000, updatedAt: now)
        XCTAssertEqual(balance.fraction, 0.175, accuracy: 0.0001)
        XCTAssertTrue(balance.isCurrent(at: now, calendar: calendar))
        XCTAssertFalse(balance.isCurrent(at: now.addingTimeInterval(43200), calendar: calendar))
        XCTAssertTrue(balance.matches(WatchWaterBalance(amount: 350, goal: 2000, updatedAt: now.addingTimeInterval(10)), calendar: calendar))
        XCTAssertFalse(balance.matches(WatchWaterBalance(amount: 350, goal: 2100, updatedAt: now), calendar: calendar))
        XCTAssertEqual(WatchWaterBalance(amount: 2100, goal: 2000, updatedAt: now).fraction, 1)
        XCTAssertFalse(WatchWaterBalance(amount: 0, goal: 0, updatedAt: now).isCurrent(at: now))
        XCTAssertFalse(WatchWaterBalance(amount: 0, goal: 1001, updatedAt: now).isCurrent(at: now))
        XCTAssertFalse(WatchWaterBalance(amount: -1, goal: 2000, updatedAt: now).isCurrent(at: now))
        XCTAssertTrue(WatchWaterBalance(amount: 0, goal: 2000, updatedAt: now).isCurrent(at: now))
    }

    func testOnlyCompletedMinuteIsAcceptedAndDoesNotChangeWater() {
        var session = BreathingSession()
        session.setActive(true, at: 0)
        session.setActive(false, at: 20)
        session.setActive(true, at: 100)
        XCTAssertFalse(session.complete(at: 139.99))
        XCTAssertTrue(session.complete(at: 140))
        XCTAssertFalse(session.complete(at: 141))
        var counts = CheckIns(cups: 1)
        var event = WatchCheckIn(kind: .breathing, occurredAt: now, timeZoneID: "GMT", activeSeconds: 59)
        XCTAssertFalse(counts.merge(event, at: now))
        event.activeSeconds = 60
        XCTAssertTrue(counts.merge(event, at: now))
        XCTAssertTrue(counts.merge(event, at: now))
        XCTAssertEqual(counts.breaths, 1)
        XCTAssertEqual(counts.water().value, 250)
    }

    func testCheckInAndReceiptWireFormatsRemainDistinct() throws {
        let fixture = #"{"version":1,"eventID":"00000000-0000-0000-0000-000000000001","kind":"water","occurredAt":123.5,"timeZoneID":"GMT","milliliters":350}"#
        let event = try XCTUnwrap(WatchCheckIn.decode(Data(fixture.utf8)))
        XCTAssertEqual(event.occurredAt, Date(timeIntervalSinceReferenceDate: 123.5))
        XCTAssertEqual(event.title, "喝水 350 毫升")
        XCTAssertEqual(WatchCheckIn.decode(try JSONEncoder().encode(event)), event)
        XCTAssertNil(WatchReceipt.decode(Data(fixture.utf8)))
        XCTAssertNotEqual(WatchReceipt.key, WatchCheckIn.key)
        for accepted in [false, true] {
            let receipt = WatchReceipt(eventID: event.eventID, accepted: accepted)
            let data = try JSONEncoder().encode(receipt)
            XCTAssertEqual(WatchReceipt.decode(data), receipt)
            XCTAssertNil(WatchCheckIn.decode(data))
        }
    }

    func testQuickRecordWireKeysSeparateServingDurationAndReceipt() throws {
        let fixture = #"{"version":1,"eventID":"00000000-0000-0000-0000-000000000002","kind":"breathing","occurredAt":123.5,"timeZoneID":"GMT","activeSeconds":60,"extra":1}"#
        let breath = try XCTUnwrap(WatchCheckIn.decode(Data(fixture.utf8)))
        let date = Date(timeIntervalSinceReferenceDate: 123.5)
        XCTAssertEqual(breath.occurredAt, date)
        XCTAssertEqual(breath.kind, .breathing)
        XCTAssertNotNil(breath.validatedZone(at: date))
        XCTAssertNil(breath.milliliters)
        let common: Set<String> = ["version", "eventID", "kind", "occurredAt", "timeZoneID"]
        for event in [breath, drink(350)] {
            let encoded = try JSONEncoder().encode(event)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let quantity = event.kind == .water ? "milliliters" : "activeSeconds"
            XCTAssertEqual(Set(fields.keys), common.union([quantity]))
            XCTAssertEqual(fields[quantity] as? Int, event.kind == .water ? 350 : 60)
            XCTAssertEqual(fields["eventID"] as? String, event.eventID.uuidString)
            XCTAssertEqual(fields["occurredAt"] as? Double, event.occurredAt.timeIntervalSinceReferenceDate)
        }
        let receipt = WatchReceipt(eventID: breath.eventID, accepted: false)
        let data = try JSONEncoder().encode(receipt)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["version", "eventID", "accepted"]))
        XCTAssertEqual(fields["accepted"] as? Bool, false)
        XCTAssertEqual(fields["eventID"] as? String, breath.eventID.uuidString)
    }

    func testWrongCheckInAndReceiptTypesDoNotDecodeAsValidMessages() throws {
        let event = drink(250)
        let source = try JSONEncoder().encode(event)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: source) as? [String: Any])
        let malformed: [(String, Any)] = [("version", "1"), ("eventID", "invalid"), ("kind", "unknown"),
                                          ("occurredAt", "123"), ("timeZoneID", 0), ("milliliters", 250.5)]
        for (key, value) in malformed {
            var changed = fields
            changed[key] = value
            XCTAssertNil(WatchCheckIn.decode(try JSONSerialization.data(withJSONObject: changed)), key)
        }
        let invalidReceipt: [(String, Any)] = [("version", NSNull()), ("eventID", "invalid"),
                                               ("accepted", "false"), ("accepted", 1), ("accepted", NSNull())]
        for (key, value) in invalidReceipt {
            var changed: [String: Any] = ["version": 1, "eventID": event.eventID.uuidString, "accepted": true]
            changed[key] = value
            XCTAssertNil(WatchReceipt.decode(try JSONSerialization.data(withJSONObject: changed)), key)
        }
    }

    @MainActor
    func testRejectedQuantitiesReturnNegativeReceiptsWithoutConsumingTheID() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let log = DailyLog(defaults: defaults, now: now, timeZone: zone)
        let valid = drink(200)
        let invalid = [
            WatchCheckIn(eventID: valid.eventID, kind: .water, occurredAt: now, timeZoneID: "GMT"),
            WatchCheckIn(eventID: valid.eventID, kind: .water, occurredAt: now, timeZoneID: "GMT", milliliters: 251),
            WatchCheckIn(eventID: valid.eventID, kind: .breathing, occurredAt: now, timeZoneID: "GMT", activeSeconds: 61),
            WatchCheckIn(eventID: valid.eventID, kind: .breathing, occurredAt: now, timeZoneID: "GMT",
                         milliliters: 200, activeSeconds: 60)
        ]
        var queue = WatchOutbox()
        for event in invalid {
            let received = try XCTUnwrap(WatchCheckIn.decode(JSONEncoder().encode(event)))
            XCTAssertFalse(queue.enqueue(received, at: now))
            XCTAssertEqual(log.receive(received, at: now), WatchReceipt(eventID: valid.eventID, accepted: false))
        }
        XCTAssertTrue(queue.pending.isEmpty)
        XCTAssertEqual(log.counts, CheckIns())
        XCTAssertNil(defaults.object(forKey: CheckIns.dayKey(at: now, timeZone: zone) + ".records"))
        XCTAssertEqual(log.receive(valid, at: now), WatchReceipt(eventID: valid.eventID, accepted: true))
        XCTAssertEqual(log.counts?.water().value, 200)
        XCTAssertEqual(log.counts?.breaths, 0)
    }

    func testRestoredMixedOutboxMatchesReversedReceiptsByIDOnly() throws {
        let water = drink(100)
        let breath = WatchCheckIn(kind: .breathing, occurredAt: now, timeZoneID: "GMT", activeSeconds: 60)
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(water, at: now))
        XCTAssertTrue(queue.enqueue(breath, at: now))
        XCTAssertEqual(queue.transfers(at: now, outstanding: []).map(\.event), [water, breath])
        var restored = try XCTUnwrap(WatchOutbox.restore(from: JSONEncoder().encode(queue)))
        let rejection = WatchReceipt(eventID: breath.eventID, accepted: false)
        XCTAssertEqual(restored.receive(rejection), breath)
        XCTAssertNil(restored.receive(WatchReceipt(eventID: breath.eventID, accepted: true)))
        XCTAssertFalse(restored.finishTransfer(breath.eventID, attemptedAt: now, success: true))
        XCTAssertEqual(restored.pending.map(\.event), [water])
        let due = now.addingTimeInterval(60)
        XCTAssertEqual(restored.transfers(at: due, outstanding: []).map(\.event), [water])
        XCTAssertEqual(restored.receive(WatchReceipt(eventID: water.eventID, accepted: true)), water)
        XCTAssertTrue(restored.pending.isEmpty)
        XCTAssertNil(restored.nextRetry(at: due, outstanding: []))
    }

    func testMalformedEventsAndForeignReceiptCannotClearPendingWater() throws {
        let event = drink(200)
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(event, at: now))
        let data = try JSONEncoder().encode(event)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["eventID", "occurredAt", "kind", "timeZoneID", "version"] {
            var incomplete = fields
            incomplete.removeValue(forKey: key)
            XCTAssertNil(WatchCheckIn.decode(try JSONSerialization.data(withJSONObject: incomplete)), key)
        }
        XCTAssertNil(WatchCheckIn.decode(nil))
        XCTAssertNil(WatchCheckIn.decode(Data([0xff])))
        let foreign = WatchReceipt(version: 2, eventID: event.eventID, accepted: true)
        XCTAssertNil(WatchReceipt.decode(try JSONEncoder().encode(foreign)))
        XCTAssertNil(queue.receive(WatchReceipt(eventID: UUID(), accepted: true)))
        XCTAssertEqual(queue.pending.map(\.event), [event])
    }

    func testReachableMessageFallsBackOnceWithOriginalIDAfterReactivation() throws {
        let event = drink(500)
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(event, at: now))
        let live = try XCTUnwrap(queue.transfers(at: now, outstanding: [], reachable: true).first)
        XCTAssertEqual(live.delivery, .live)
        XCTAssertEqual(live.message, "喝水 500 毫升已发送，待手机确认。")
        XCTAssertTrue(queue.deferTransfer(event.eventID, attemptedAt: now, delivery: .live))
        XCTAssertFalse(queue.deferTransfer(event.eventID, attemptedAt: now, delivery: .live))
        let data = try JSONEncoder().encode(queue)
        var restored = try JSONDecoder().decode(WatchOutbox.self, from: data)
        let later = now.addingTimeInterval(1)
        XCTAssertTrue(restored.transfers(at: later, outstanding: [event.eventID], reachable: true).isEmpty)
        let fallback = try XCTUnwrap(restored.transfers(at: later, outstanding: [], reachable: true).first)
        XCTAssertEqual(fallback.delivery, .queued)
        XCTAssertEqual(fallback.event, event)
        XCTAssertEqual(fallback.attempts, 1)
        XCTAssertEqual(fallback.message, "喝水 500 毫升已排队，等待同步。")
        XCTAssertTrue(restored.transfers(at: later, outstanding: []).isEmpty)
    }

    func testOfflineTransportCompletionNeverClaimsPhoneHasRecorded() throws {
        let event = drink(100)
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(event, at: now))
        let transfer = try XCTUnwrap(queue.transfers(at: now, outstanding: [], reachable: false).first)
        XCTAssertEqual(transfer.delivery, .queued)
        XCTAssertTrue(queue.finishTransfer(event.eventID, attemptedAt: now, success: true))
        XCTAssertEqual(queue.pending.first?.message, "喝水 100 毫升已发送，待手机确认。")
        XCTAssertEqual(queue.pending.count, 1)
        let receipt = WatchReceipt(eventID: event.eventID, accepted: true)
        XCTAssertEqual(queue.receive(receipt), event)
        XCTAssertFalse(queue.finishTransfer(event.eventID, attemptedAt: now, success: false))
        XCTAssertNil(queue.receive(receipt))
        XCTAssertTrue(queue.pending.isEmpty)
    }

    func testManualRetryDoesNotDuplicateLiveMessageOrDelayItsFailureFallback() throws {
        let event = drink(350)
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(event, at: now))
        let first = try XCTUnwrap(queue.transfers(at: now, outstanding: [], reachable: true).first)
        let later = now.addingTimeInterval(59)
        XCTAssertTrue(queue.transfers(at: later, outstanding: [], manual: true).isEmpty)
        XCTAssertEqual(queue.pending, [first])
        XCTAssertTrue(queue.deferTransfer(event.eventID, attemptedAt: now, delivery: .live))
        let fallback = try XCTUnwrap(queue.transfers(at: later, outstanding: []).first)
        XCTAssertEqual(fallback.delivery, .queued)
        XCTAssertEqual(fallback.event, event)
        XCTAssertEqual(fallback.attempts, 1)
    }

    func testLateCallbacksCannotChangeANewerAttemptOrReviveConfirmedItems() throws {
        var queue = WatchOutbox()
        let event = drink(250)
        XCTAssertTrue(queue.enqueue(event, at: now))
        XCTAssertEqual(queue.transfers(at: now, outstanding: [], reachable: true).first?.delivery, .live)
        let later = now.addingTimeInterval(60)
        let retry = try XCTUnwrap(queue.transfers(at: later, outstanding: [], reachable: true).first)
        XCTAssertEqual(retry.delivery, .queued)
        XCTAssertEqual(retry.event, event)
        XCTAssertFalse(queue.deferTransfer(event.eventID, attemptedAt: now, delivery: .live))
        XCTAssertFalse(queue.finishTransfer(event.eventID, attemptedAt: now, success: true))
        XCTAssertTrue(queue.finishTransfer(event.eventID, attemptedAt: later, success: false))
        XCTAssertEqual(queue.pending.first?.message, "喝水 250 毫升发送失败，已保留，请重试。")
        XCTAssertEqual(queue.receive(WatchReceipt(eventID: event.eventID, accepted: true)), event)
        XCTAssertFalse(queue.deferTransfer(event.eventID, attemptedAt: later, delivery: .queued))
        XCTAssertTrue(queue.transfers(at: later, outstanding: [], manual: true).isEmpty)
    }

    func testExpiredDeferredEventIsNotSentOrConfirmedAlongsideNewWater() {
        let expired = drink(200, offset: -WatchCheckIn.lifetime)
        let fresh = drink(350)
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(expired, at: now))
        XCTAssertEqual(queue.transfers(at: now, outstanding: [], reachable: true).first?.delivery, .live)
        XCTAssertTrue(queue.deferTransfer(expired.eventID, attemptedAt: now, delivery: .live))
        XCTAssertTrue(queue.enqueue(fresh, at: now))
        let later = now.addingTimeInterval(0.5)
        XCTAssertEqual(queue.transfers(at: later, outstanding: [], manual: true).map(\.event), [fresh])
        XCTAssertEqual(queue.removeExpired(at: later), 1)
        XCTAssertNil(queue.receive(WatchReceipt(eventID: expired.eventID, accepted: true)))
        XCTAssertEqual(queue.pending.map(\.event), [fresh])
    }

    func testLegacyPendingQueueWithoutDeliveryFieldRestoresAndFallsBackToBackground() throws {
        var queue = WatchOutbox()
        let event = drink(250)
        XCTAssertTrue(queue.enqueue(event, at: now))
        _ = queue.transfers(at: now, outstanding: [])
        let data = try JSONEncoder().encode(queue)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try XCTUnwrap(root["pending"] as? [[String: Any]])
        var item = try XCTUnwrap(items.first)
        item.removeValue(forKey: "delivery")
        root["pending"] = [item]
        let old = try JSONSerialization.data(withJSONObject: root)
        var restored = try XCTUnwrap(WatchOutbox.restore(from: old))
        XCTAssertEqual(restored.pending.first?.event, event)
        XCTAssertEqual(restored.pending.first?.message, "喝水 250 毫升已排队，等待同步。")
        let retry = restored.transfers(at: now.addingTimeInterval(60), outstanding: [], reachable: true)
        XCTAssertEqual(retry.first?.delivery, .queued)
        XCTAssertEqual(retry.first?.attempts, 2)
    }

    func testOutboxRestoreDistinguishesFirstLaunchFromUnreadableOrDuplicateQueue() throws {
        XCTAssertEqual(WatchOutbox.restore(from: nil), WatchOutbox())
        XCTAssertNil(WatchOutbox.restore(from: Data([0xff])))
        XCTAssertNil(WatchOutbox.restore(from: "不可读"))
        var queue = WatchOutbox()
        XCTAssertTrue(queue.enqueue(drink(100), at: now))
        let data = try JSONEncoder().encode(queue)
        XCTAssertEqual(WatchOutbox.restore(from: data), queue)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try XCTUnwrap(root["pending"] as? [[String: Any]])
        root["pending"] = items + items
        XCTAssertNil(WatchOutbox.restore(from: try JSONSerialization.data(withJSONObject: root)))
    }

    func testRestoredDeliveryRequiresAConsistentAttemptWithoutExpiringValidHistory() throws {
        var queue = WatchOutbox()
        let event = drink(250, offset: -WatchCheckIn.lifetime)
        XCTAssertTrue(queue.enqueue(event, at: now))
        let live = try XCTUnwrap(queue.transfers(at: now, outstanding: [], reachable: true).first)
        XCTAssertEqual(live.delivery, .live)
        let data = try JSONEncoder().encode(queue)
        XCTAssertEqual(WatchOutbox.restore(from: data), queue)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try XCTUnwrap(root["pending"] as? [[String: Any]])
        let original = try XCTUnwrap(items.first)
        let changes: [(inout [String: Any]) -> Void] = [
            { $0["attempts"] = 0 }, { $0["attempts"] = 2 }, { $0["lastAttempt"] = nil },
            { $0["lastAttempt"] = self.now.timeIntervalSinceReferenceDate + 1 }
        ]
        for change in changes {
            var item = original
            change(&item)
            let invalid = try JSONSerialization.data(withJSONObject: ["pending": [item]])
            XCTAssertNil(WatchOutbox.restore(from: invalid))
        }
    }

    func testExpiredRestoredItemDoesNotBlockFreshRecord() throws {
        var queue = WatchOutbox()
        let old = drink(200, offset: -WatchCheckIn.lifetime)
        let fresh = drink(250)
        XCTAssertTrue(queue.enqueue(old, at: now))
        XCTAssertTrue(queue.enqueue(fresh, at: now))
        var restored = try XCTUnwrap(WatchOutbox.restore(from: try JSONEncoder().encode(queue)))
        let later = now.addingTimeInterval(1)
        XCTAssertEqual(restored.removeExpired(at: later), 1)
        XCTAssertEqual(restored.transfers(at: later, outstanding: [], reachable: true).map(\.event), [fresh])
    }

    func testWatchBreathingOnlyBuildsOnePayloadAtActiveMinuteBoundary() throws {
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var practice = BreathingSession()
        practice.setActive(true, at: 10)
        XCTAssertNil(practice.completedCheckIn(at: 10, now: now, timeZone: zone))
        practice.setActive(false, at: 40)
        XCTAssertNil(practice.completedCheckIn(at: 100, now: now, timeZone: zone))
        practice.setActive(true, at: 100)
        XCTAssertNil(practice.completedCheckIn(at: 129.9, now: now, timeZone: zone))
        let completion = now.addingTimeInterval(120)
        let event = try XCTUnwrap(practice.completedCheckIn(at: 130, now: completion, timeZone: zone))
        XCTAssertNil(practice.completedCheckIn(at: 131, now: completion, timeZone: zone))
        XCTAssertEqual(event.kind, .breathing)
        XCTAssertEqual(event.activeSeconds, 60)
        XCTAssertNil(event.milliliters)
        XCTAssertEqual(event.occurredAt, completion)
        XCTAssertEqual(event.title, "慢呼吸 1 分钟")
        XCTAssertEqual(WatchCheckIn.decode(try JSONEncoder().encode(event)), event)
    }

    @MainActor
    func testDuplicateLiveAndOfflineBreathingUseCompletionDayAndReturnSameReceipt() async throws {
        let name = "WatchHealthTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let before = Date(timeIntervalSince1970: 86370)
        let after = before.addingTimeInterval(60)
        var practice = BreathingSession()
        practice.setActive(true, at: 0)
        let event = try XCTUnwrap(practice.completedCheckIn(at: 60, now: after, timeZone: zone))
        let payload = try JSONEncoder().encode(event)
        let log = DailyLog(defaults: defaults, now: after, timeZone: zone)
        let first = try XCTUnwrap(log.receive(try XCTUnwrap(WatchCheckIn.decode(payload)), at: after))
        XCTAssertTrue(first.accepted)
        let restored = DailyLog(defaults: defaults, now: after, timeZone: zone)
        let replay = try XCTUnwrap(WatchCheckIn.decode(payload))
        XCTAssertEqual(restored.receive(replay, at: after.addingTimeInterval(1)), first)
        XCTAssertEqual(restored.counts?.breaths, 1)
        XCTAssertEqual(restored.counts?.cups, 0)
        XCTAssertEqual(restored.previewCounts(at: before, timeZone: zone)?.breaths, 0)
    }
}
