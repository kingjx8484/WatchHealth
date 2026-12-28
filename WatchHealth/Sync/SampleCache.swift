import Foundation
import HealthKit

actor SampleCache {
    private struct Index: Codable {
        let window: CacheWindow
        let anchorData: Data
        let files: [Int: UUID]
    }

    private let directory: URL
    private let fileManager = FileManager.default

    init(directory: URL = URL.cachesDirectory.appending(path: "WatchHealth-v2", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    func discard(_ metric: HealthMetric) throws {
        try removeIfPresent(folder(for: metric))
        try removeLegacy(metric)
    }

    func synchronize(_ metric: HealthMetric, using manager: HealthKitManager) async throws -> Bool {
        try Task.checkCancellation()
        let now = Date()
        let cutoff = SampleRange.month.start(at: now) ?? now
        try removeLegacy(metric)
        return try await synchronize(metric, cutoff: cutoff, now: now) { start, anchor in
            try await manager.changes(for: metric, since: start, anchor: anchor)
        }
    }

    func synchronize(
        _ metric: HealthMetric, cutoff: Date, now: Date,
        read: @Sendable (Date, HKQueryAnchor?) async throws -> SampleChanges
    ) async throws -> Bool {
        try Task.checkCancellation()
        let folder = folder(for: metric)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let indexURL = folder.appending(path: "index.json")
        let names = try fileManager.contentsOfDirectory(atPath: folder.path)
        let entry = try readIndex(at: indexURL, names: Set(names))
        var anchor: HKQueryAnchor?
        if let entry, entry.window.canResume(cutoff: cutoff, now: now) {
            anchor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: entry.anchorData)
        }
        let queryStart = anchor == nil ? cutoff : (entry?.window.queryStart ?? cutoff)
        let changes: SampleChanges
        do {
            changes = try await read(queryStart, anchor)
        } catch let error as HKError where error.code == .errorInvalidArgument && anchor != nil {
            try Task.checkCancellation()
            anchor = nil
            changes = try await read(cutoff, nil)
        }
        try Task.checkCancellation()
        let changed = anchor == nil || changes.received > 0 || entry?.window.retainedSince != cutoff
        var files: [Int: UUID] = anchor == nil ? [:] : (entry?.files ?? [:])
        let update = CacheUpdate(existing: Set(files.keys), records: changes.additions, deleted: changes.deleted,
                                 cutoff: cutoff, now: now, previousCutoff: entry?.window.retainedSince)
        let window = CacheWindow(cutoff: cutoff, now: now, previous: anchor == nil ? nil : entry?.window,
                                 deferredEnd: update.deferredEnd)
        for bucket in update.expired { files[bucket] = nil }
        for bucket in update.affected {
            try Task.checkCancellation()
            var existing: [SampleRecord] = []
            if let file = files[bucket] {
                let data = try Data(contentsOf: folder.appending(path: file.uuidString))
                do {
                    existing = try JSONDecoder().decode([SampleRecord].self, from: data)
                } catch {
                    try removeIfPresent(indexURL)
                    throw error
                }
            }
            let additions = update.additions[bucket] ?? []
            if additions.isEmpty && !existing.contains(where: { $0.endDate < cutoff || changes.deleted.contains($0.id) }) {
                continue
            }
            let records = SampleProcessing.merge(existing, additions: additions, deleted: changes.deleted,
                                                 since: cutoff, before: now)
            guard !records.isEmpty else {
                files[bucket] = nil
                continue
            }
            let file = UUID()
            let data = try JSONEncoder().encode(records)
            try data.write(to: folder.appending(path: file.uuidString), options: [.atomic, .completeFileProtection])
            files[bucket] = file
        }
        try Task.checkCancellation()
        let archived: Data
        if let entry, changes.anchor == anchor {
            archived = entry.anchorData
        } else {
            archived = try NSKeyedArchiver.archivedData(withRootObject: changes.anchor, requiringSecureCoding: true)
        }
        let data = try JSONEncoder().encode(Index(window: window, anchorData: archived, files: files))
        try data.write(to: indexURL, options: [.atomic, .completeFileProtection])
        let retained = Set(files.values.map(\.uuidString))
        for name in names where name != indexURL.lastPathComponent && !retained.contains(name) {
            try removeIfPresent(folder.appending(path: name))
        }
        return changed
    }

    private func folder(for metric: HealthMetric) -> URL {
        directory.appending(path: metric.id, directoryHint: .isDirectory)
    }

    private func removeLegacy(_ metric: HealthMetric) throws {
        try removeIfPresent(URL.cachesDirectory.appending(path: "WatchHealth-v1").appending(path: metric.id + ".json"))
        let key = "WatchHealth.anchor.v1.\(metric.id)"
        if UserDefaults.standard.object(forKey: key) != nil { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try fileManager.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        }
    }

    private func readIndex(at url: URL, names: Set<String>) throws -> Index? {
        guard names.contains(url.lastPathComponent) else { return nil }
        let data = try Data(contentsOf: url)
        guard let index = try? JSONDecoder().decode(Index.self, from: data),
              index.files.values.allSatisfy({ names.contains($0.uuidString) }) else { return nil }
        return index
    }
}
