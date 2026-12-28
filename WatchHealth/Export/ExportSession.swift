import Foundation
import Observation
import SwiftUI
import UIKit

struct ExportOptions: Equatable {
    var range: SampleRange = .week
    var format: ExportFormat = .json
    var selected: Set<String> = []

    func enabledIDs(among available: Set<String>) -> Set<String> {
        selected.intersection(available)
    }
}

struct ExportRequest: Equatable {
    let options: ExportOptions
    private let revisions: [String: String]
    var metrics: [HealthMetric] { HealthMetric.all.filter { revisions[$0.id] != nil } }

    init?(options: ExportOptions, available: Set<String>, revision: (HealthMetric) -> String) {
        let selected = options.enabledIDs(among: available)
        let metrics = HealthMetric.all.filter { selected.contains($0.id) }
        guard !metrics.isEmpty else { return nil }
        self.options = options
        revisions = Dictionary(uniqueKeysWithValues: metrics.map { ($0.id, revision($0)) })
    }
}

@MainActor
@Observable
final class ExportSession {
    private(set) var prepared: ExportFile?
    private(set) var sharing: ExportFile?
    @ObservationIgnored private(set) var cleanup: Task<Void, Never>?
    private let timeout: Duration

    init(timeout: Duration = .seconds(300)) {
        self.timeout = timeout
    }

    func prepare(_ file: ExportFile) {
        guard sharing == nil else {
            file.remove()
            return
        }
        discardPrepared()
        prepared = file
        scheduleCleanup(for: file.id)
    }

    @discardableResult
    func beginSharing(id: URL) -> Bool {
        guard let file = prepared, file.id == id else { return false }
        guard file.isReadable else {
            discardPrepared()
            return false
        }
        sharing = file
        prepared = nil
        scheduleCleanup(for: id)
        return true
    }

    func discardPrepared() {
        guard let prepared else { return }
        cleanup?.cancel()
        cleanup = nil
        prepared.remove()
        self.prepared = nil
    }

    func finishSharing(id: URL? = nil) {
        guard let sharing, id == nil || id == sharing.id else { return }
        cleanup?.cancel()
        cleanup = nil
        sharing.remove()
        self.sharing = nil
    }

    func revalidate(_ status: ReadAuthorization) {
        guard let file = prepared ?? sharing, !file.permitted(by: status) else { return }
        discardPrepared()
        finishSharing()
    }

    func invalidate(metricID: String) {
        if prepared?.metricIDs.contains(metricID) == true { discardPrepared() }
        if sharing?.metricIDs.contains(metricID) == true { finishSharing() }
    }

    private func scheduleCleanup(for id: URL) {
        cleanup?.cancel()
        cleanup = Task { @MainActor in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard !Task.isCancelled else { return }
            if prepared?.id == id { discardPrepared() }
            finishSharing(id: id)
        }
    }
}

struct ExportShareSheet: UIViewControllerRepresentable {
    let file: ExportFile
    let completion: @MainActor () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in completion() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
