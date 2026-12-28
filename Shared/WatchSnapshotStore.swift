#if os(watchOS)
import Foundation

enum WatchSnapshotStore {
    static let widgetKind = "WatchHealthComplication"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: "group.com.example.watchhealth") }

    static func load() -> WatchSnapshot? {
        guard let data = defaults?.data(forKey: WatchSnapshot.key) else { return nil }
        return WatchSnapshot.decode(data)
    }

    static func save(_ data: Data) {
        defaults?.set(data, forKey: WatchSnapshot.key)
    }
}
#endif
