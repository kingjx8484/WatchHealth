import Foundation
import WidgetKit

extension WidgetSnapshot {
    init(_ source: WatchSnapshot, calendar: Calendar = .current) {
        let stamp = source.readAt ?? source.updatedAt
        let current = source.isCurrent(at: source.updatedAt, calendar: calendar) && stamp <= source.updatedAt
        let minutes = current ? source.sleepMinutes : nil
        self.init(updatedAt: stamp, timeZoneID: calendar.timeZone.identifier,
                  recoveryScore: current && source.sleepOngoing != true ? source.recoveryScore : nil,
                  sleepMinutes: minutes, sleepOngoing: minutes != nil && source.sleepOngoing == true,
                  steps: current ? source.steps : nil)
    }

    func matchesDisplay(of previous: WidgetSnapshot, calendar: Calendar = .current) -> Bool {
        guard updatedAt >= previous.updatedAt,
              let minute = calendar.dateInterval(of: .minute, for: previous.updatedAt), updatedAt < minute.end else { return false }
        return timeZoneID == previous.timeZoneID && recoveryScore == previous.recoveryScore
            && sleepMinutes == previous.sleepMinutes && sleepOngoing == previous.sleepOngoing && steps == previous.steps
    }
}

extension WidgetSnapshotStore {
    @MainActor
    static func publish(_ source: WatchSnapshot) {
        guard let store = shared else { return }
        do {
            guard try store.replace(with: WidgetSnapshot(source)) else { return }
        } catch {
            try? FileManager.default.removeItem(at: store.file)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    func replace(with snapshot: WidgetSnapshot) throws -> Bool {
        if let previous = try? load(), snapshot.matchesDisplay(of: previous) { return false }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }
}
