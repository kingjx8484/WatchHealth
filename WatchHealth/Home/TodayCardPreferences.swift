import Foundation

enum TodayCard: String, CaseIterable {
    case quickRecords, state, baseline, habits, activity, metrics

    var title: String {
        switch self {
        case .quickRecords: return "快捷记录"
        case .state: return "今日状态"
        case .baseline: return "个人基线"
        case .habits: return "今日习惯"
        case .activity: return "活动圆环"
        case .metrics: return "身体指标与更多记录"
        }
    }
}

struct TodayCardPreferences: Equatable {
    private(set) var order: [TodayCard]
    private(set) var hidden: Set<TodayCard>

    init(order: [TodayCard] = TodayCard.allCases, hidden: Set<TodayCard> = []) {
        var seen = Set<TodayCard>()
        self.order = (order + TodayCard.allCases).filter { seen.insert($0).inserted }
        self.hidden = hidden
    }

    mutating func move(_ card: TodayCard, up: Bool) {
        guard let index = order.firstIndex(of: card) else { return }
        let destination = up ? index - 1 : index + 1
        guard order.indices.contains(destination) else { return }
        order.swapAt(index, destination)
    }

    mutating func setVisible(_ visible: Bool, for card: TodayCard) {
        if visible { hidden.remove(card) } else { hidden.insert(card) }
    }

    mutating func restoreDefaults() {
        self = TodayCardPreferences()
    }
}

extension TodayCardPreferences {
    private static let storageKey = "WatchHealth.todayCards"

    static func load(from defaults: UserDefaults = .standard) -> TodayCardPreferences {
        guard let stored = defaults.dictionary(forKey: storageKey) as? [String: [String]],
              let order = stored["order"], let hidden = stored["hidden"] else {
            let dismissed = defaults.bool(forKey: "WatchHealth.baselineDismissed")
            return TodayCardPreferences(hidden: dismissed ? [.baseline] : [])
        }
        return TodayCardPreferences(order: order.compactMap { TodayCard(rawValue: $0) },
                                    hidden: Set(hidden.compactMap { TodayCard(rawValue: $0) }))
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(["order": order.map(\.rawValue), "hidden": hidden.map(\.rawValue)], forKey: Self.storageKey)
    }
}
