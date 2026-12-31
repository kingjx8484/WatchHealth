import Foundation
import WatchConnectivity

struct WatchSnapshotGate {
    private var metricsRevision: Int?
    private var dashboardRevision: Int?

    func isReady(revision: Int) -> Bool {
        metricsRevision == revision && dashboardRevision == revision
    }

    mutating func finishMetrics(currentRevision: Int) -> Bool {
        if let metricsRevision, currentRevision <= metricsRevision { return false }
        if let dashboardRevision, currentRevision < dashboardRevision { return false }
        metricsRevision = currentRevision
        return dashboardRevision == currentRevision
    }

    mutating func finishDashboard(revision: Int) -> Bool {
        if let dashboardRevision, revision <= dashboardRevision { return false }
        if let metricsRevision, revision < metricsRevision { return false }
        dashboardRevision = revision
        return metricsRevision == revision
    }
}

enum WatchPublication: Equatable {
    case skip, wait(TimeInterval), send(WatchSnapshot)

    init(_ latest: WatchSnapshot, after previous: WatchSnapshot?, observer: Bool, at now: Date, calendar: Calendar = .current) {
        guard WatchSnapshot.supports(latest.schemaVersion), latest.isCurrent(at: now, calendar: calendar) else {
            self = .skip
            return
        }
        guard let previous, previous.hasValidTimestamp(at: now) else { self = .send(latest); return }
        if observer, previous.isCurrent(at: now, calendar: calendar),
           latest.hasSameContent(as: previous) {
            self = .skip
        } else if latest.updatedAt > previous.updatedAt {
            self = .send(latest)
        } else if now <= previous.updatedAt {
            self = .wait(previous.updatedAt.timeIntervalSince(now))
        } else {
            self = .send(latest.published(at: now))
        }
    }
}

enum WatchWaterPublication: Equatable {
    case skip, wait(TimeInterval), send(WatchWaterBalance)

    init(_ balance: WatchWaterBalance, after previous: WatchWaterBalance?, calendar: Calendar = .current,
         restoringOrder: Bool = false) {
        let now = balance.updatedAt
        guard balance.isCurrent(at: now, calendar: calendar) else { self = .skip; return }
        if let previous, previous.isValid(at: now) {
            if !restoringOrder && balance.matches(previous, calendar: calendar) { self = .skip; return }
            if previous.updatedAt >= now { self = .wait(previous.updatedAt.timeIntervalSince(now)); return }
        }
        self = .send(balance)
    }
}

struct WatchPublicationQueue {
    struct Wake: Equatable, Sendable {
        fileprivate let sequence: UInt64
        let delay: TimeInterval
    }

    private var latest: WatchSnapshot?
    private var baseline: WatchSnapshot?
    private var planned = false
    private var submitted = false
    private var failures = 0
    private var sequence: UInt64 = 0
    private var recoveryDate: Date?
    private var recoveryHealth: WatchSnapshot?
    private var recoveryWater: WatchWaterBalance?
    private(set) var scheduled: Wake?
    var needsWater = false
    var hasRequest: Bool { latest != nil || needsWater }

    mutating func replace(_ snapshot: WatchSnapshot?, resetRefresh: Bool = false, preservingOrder: Bool = false) {
        latest = snapshot
        baseline = nil
        planned = false
        scheduled = nil
        failures = 0
        needsWater = false
        if resetRefresh { submitted = false }
        if resetRefresh && !preservingOrder {
            recoveryDate = nil
            recoveryHealth = nil
            recoveryWater = nil
        }
    }

    mutating func didSubmit() {
        submitted = true
        replace(nil)
    }

    static func contextSnapshot(_ data: Data?) -> WatchSnapshot? {
        guard let data, let raw = try? JSONDecoder().decode(WatchSnapshot.self, from: data) else { return nil }
        return WatchSnapshot.decode(data, at: raw.updatedAt)
    }

