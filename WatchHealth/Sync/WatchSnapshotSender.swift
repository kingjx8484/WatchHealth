import Foundation
import WatchConnectivity

struct WatchSnapshotGate {
    private var metricsRevision: Int?
    private var dashboardRevision: Int?

    mutating func finishMetrics(currentRevision: Int) -> Bool {
        guard metricsRevision == nil else { return false }
        metricsRevision = currentRevision
        return dashboardRevision == currentRevision
    }

    mutating func finishDashboard(revision: Int) -> Bool {
        if let dashboardRevision, revision <= dashboardRevision { return false }
        if let metricsRevision, revision < metricsRevision { return false }
        dashboardRevision = revision
        return metricsRevision != nil
    }
}

@MainActor
final class WatchSnapshotSender: NSObject, WCSessionDelegate {
    private var latest: WatchSnapshot?
    private var activating = false
    private var retryPending = false

    func send(_ snapshot: WatchSnapshot) {
        guard WCSession.isSupported() else { return }
        latest = snapshot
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
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              let latest, latest.isCurrent(at: Date()),
              let data = try? latest.encoded() else { return }
        do {
            try session.updateApplicationContext([WatchSnapshot.key: data])
            retryPending = false
        } catch {
            retryPending = true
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
