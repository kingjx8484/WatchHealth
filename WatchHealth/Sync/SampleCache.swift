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
        try Task.checkCancellation()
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
        var window = anchor == nil ? nil : entry?.window
        var files: [Int: UUID] = anchor == nil ? [:] : (entry?.files ?? [:])
        var changed = anchor == nil || window?.retainedSince != cutoff
        var canRebuild = anchor != nil
        var staged: Set<UUID> = []
        defer {
            for file in staged { try? removeIfPresent(folder.appending(path: file.uuidString)) }
        }
        while true {
            try Task.checkCancellation()
            let changes: SampleChanges
            do {
                changes = try await read(window?.queryStart ?? cutoff, anchor)
            } catch let error as HKError where error.code == .errorInvalidArgument && canRebuild {
                canRebuild = false
                changed = true
                anchor = nil
                window = nil
                files.removeAll()
                continue
            }
            try Task.checkCancellation()
            let more = try changes.hasNextPage(after: anchor)
            changed = changed || more
            let update = CacheUpdate(existing: Set(files.keys), records: changes.additions, deleted: changes.deleted,
                                     cutoff: cutoff, now: now, previousCutoff: window?.retainedSince)
            let next = CacheWindow(cutoff: cutoff, now: now, previous: window, deferredEnd: update.deferredEnd)
            try apply(update, deleted: changes.deleted, window: next, folder: folder, files: &files, staged: &staged)
            if more {
                anchor = changes.anchor
                window = next
                continue
            }
            let archived: Data
            if let entry, !changed, changes.anchor == anchor {
                archived = entry.anchorData
            } else {
                archived = try NSKeyedArchiver.archivedData(withRootObject: changes.anchor, requiringSecureCoding: true)
            }
            let data = try JSONEncoder().encode(Index(window: next, anchorData: archived, files: files))
            try Task.checkCancellation()
            try data.write(to: indexURL, options: [.atomic, .completeFileProtection])
            staged.subtract(files.values)
            let retained = Set(files.values.map(\.uuidString))
            for name in names where name != indexURL.lastPathComponent && !retained.contains(name) {
                try removeIfPresent(folder.appending(path: name))
            }
            return changed
        }
    }

    private func apply(_ update: CacheUpdate, deleted: Set<UUID>, window: CacheWindow, folder: URL,
                       files: inout [Int: UUID], staged: inout Set<UUID>) throws {
        let cutoff = window.retainedSince
        for bucket in update.expired { files[bucket] = nil }
        for bucket in update.affected {
            try Task.checkCancellation()
            var existing: [SampleRecord] = []
            if let file = files[bucket] {
                let data = try Data(contentsOf: folder.appending(path: file.uuidString))
                do {
                    existing = try JSONDecoder().decode([SampleRecord].self, from: data)
                } catch {
                    try removeIfPresent(folder.appending(path: "index.json"))
                    throw error
                }
            }
            let additions = update.additions[bucket] ?? []
            if additions.isEmpty && !existing.contains(where: { $0.endDate < cutoff || deleted.contains($0.id) }) {
                continue
            }
            let records = SampleProcessing.merge(existing, additions: additions, deleted: deleted,
                                                 since: cutoff, before: window.lastSync)
            guard !records.isEmpty else {
                files[bucket] = nil
                continue
            }
            let file = files[bucket].flatMap { staged.contains($0) ? $0 : nil } ?? UUID()
            staged.insert(file)
            let data = try JSONEncoder().encode(records)
            try data.write(to: folder.appending(path: file.uuidString), options: [.atomic, .completeFileProtection])
            files[bucket] = file
        }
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
