import Foundation
import Observation

struct CheckIns: Codable, Equatable {
    private struct Drink: Codable, Equatable {
        let milliliters: Int
        let occurredAt: Date
    }

    private var legacyCups: Int
    private let legacyCapacity: Int
    private var drinks: [Drink] = []
    private var received: Set<UUID> = []
    private var receivedEvents: [WatchCheckIn]?
    private(set) var breaths: Int

    init(cups: Int = 0, breaths: Int = 0, legacyCapacity: Int = WaterServing.standard) {
        legacyCups = max(0, cups)
        self.legacyCapacity = cups > 0 ? GoalSetting.cup.validated(legacyCapacity) : WaterServing.standard
        self.breaths = max(0, breaths)
    }

    var cups: Int { legacyCups + drinks.count }

    static func decode(_ data: Data) -> CheckIns? {
        guard let entries = try? JSONDecoder().decode(Self.self, from: data),
              entries.legacyCups >= 0, entries.legacyCups <= Int.max - entries.drinks.count,
              WaterServing.range.contains(entries.legacyCapacity), entries.breaths >= 0 else { return nil }
        var previous: Date?
        for drink in entries.drinks {
            guard WaterServing.range.contains(drink.milliliters), drink.occurredAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
            if let previous, drink.occurredAt < previous { return nil }
            previous = drink.occurredAt
        }
        var verified: Set<UUID> = []
        for event in entries.receivedEvents ?? [] {
            guard event.payloadZone != nil, entries.received.contains(event.eventID),
                  verified.insert(event.eventID).inserted else { return nil }
        }
        return entries
    }

    func water(using goals: DailyGoals = DailyGoals()) -> GoalProgress {
        let amount = drinks.reduce(Double(legacyCups) * Double(legacyCapacity)) { $0 + Double($1.milliliters) }
        return GoalProgress(amount, goal: Double(goals[.water]))
    }

    var waterCaption: String { "今日喝水 · \(cups) 杯" }
    var breathingCaption: String { "慢呼吸 · 今天 \(breaths) 次" }
    var canUndoDrink: Bool { cups > 0 }

    func waterLabels(using goals: DailyGoals) -> (amount: String, add: String) {
        let progress = water(using: goals)
        let amount = "\(MetricFormatter.number(progress.value)) / \(MetricFormatter.number(progress.goal)) 毫升"
        return (amount, "+ \(goals[.cup]) 毫升")
    }

    mutating func drink(_ milliliters: Int = WaterServing.standard, at date: Date = Date()) {
        guard WaterServing.range.contains(milliliters), cups < Int.max else { return }
        let index = drinks.firstIndex { $0.occurredAt > date } ?? drinks.endIndex
        drinks.insert(Drink(milliliters: milliliters, occurredAt: date), at: index)
    }

    mutating func undoDrink() {
        if drinks.popLast() == nil, legacyCups > 0 { legacyCups -= 1 }
    }

    mutating func finishBreathing() { if breaths < Int.max { breaths += 1 } }

    enum Admission { case insert, replay, conflict, reject }

    func admission(for event: WatchCheckIn, at now: Date) -> Admission {
        guard event.payloadZone != nil else { return .reject }
        if received.contains(event.eventID) {
            return receivedEvents?.contains(event) == true ? .replay : .conflict
        }
        return event.validatedZone(at: now) == nil ? .reject : .insert
    }

    mutating func merge(_ event: WatchCheckIn, at now: Date) -> Bool {
        switch admission(for: event, at: now) {
        case .replay: return true
        case .conflict, .reject: return false
        case .insert: break
        }
        switch event.kind {
        case .water:
            guard let amount = event.milliliters, cups < Int.max else { return false }
            drink(amount, at: event.occurredAt)
        case .breathing:
            guard breaths < Int.max else { return false }
            finishBreathing()
        }
        received.insert(event.eventID)
        if receivedEvents == nil { receivedEvents = [] }
        receivedEvents?.append(event)
        return true
    }

    static func dayKey(at date: Date, timeZone: TimeZone) -> String {
        "WatchHealth.daily." + WatchReportingDay.key(at: date, timeZone: timeZone)
    }
}