    mutating func finish(_ plan: WatchPublication, replacing previous: WatchSnapshot?,
                         water: WatchWaterPublication, replacingWater oldWater: WatchWaterBalance?, at now: Date,
                         calendar: Calendar = .current) -> Wake? {
        func barrier(_ stamp: Date?) -> Date? {
            guard let stamp else { return nil }
            let lead = stamp.timeIntervalSince(now)
            return lead > 300 && lead <= 600 ? stamp : nil
        }
        var health: WatchSnapshot?
        var balance: WatchWaterBalance?
        var limits: [Date] = []
        let remaining: Date? = recoveryDate.flatMap { (0.0...600.0).contains($0.timeIntervalSince(now)) ? $0 : nil }
        let healthLimit = previous == recoveryHealth && previous?.isCurrent(at: now, calendar: calendar) == true ? remaining : nil
        let waterLimit = oldWater == recoveryWater && oldWater?.isCurrent(at: now, calendar: calendar) == true ? remaining : nil
        if case .send(let sent) = plan {
            submitted = true
            if let limit = barrier(previous?.updatedAt) ?? healthLimit {
                health = sent
                limits.append(limit)
            }
        }
        if case .send(let sent) = water, let limit = barrier(oldWater?.updatedAt) ?? waterLimit {
            balance = sent
            limits.append(limit)
        } else if let waterLimit {
            balance = oldWater
            limits.append(waterLimit)
        }
        if case .wait(let interval) = water { limits.append(now.addingTimeInterval(interval)) }
        replace(health)
        let needsWake = !limits.isEmpty
        let awaitingRefresh = plan == .skip && healthLimit != nil
        if awaitingRefresh, let healthLimit { limits.append(healthLimit) }
        recoveryDate = limits.max()
        recoveryHealth = awaitingRefresh ? previous : health
        recoveryWater = balance
        guard needsWake, let limit = recoveryDate else { return nil }
        baseline = health
        planned = health != nil
        needsWater = true
        return schedule(after: limit.timeIntervalSince(now) + 0.1)
    }

    func shouldRestoreWater(_ previous: WatchWaterBalance?, at now: Date, calendar: Calendar = .current) -> Bool {
        guard let recoveryWater, let recoveryDate, now > recoveryDate, previous == recoveryWater else { return false }
        return recoveryWater.isCurrent(at: now, calendar: calendar)
    }

    mutating func next(after previous: WatchSnapshot?, at now: Date, calendar: Calendar = .current) -> WatchPublication {
        guard scheduled == nil, let latest else { return .skip }
        if planned && baseline != previous {
            self.latest = nil
            return .skip
        }
        if let recoveryDate, let recoveryHealth, recoveryHealth == previous {
            guard latest.isCurrent(at: now, calendar: calendar) else { self.latest = nil; return .skip }
            let delay = recoveryDate.timeIntervalSince(now)
            if delay > 600, planned { self.latest = nil; return .skip }
            if delay <= 600, recoveryHealth.isCurrent(at: now, calendar: calendar) {
                planned = true
                baseline = previous
                if delay < 0 { return .send(latest.published(at: now)) }
                if latest.hasSameContent(as: recoveryHealth) { return .wait(delay) }
            }
        }
        let plan = WatchPublication(latest, after: previous, observer: submitted, at: now, calendar: calendar)
        if plan == .skip { self.latest = nil }
        planned = true
        baseline = previous
        return plan
    }

    static func isRecoverable(_ error: Error?) -> Bool {
        guard let error else { return true }
        let failure = error as NSError
        guard failure.domain == WCErrorDomain, let code = WCError.Code(rawValue: failure.code) else { return false }
        switch code {
        case .genericError, .sessionNotActivated, .sessionInactive, .notReachable, .deliveryFailed, .transferTimedOut:
            return true
        default: return false
        }
    }

    mutating func retry(recoverable: Bool, at now: Date, calendar: Calendar = .current) -> Wake? {
        guard scheduled == nil else { return nil }
        guard hasRequest, recoverable, failures < 2, latest?.isCurrent(at: now, calendar: calendar) != false else {
            replace(nil)
            return nil
        }
        failures += 1
        return schedule(after: failures == 1 ? 2 : 8)
    }

    mutating func schedule(after delay: TimeInterval) -> Wake {
        sequence &+= 1
        let wake = Wake(sequence: sequence, delay: delay)
        scheduled = wake
        return wake
    }

    mutating func resume(_ wake: Wake) -> Bool {
        guard scheduled == wake else { return false }
        scheduled = nil
        return true
    }
}

@MainActor
final class WatchSnapshotSender: NSObject, WCSessionDelegate {
    private weak var log: DailyLog?
    private weak var goals: GoalPreferences?
    private var queue = WatchPublicationQueue()
    private var delayed: Task<Void, Never>?
    private var activating = false

