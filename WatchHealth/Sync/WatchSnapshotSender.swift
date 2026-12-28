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

    init(_ balance: WatchWaterBalance, after previous: WatchWaterBalance?, calendar: Calendar = .current) {
        let now = balance.updatedAt
        guard balance.isCurrent(at: now, calendar: calendar) else { self = .skip; return }
        if let previous, previous.isValid(at: now) {
            if balance.matches(previous, calendar: calendar) { self = .skip; return }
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
    private(set) var scheduled: Wake?
    var needsWater = false
    var hasRequest: Bool { latest != nil || needsWater }

    mutating func replace(_ snapshot: WatchSnapshot?, resetRefresh: Bool = false) {
        latest = snapshot
        baseline = nil
        planned = false
        scheduled = nil
        failures = 0
        needsWater = false
        if resetRefresh { submitted = false }
    }

    mutating func didSubmit() {
        submitted = true
        replace(nil)
    }

    mutating func next(after previous: WatchSnapshot?, at now: Date, calendar: Calendar = .current) -> WatchPublication {
        guard scheduled == nil, let latest else { return .skip }
        if planned && baseline != previous {
            self.latest = nil
            return .skip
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

    private func waterUpdate(in context: [String: Any], at now: Date) -> WatchWaterPublication {
        guard let log, let goals, let value = log.previewCounts(at: now)?.water(using: goals.values).value,
              let amount = Int(exactly: value) else { return .skip }
        let balance = WatchWaterBalance(amount: amount, goal: goals[.water], updatedAt: now)
        let previous = (context[WatchWaterBalance.key] as? Data).flatMap {
            try? JSONDecoder().decode(WatchWaterBalance.self, from: $0)
        }
        return WatchWaterPublication(balance, after: previous)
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

    func invalidate(resetRefresh: Bool = false) {
        delayed?.cancel()
        delayed = nil
        queue.replace(nil, resetRefresh: resetRefresh)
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
        let previous = (context[WatchSnapshot.key] as? Data).flatMap { WatchSnapshot.decode($0, at: now) }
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
        let water = waterUpdate(in: context, at: now)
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
            if case .send = plan { queue.didSubmit() }
        }
        invalidate()
        if case .wait(let interval) = water {
            queue.needsWater = true
            schedule(queue.schedule(after: interval + 0.1))
        }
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
