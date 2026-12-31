import Foundation
import Observation
import UserNotifications

@MainActor
protocol WaterReminderCenter {
    func authorization() async -> UNAuthorizationStatus
    func requestPermission() async throws
    func pendingIDs() async -> Set<String>
    func remove(_ identifiers: [String])
    func add(_ slot: WaterReminderPlan.Slot) async throws
}

@MainActor
private struct LocalWaterReminderCenter: WaterReminderCenter {
    private let center = UNUserNotificationCenter.current()

    func authorization() async -> UNAuthorizationStatus {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus
    }

    func requestPermission() async throws {
        _ = try await center.requestAuthorization(options: [.alert, .sound])
    }

    func pendingIDs() async -> Set<String> {
        let pending = await center.pendingNotificationRequests()
        return Set(pending.map(\.identifier))
    }

    func remove(_ identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func add(_ slot: WaterReminderPlan.Slot) async throws {
        let content = UNMutableNotificationContent()
        content.title = "喝水提醒"
        content.body = "休息一下，记得喝点水。"
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: slot.components, repeats: false)
        try await center.add(UNNotificationRequest(identifier: slot.identifier, content: content, trigger: trigger))
    }
}

@MainActor
@Observable
final class WaterReminders {
    private static let enabledKey = "WatchHealth.waterReminders.enabled"
    private static let intervalKey = "WatchHealth.waterReminders.intervalHours"
    private let defaults: UserDefaults
    private let log: DailyLog
    private let goals: GoalPreferences
    private let center: any WaterReminderCenter
    private let clock: () -> (Date, Calendar)
    @ObservationIgnored private var needsUpdate = false
    @ObservationIgnored private var wantsPermission = false
    @ObservationIgnored private var withdrawn: Set<String> = []
    @ObservationIgnored private(set) var update: Task<Void, Never>?
    private(set) var enabled: Bool
    private(set) var interval: Int
    private(set) var authorization: UNAuthorizationStatus?
    private(set) var failed = false

    init(log: DailyLog, goals: GoalPreferences, defaults: UserDefaults = .standard,
         center: (any WaterReminderCenter)? = nil, clock: @escaping () -> (Date, Calendar) = { (Date(), .current) }) {
        self.log = log
        self.goals = goals
        self.defaults = defaults
        self.center = center ?? LocalWaterReminderCenter()
        self.clock = clock
        enabled = defaults.bool(forKey: Self.enabledKey)
        let saved = defaults.integer(forKey: Self.intervalKey)
        interval = WaterReminderPlan.intervals.contains(saved) ? saved : 2
    }

    var today: GoalProgress? {
        let (now, calendar) = clock()
        return progress(at: now, calendar: calendar)
    }

    private func progress(at date: Date, calendar: Calendar) -> GoalProgress? {
        log.previewCounts(at: date, timeZone: calendar.timeZone)?.water(using: goals.values)
    }

    private var canDeliver: Bool {
        enabled && (authorization == .authorized || authorization == .provisional || authorization == .ephemeral)
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
        wantsPermission = value
        if !value {
            let (now, calendar) = clock()
            let days = WaterReminderPlan.dayStarts(at: now, calendar: calendar)
            withdraw(days.flatMap { WaterReminderPlan.identifiers(on: $0, calendar: calendar) })
        }
        refresh()
    }

    private func withdraw(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        withdrawn.formUnion(identifiers)
        center.remove(identifiers)
    }

    func setInterval(_ hours: Int) {
        guard WaterReminderPlan.intervals.contains(hours), hours != interval else { return }
        interval = hours
        defaults.set(hours, forKey: Self.intervalKey)
        if enabled { refresh() }
    }

    func refresh() {
        guard enabled || defaults.object(forKey: Self.enabledKey) != nil else { return }
        if enabled {
            let (now, calendar) = clock()
            if !WaterReminderPlan.needsReminder(progress(at: now, calendar: calendar)) {
                withdraw(WaterReminderPlan.identifiers(on: now, calendar: calendar))
            }
        }
        needsUpdate = true
        guard update == nil else { return }
        update = Task {
            while needsUpdate {
                needsUpdate = false
                await reconcile()
            }
            update = nil
        }
    }

    private func reconcile() async {
        var status = await center.authorization()
        guard !needsUpdate else { return }
        let ask = wantsPermission && enabled && status == .notDetermined
        wantsPermission = false
        failed = false
        if ask {
            do { try await center.requestPermission() }
            catch { failed = true }
            status = await center.authorization()
        }
        guard !needsUpdate else { return }
        authorization = status
        let pending = await center.pendingIDs()
        guard !needsUpdate else { return }
        let (now, calendar) = clock()
        var slots: [WaterReminderPlan.Slot] = []
        if canDeliver {
            slots = WaterReminderPlan.slots(at: now, calendar: calendar, interval: interval) { day in
                progress(at: day, calendar: calendar)
            }
        }
        withdrawn.formIntersection(pending)
        withdraw(WaterReminderPlan.obsolete(in: pending, keeping: slots))
        for slot in slots where !pending.contains(slot.identifier) || withdrawn.contains(slot.identifier) {
            guard !needsUpdate else { return }
            do {
                try await center.add(slot)
                if needsUpdate {
                    withdraw([slot.identifier])
                    return
                }
                withdrawn.remove(slot.identifier)
            } catch { failed = true }
        }
    }

    func shouldPresent(_ identifier: String) -> Bool {
        let (now, calendar) = clock()
        let hour = calendar.component(.hour, from: now)
        return canDeliver && WaterReminderPlan.hours(every: interval).contains(hour)
            && identifier == WaterReminderPlan.identifier(day: now, hour: hour, calendar: calendar)
            && WaterReminderPlan.needsReminder(progress(at: now, calendar: calendar))
    }
}
