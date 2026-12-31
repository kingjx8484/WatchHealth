#if os(watchOS)
import Combine
import Foundation
import WatchConnectivity
import WidgetKit

@MainActor
final class WatchSnapshotReceiver: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var snapshot: WatchSnapshot? = WatchSnapshotStore.load()
    @Published private(set) var activationFailed = false
    @Published private(set) var water = UserDefaults.standard.data(forKey: WatchWaterBalance.key).flatMap {
        try? JSONDecoder().decode(WatchWaterBalance.self, from: $0)
    }
    @Published private(set) var recordMessage: String?
    @Published private(set) var pendingBreathing: WatchCheckIn?
    @Published private(set) var outbox = WatchOutbox.restore(from: UserDefaults.standard.object(forKey: WatchCheckIn.key))
    private var activating = false
    private var manualRetry = false
    private var recordRetry: Task<Void, Never>?

    func drink(_ milliliters: Int) {
        record(WatchCheckIn(kind: .water, occurredAt: Date(), timeZoneID: TimeZone.current.identifier,
                            milliliters: milliliters))
    }

    func record(_ event: WatchCheckIn) {
        if event.kind == .breathing {
            guard pendingBreathing == nil else { return }
            pendingBreathing = event
            retryBreathingSave()
            return
        }
        guard var next = outbox, next.enqueue(event, at: Date()), save(next) else {
            recordMessage = "未能保存，请重试。"
            return
        }
        recordMessage = nil
        activate()
    }

    func retryBreathingSave() {
        guard let event = pendingBreathing, let current = outbox else { return }
        let stored = WatchOutbox.restore(from: UserDefaults.standard.object(forKey: WatchCheckIn.key))
        guard let verified = current.savingBreathing(event, at: Date(), stored: stored, write: save) else { return }
        outbox = verified
        pendingBreathing = nil
        recordMessage = nil
        activate()
    }

    private func save(_ next: WatchOutbox) -> Bool {
        guard let data = try? JSONEncoder().encode(next) else { return false }
        UserDefaults.standard.set(data, forKey: WatchCheckIn.key)
        guard UserDefaults.standard.data(forKey: WatchCheckIn.key) == data else { return false }
        outbox = next
        return true
    }

    private func outstandingIDs(in session: WCSession) -> Set<UUID> {
        Set(session.outstandingUserInfoTransfers.compactMap { transfer in
            WatchCheckIn.decode(transfer.userInfo[WatchCheckIn.key] as? Data)?.eventID
        })
    }

    private func expireRecords(at now: Date) {
        guard var next = outbox else { return }
        let expired = next.removeExpired(at: now)
        if expired > 0 && !save(next) { recordMessage = "未能保存核对提示，请重试。" }
    }

    func confirmReview() {
        guard var next = outbox, next.reviewMessage != nil else { return }
        next.confirmReview()
        if !save(next) { recordMessage = "未能保存核对结果，请重试。" }
    }

    private func scheduleRecordRetry() {
        recordRetry?.cancel()
        recordRetry = nil
        let session = WCSession.default
        let now = Date()
        guard session.activationState == .activated, let outbox, !outbox.pending.isEmpty,
              let due = outbox.nextRetry(at: now, outstanding: outstandingIDs(in: session)) else { return }
        let delay = max(1, due.timeIntervalSince(now))
        recordRetry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.recordRetry = nil
            self.flush()
        }
    }

    func flush(manual: Bool = false) {
        manualRetry = manualRetry || manual
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { activate(); return }
        let session = WCSession.default
        let now = Date()
        expireRecords(at: now)
        guard var next = outbox, !next.pending.isEmpty else { manualRetry = false; scheduleRecordRetry(); return }
        let transfers = next.transfers(at: now, outstanding: outstandingIDs(in: session), manual: manualRetry,
                                       reachable: session.isReachable)
        manualRetry = false
        guard !transfers.isEmpty else { scheduleRecordRetry(); return }
        guard save(next) else { recordMessage = "暂时无法发送，请重试。"; return }
        for item in transfers {
            let event = item.event
            guard let delivery = item.delivery else { continue }
            guard session.activationState == .activated, let data = try? JSONEncoder().encode(event) else {
                deferTransfer(event.eventID, attemptedAt: now, delivery: delivery)
                continue
            }
            if delivery == .live {
                session.sendMessage([WatchCheckIn.key: data], replyHandler: nil) { @Sendable [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.deferTransfer(event.eventID, attemptedAt: now, delivery: .live) else { return }
                        self.flush()
                    }
                }
            } else {
                session.transferUserInfo([WatchCheckIn.key: data, WatchCheckIn.attemptKey: now])
            }
        }
        scheduleRecordRetry()
    }

    @discardableResult
    private func deferTransfer(_ id: UUID, attemptedAt: Date, delivery: WatchOutbox.Delivery) -> Bool {
        guard var next = outbox else { return false }
        return next.deferTransfer(id, attemptedAt: attemptedAt, delivery: delivery) && save(next)
    }

    nonisolated func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        guard let event = WatchCheckIn.decode(userInfoTransfer.userInfo[WatchCheckIn.key] as? Data),
              let attempt = userInfoTransfer.userInfo[WatchCheckIn.attemptKey] as? Date else { return }
        let success = error == nil
        Task { @MainActor [weak self] in
            guard let self, var next = self.outbox else { return }
            if next.finishTransfer(event.eventID, attemptedAt: attempt, success: success), self.save(next) {
                self.scheduleRecordRetry()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let receipt = WatchReceipt.decode(userInfo[WatchReceipt.key] as? Data) else { return }
        Task { @MainActor [weak self] in
            guard let self, var next = self.outbox else { return }
            let expired = next.removeExpired(at: Date())
            let received = next.receive(receipt)
            guard expired > 0 || received != nil, self.save(next) else { return }
            self.scheduleRecordRetry()
            guard let event = received else { return }
            self.recordMessage = receipt.accepted ? "手机已记录：\(event.title)" : "手机未接收：\(event.title)，请核对时间。"
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor [weak self] in self?.flush() }
    }

    func activate() {
        if outbox == nil { outbox = WatchOutbox.restore(from: UserDefaults.standard.object(forKey: WatchCheckIn.key)) }
        expireRecords(at: Date())
        guard !activating else { return }
        guard WCSession.isSupported() else {
            activationFailed = true
            return
        }
        activationFailed = false
        let session = WCSession.default
        if session.activationState == .activated {
            receiveCurrent()
            flush()
        } else {
            activating = true
            session.delegate = self
            session.activate()
        }
    }

    func receiveBackgroundUpdate() async {
        guard !Task.isCancelled, WCSession.isSupported() else { return }
        let clock = ContinuousClock()
        let start = clock.now
        activate()
        let session = WCSession.default
        while true {
            let active = session.activationState == .activated
            let step = WatchReceiveWait(elapsed: start.duration(to: clock.now), activating: activating,
                                        pending: active && session.hasContentPending, cancelled: Task.isCancelled)
            switch step {
            case .cancelled: return
            case .finished, .timedOut:
                if active { receiveCurrent() }
                return
            case .wait(let delay):
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let active = activationState == .activated
        Task { @MainActor [weak self] in
            self?.activating = false
            self?.activationFailed = !active
            if active {
                self?.receiveCurrent()
                self?.flush()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let data = applicationContext[WatchSnapshot.key] as? Data
        let balance = applicationContext[WatchWaterBalance.key] as? Data
        Task { @MainActor [weak self] in self?.receive(data, balance: balance) }
    }

    private func receiveCurrent() {
        let context = WCSession.default.receivedApplicationContext
        receive(context[WatchSnapshot.key] as? Data, balance: context[WatchWaterBalance.key] as? Data)
    }

    private func receive(_ data: Data?, balance: Data?) {
        let now = Date()
        if let balance, let value = WatchWaterBalance.decode(balance, newerThan: water, at: now) {
            UserDefaults.standard.set(balance, forKey: WatchWaterBalance.key)
            water = value
        }
        let update: WatchSnapshotCache.Update
        do {
            guard let updated = try WatchSnapshotStore.update(data, current: snapshot, at: now) else { return }
            update = updated
        } catch {
            activationFailed = true
            return
        }
        let calendar = Calendar.current
        let previous = WatchComplicationTimeline(snapshot: snapshot, at: now, calendar: calendar)
        let next = WatchComplicationTimeline(snapshot: update.snapshot, at: now, calendar: calendar)
        activationFailed = false
        snapshot = update.snapshot
        refreshComplication(next, after: previous, force: update.repairedCache)
    }

    func timeZoneChanged(from oldZone: TimeZone, to newZone: TimeZone) {
        guard let snapshot else { return }
        let now = Date()
        var calendar = Calendar.current
        calendar.timeZone = oldZone
        let previous = WatchComplicationTimeline(snapshot: snapshot, at: now, calendar: calendar)
        calendar.timeZone = newZone
        let next = WatchComplicationTimeline(snapshot: snapshot, at: now, calendar: calendar)
        refreshComplication(next, after: previous, force: false)
    }

    private func refreshComplication(_ next: WatchComplicationTimeline, after previous: WatchComplicationTimeline, force: Bool) {
        if force || next.requiresReload(comparedTo: previous) {
            WidgetCenter.shared.reloadTimelines(ofKind: WatchSnapshotStore.widgetKind)
        }
        #if compiler(>=6.0)
        if #available(watchOS 11.0, *), force || next.relevanceInterval != previous.relevanceInterval {
            WidgetCenter.shared.invalidateRelevance(ofKind: WatchSnapshotStore.widgetKind)
        }
        #endif
    }
}
#endif