@MainActor
@Observable
final class DailyLog {
    private let defaults: UserDefaults
    private let legacyCapacity: Int
    private var loadedKey = ""
    private(set) var date: Date
    private(set) var counts: CheckIns?
    @ObservationIgnored var onCommit: (@MainActor (String, CheckIns, CheckIns) -> Void)?
    @ObservationIgnored var onUnavailable: (@MainActor () -> Void)?

    init(defaults: UserDefaults = .standard, now: Date = Date(), timeZone: TimeZone = .current) {
        self.defaults = defaults
        date = now
        let key = "WatchHealth.legacyCupML"
        let saved = defaults.object(forKey: key) as? Int ?? defaults.integer(forKey: GoalSetting.cup.configuration.key)
        legacyCapacity = (50...1000).contains(saved) && saved.isMultiple(of: 25) ? saved : WaterServing.standard
        defaults.set(legacyCapacity, forKey: key)
        load(at: now, timeZone: timeZone)
    }

    @discardableResult
    func load(at now: Date, timeZone: TimeZone = .current) -> String {
        date = now
        let key = CheckIns.dayKey(at: now, timeZone: timeZone)
        loadedKey = key
        counts = storedCounts(for: key)
        if counts == nil { onUnavailable?() }
        return key
    }

    private func markUnavailable(for key: String) {
        if key == loadedKey { counts = nil }
        onUnavailable?()
    }

    private func storedCounts(for key: String) -> CheckIns? {
        if let stored = defaults.object(forKey: key + ".records") {
            guard let data = stored as? Data else { return nil }
            return CheckIns.decode(data)
        }
        guard let cups = (defaults.object(forKey: key + ".cups") ?? 0) as? Int, cups >= 0,
              let breaths = (defaults.object(forKey: key + ".breaths") ?? 0) as? Int, breaths >= 0 else { return nil }
        return CheckIns(cups: cups, breaths: breaths, legacyCapacity: legacyCapacity)
    }

    private func save(_ entries: CheckIns, replacing previous: CheckIns, for key: String) -> Bool {
        guard let data = try? JSONEncoder().encode(entries) else { return false }
        defaults.set(data, forKey: key + ".records")
        guard defaults.data(forKey: key + ".records") == data else { return false }
        if key == loadedKey { counts = entries }
        onCommit?(key, previous, entries)
        return true
    }

    func previewCounts(at now: Date, timeZone: TimeZone = .current) -> CheckIns? {
        let key = CheckIns.dayKey(at: now, timeZone: timeZone)
        return key == loadedKey ? counts : storedCounts(for: key)
    }

    func isCurrent(at now: Date, timeZone: TimeZone = .current) -> Bool {
        loadedKey == CheckIns.dayKey(at: now, timeZone: timeZone)
    }

    @discardableResult
    func record(at now: Date = Date(), timeZone: TimeZone = .current, _ action: (inout CheckIns) -> Void) -> Bool {
        let key = load(at: now, timeZone: timeZone)
        guard let previous = counts else { return false }
        var entries = previous
        action(&entries)
        guard save(entries, replacing: previous, for: key) else {
            markUnavailable(for: key)
            return false
        }
        return true
    }

    func receive(_ event: WatchCheckIn, at now: Date) -> WatchReceipt? {
        let rejected = WatchReceipt(eventID: event.eventID, accepted: false)
        guard let zone = event.payloadZone else { return rejected }
        let key = CheckIns.dayKey(at: event.occurredAt, timeZone: zone)
        guard var entries = storedCounts(for: key) else {
            markUnavailable(for: key)
            return nil
        }
        switch entries.admission(for: event, at: now) {
        case .reject: return rejected
        case .conflict: return nil
        case .replay: break
        case .insert:
            let previous = entries
            guard entries.merge(event, at: now), save(entries, replacing: previous, for: key) else {
                markUnavailable(for: key)
                return nil
            }
        }
        return WatchReceipt(eventID: event.eventID, accepted: true)
    }
}

extension BreathingCycle {
    static let instruction = "练满 \(MetricFormatter.duration(duration))记 1 次"
    static let startTitle = "开始 \(MetricFormatter.duration(duration))"
}
