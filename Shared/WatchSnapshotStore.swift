#if os(watchOS)
import Foundation

enum WatchSnapshotStore {
    static let widgetKind = "WatchHealthComplication"
    private static let group = "group.com.example.watchhealth"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: group) }
    private static var cache: WatchSnapshotCache? {
        guard let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return WatchSnapshotCache(file: directory.appendingPathComponent(WatchSnapshot.key))
    }

    static func load() -> WatchSnapshot? {
        guard let cache else { return nil }
        return try? cache.load(at: Date(), legacy: defaults?.data(forKey: WatchSnapshot.key))
    }

    @MainActor
    static func update(_ data: Data?, current: WatchSnapshot?, at now: Date) throws -> WatchSnapshotCache.Update? {
        guard let cache else { throw CocoaError(.fileNoSuchFile) }
        let result = try cache.update(data, current: current, at: now, legacy: defaults?.data(forKey: WatchSnapshot.key))
        if result != nil, FileManager.default.fileExists(atPath: cache.file.path),
           let defaults, defaults.object(forKey: WatchSnapshot.key) != nil {
            defaults.removeObject(forKey: WatchSnapshot.key)
        }
        return result
    }
}
#endif
