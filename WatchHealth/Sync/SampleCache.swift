import Foundation
import HealthKit

actor SampleCache {
    private struct Entry: Codable {
        let queryStart: Date
        let records: [SampleRecord]
    }

    private let directory = URL.cachesDirectory.appending(path: "WatchHealth-v1", directoryHint: .isDirectory)
    private let defaults = UserDefaults.standard

    func preview(for metric: HealthMetric, at now: Date) -> MetricSnapshot? {
        guard let entry = try? read(metric), let cutoff = SampleRange.month.start(at: now) else { return nil }
        let current = entry.records.filter { $0.endDate >= cutoff }
        return MetricSnapshot(records: current, metric: metric, at: now)
    }

    func synchronize(_ metric: HealthMetric, using manager: HealthKitManager) async throws -> MetricSnapshot {
        let cutoff = SampleRange.month.start(at: Date()) ?? Date()
        let key = "WatchHealth.anchor.v1.\(metric.id)"
        let entry = try read(metric)
        var anchor: HKQueryAnchor?
        if let entry, entry.queryStart <= cutoff, let data = defaults.data(forKey: key) {
            anchor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
        }
        var start = anchor == nil ? cutoff : (entry?.queryStart ?? cutoff)
        let changes: SampleChanges
        do {
            changes = try await manager.changes(for: metric, since: start, anchor: anchor)
        } catch let error as HKError where error.code == .errorInvalidArgument && anchor != nil {
            anchor = nil
            start = cutoff
            changes = try await manager.changes(for: metric, since: start, anchor: nil)
        }
        let existing = anchor == nil ? [] : (entry?.records ?? [])
        try Task.checkCancellation()

        let records: [SampleRecord]
        if anchor != nil, changes.received == 0, !existing.contains(where: { $0.endDate < cutoff }) {
            records = existing
        } else {
            records = SampleProcessing.merge(existing, additions: changes.additions, deleted: changes.deleted, since: cutoff)
            let data = try JSONEncoder().encode(Entry(queryStart: start, records: records))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if anchor == nil { defaults.removeObject(forKey: key) }
            try data.write(to: file(for: metric), options: [.atomic, .completeFileProtection])
        }
        let archived = try NSKeyedArchiver.archivedData(withRootObject: changes.anchor, requiringSecureCoding: true)
        defaults.set(archived, forKey: key)
        return MetricSnapshot(records: records, metric: metric, at: Date())
    }

    private func file(for metric: HealthMetric) -> URL {
        directory.appending(path: metric.id + ".json")
    }

    private func read(_ metric: HealthMetric) throws -> Entry? {
        do {
            let data = try Data(contentsOf: file(for: metric))
            return try JSONDecoder().decode(Entry.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch is DecodingError {
            return nil
        }
    }
}
