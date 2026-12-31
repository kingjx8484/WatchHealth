#if os(iOS)
import Foundation

struct WidgetSnapshot: Codable, Equatable, Sendable {
    let updatedAt: Date
    let timeZoneID: String
    let recoveryScore: Int?
    let sleepMinutes: Int?
    let sleepOngoing: Bool
    let steps: Int?

    var hasReadings: Bool { recoveryScore != nil || sleepMinutes != nil || steps != nil }

    var isValid: Bool {
        (0...100).contains(recoveryScore ?? 0) && (sleepMinutes ?? 0) >= 0 && (steps ?? 0) >= 0
            && (!sleepOngoing || (sleepMinutes != nil && recoveryScore == nil))
    }

    func isCurrent(at now: Date, calendar: Calendar = .current) -> Bool {
        updatedAt <= now && timeZoneID == calendar.timeZone.identifier && calendar.isDate(updatedAt, inSameDayAs: now)
    }

    var sleepText: String? {
        guard let minutes = sleepMinutes else { return nil }
        if minutes == 0 { return "不足1分钟" }
        if minutes < 60 { return "\(minutes)分钟" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)小时" : "\(hours)时\(remainder)分"
    }
}

struct WidgetSnapshotDisplay: Equatable, Sendable {
    let date: Date
    let readings: WidgetSnapshot?
    let notice: String?
    let timeLabel: String

    init(date: Date, snapshot: WidgetSnapshot? = nil, calendar: Calendar = .current) {
        self.date = date
        guard let snapshot, snapshot.isValid else {
            readings = nil
            notice = "暂无数据"
            timeLabel = "尚未更新"
            return
        }
        let current = snapshot.isCurrent(at: date, calendar: calendar)
        readings = current && snapshot.hasReadings ? snapshot : nil
        notice = current ? (snapshot.hasReadings ? nil : "暂无数据") : "数据已过期"
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: snapshot.updatedAt)
        let clock = String(format: "%02ld:%02ld", parts.hour ?? 0, parts.minute ?? 0)
        if readings != nil {
            timeLabel = "更新 \(clock)"
        } else {
            let year = current ? "" : "\(parts.year ?? 0)/"
            timeLabel = "更新 \(year)\(parts.month ?? 0)/\(parts.day ?? 0) \(clock)"
        }
    }

    static func timeline(snapshot: WidgetSnapshot?, at now: Date, calendar: Calendar = .current) -> [Self] {
        let current = Self(date: now, snapshot: snapshot, calendar: calendar)
        guard let snapshot, snapshot.isValid, snapshot.isCurrent(at: now, calendar: calendar),
              let midnight = calendar.dateInterval(of: .day, for: now)?.end else {
            return [current]
        }
        return [current, Self(date: midnight, snapshot: snapshot, calendar: calendar)]
    }
}

struct WidgetSnapshotStore {
    static let kind = "WatchHealthWidget"
    static let group = "group.com.example.watchhealth"
    let file: URL

    static var shared: WidgetSnapshotStore? {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return WidgetSnapshotStore(file: root.appendingPathComponent("Library/Caches/WatchHealth.widget.v1.json"))
    }

    func load() throws -> WidgetSnapshot? {
        do {
            let data = try Data(contentsOf: file)
            return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}
#endif
