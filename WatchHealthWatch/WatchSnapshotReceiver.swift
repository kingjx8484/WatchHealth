import Combine
import Foundation
import WatchConnectivity
import WidgetKit

@MainActor
final class WatchSnapshotReceiver: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var snapshot: WatchSnapshot? = WatchSnapshotStore.load()
    @Published private(set) var activationFailed = false
    private var activating = false

    func activate() {
        guard !activating else { return }
        guard WCSession.isSupported() else {
            activationFailed = true
            return
        }
        activationFailed = false
        let session = WCSession.default
        if session.activationState == .activated {
            receive(session.receivedApplicationContext[WatchSnapshot.key] as? Data)
        } else {
            activating = true
            session.delegate = self
            session.activate()
        }
    }

    func receiveBackgroundUpdate() async {
        guard WCSession.isSupported() else { return }
        activate()
        let session = WCSession.default
        while activating || (session.activationState == .activated && session.hasContentPending) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
        if session.activationState == .activated {
            receive(session.receivedApplicationContext[WatchSnapshot.key] as? Data)
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let active = activationState == .activated
        let data: Data? = active ? (session.receivedApplicationContext[WatchSnapshot.key] as? Data) : nil
        Task { @MainActor [weak self] in
            self?.activating = false
            self?.activationFailed = !active
            self?.receive(data)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext[WatchSnapshot.key] as? Data else { return }
        Task { @MainActor [weak self] in self?.receive(data) }
    }

    private func receive(_ data: Data?) {
        guard let data, let incoming = WatchSnapshot.decode(data, newerThan: snapshot) else { return }
        WatchSnapshotStore.save(data)
        snapshot = incoming
        WidgetCenter.shared.reloadTimelines(ofKind: WatchSnapshotStore.widgetKind)
    }
}
