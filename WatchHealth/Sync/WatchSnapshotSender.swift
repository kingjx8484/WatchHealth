import Foundation
import WatchConnectivity

struct WatchSnapshotGate {
    private var metricsRevision: Int?
    private var dashboardRevision: Int?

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
        guard latest.isCurrent(at: now, calendar: calendar) else { self = .skip; return }
        guard let previous, previous.hasValidTimestamp(at: now) else { self = .send(latest); return }
        if observer, previous.isCurrent(at: now, calendar: calendar),
           latest.recoveryScore == previous.recoveryScore, latest.state == previous.state,
           latest.sleepMinutes == previous.sleepMinutes, latest.steps == previous.steps {
            self = .skip
        } else if latest.updatedAt > previous.updatedAt {
            self = .send(latest)
        } else if now <= previous.updatedAt {
            self = .wait(previous.updatedAt.timeIntervalSince(now))
        } else {
            self = .send(WatchSnapshot(recoveryScore: latest.recoveryScore, state: latest.state,
                                       sleepMinutes: latest.sleepMinutes, steps: latest.steps, updatedAt: now))
        }
    }
}

struct WatchPublicationQueue {
    private var latest: WatchSnapshot?
    private var waitingAfter: Date?
    private var submitted = false

    mutating func replace(_ snapshot: WatchSnapshot?) {
        latest = snapshot
        waitingAfter = nil
    }

    mutating func didSubmit() {
        submitted = true
        replace(nil)
    }

    mutating func next(after previous: WatchSnapshot?, at now: Date, calendar: Calendar = .current) -> WatchPublication {
        guard let latest else { return .skip }
        if let waitingAfter, let previous, previous.updatedAt != waitingAfter {
            replace(nil)
            return .skip
        }
        let plan = WatchPublication(latest, after: previous, observer: submitted, at: now, calendar: calendar)
        switch plan {
        case .skip: replace(nil)
        case .wait: waitingAfter = previous?.updatedAt
        case .send: break
        }
        return plan
    }
}

@MainActor
final class WatchSnapshotSender: NSObject, WCSessionDelegate {
    private var queue = WatchPublicationQueue()
    private var delayed: Task<Void, Never>?
    private var activating = false
    private var retryPending = false

    func invalidate(resetRefresh: Bool = false) {
        delayed?.cancel()
        delayed = nil
        if resetRefresh { queue = WatchPublicationQueue() } else { queue.replace(nil) }
        retryPending = false
    }

    func send(_ snapshot: WatchSnapshot) {
        guard WCSession.isSupported() else { return }
        invalidate()
        queue.replace(snapshot)
        let session = WCSession.default
        if session.activationState == .notActivated {
            guard !activating else { return }
            activating = true
            session.delegate = self
            session.activate()
        } else {
            sendLatest()
        }
    }

    private func sendLatest() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let now = Date()
        let previous = (session.applicationContext[WatchSnapshot.key] as? Data).flatMap { WatchSnapshot.decode($0, at: now) }
        delayed?.cancel()
        switch queue.next(after: previous, at: now) {
        case .skip:
            invalidate()
        case .wait(let interval):
            delayed = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(interval + 0.1)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.sendLatest()
            }
        case .send(let packet):
            do {
                try session.updateApplicationContext([WatchSnapshot.key: try packet.encoded()])
                queue.didSubmit()
                invalidate()
            } catch {
                retryPending = true
            }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let active = activationState == .activated
        Task { @MainActor [weak self] in
            self?.activating = false
            if active { self?.sendLatest() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor [weak self] in
            guard let self, self.retryPending else { return }
            self.sendLatest()
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.sendLatest() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