    func prepare(log: DailyLog, goals: GoalPreferences) {
        self.log = log
        self.goals = goals
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        publishWater()
    }

    private func activateIfNeeded() {
        let session = WCSession.default
        guard session.activationState == .notActivated, !activating else { return }
        activating = true
        session.delegate = self
        session.activate()
    }

    func publishWater() {
        guard WCSession.isSupported() else { return }
        queue.needsWater = true
        sendLatest()
    }

    private func waterUpdate(after previous: WatchWaterBalance?, at now: Date) -> WatchWaterPublication {
        let calendar = Calendar.current
        guard let log, let goals, let value = log.previewCounts(at: now, timeZone: calendar.timeZone)?.water(using: goals.values).value,
              let amount = Int(exactly: value) else { return .skip }
        let balance = WatchWaterBalance(amount: amount, goal: goals[.water], updatedAt: now,
                                        reportingDay: WatchReportingDay.key(at: now, timeZone: calendar.timeZone))
        return WatchWaterPublication(balance, after: previous, calendar: calendar,
                                     restoringOrder: queue.shouldRestoreWater(previous, at: now, calendar: calendar))
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        receiveCheckIn(userInfo[WatchCheckIn.key] as? Data)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        receiveCheckIn(message[WatchCheckIn.key] as? Data)
    }

    private nonisolated func receiveCheckIn(_ data: Data?) {
        guard let event = WatchCheckIn.decode(data) else { return }
        Task { @MainActor [weak self] in
            guard let self, let receipt = self.log?.receive(event, at: Date()),
                  let encoded = try? JSONEncoder().encode(receipt), WCSession.default.activationState == .activated else { return }
            WCSession.default.transferUserInfo([WatchReceipt.key: encoded])
            if event.kind == .water, receipt.accepted { self.publishWater() }
        }
    }

    func invalidate(resetRefresh: Bool = false, preservingOrder: Bool = false) {
        delayed?.cancel()
        delayed = nil
        queue.replace(nil, resetRefresh: resetRefresh, preservingOrder: preservingOrder)
    }

    func send(_ snapshot: WatchSnapshot) {
        guard WCSession.isSupported() else { return }
        invalidate()
        queue.replace(snapshot)
        sendLatest()
    }

    private func schedule(_ wake: WatchPublicationQueue.Wake?) {
        guard let wake else { return }
        delayed?.cancel()
        delayed = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(wake.delay)) } catch { return }
            guard !Task.isCancelled, let self, self.queue.resume(wake) else { return }
            self.delayed = nil
            self.sendLatest()
        }
    }

    private func sendLatest() {
        guard queue.hasRequest, queue.scheduled == nil else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { activateIfNeeded(); return }
        guard session.isPaired, session.isWatchAppInstalled else { return }
        let now = Date()
        var context = session.applicationContext
        let previous = WatchPublicationQueue.contextSnapshot(context[WatchSnapshot.key] as? Data)
        let plan = queue.next(after: previous, at: now)
        if case .wait(let interval) = plan {
            schedule(queue.schedule(after: interval + 0.1))
            return
        }
        var changed = false
        if case .send(let packet) = plan {
            guard let data = try? packet.encoded() else { invalidate(); return }
            context[WatchSnapshot.key] = data
            changed = true
        }
        let oldWater = (context[WatchWaterBalance.key] as? Data).flatMap {
            try? JSONDecoder().decode(WatchWaterBalance.self, from: $0)
        }
        let water = waterUpdate(after: oldWater, at: now)
        if case .send(let balance) = water, let data = try? JSONEncoder().encode(balance) {
            context[WatchWaterBalance.key] = data
            queue.needsWater = true
            changed = true
        }
        if changed {
            do {
                try session.updateApplicationContext(context)
            } catch {
                schedule(queue.retry(recoverable: WatchPublicationQueue.isRecoverable(error), at: now))
                return
            }
        }
        schedule(queue.finish(plan, replacing: previous, water: water, replacingWater: oldWater, at: now))
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let active = activationState == .activated
        let failed = activationState == .notActivated
        let recoverable = WatchPublicationQueue.isRecoverable(error)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activating = false
            if active {
                self.publishWater()
            } else if failed {
                self.schedule(self.queue.retry(recoverable: recoverable, at: Date()))
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor [weak self] in self?.publishWater() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.publishWater() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activating = false
            self.invalidate(resetRefresh: true)
            self.publishWater()
        }
    }
}
