import Foundation

private extension AnalysisMetric {
    var favoriteID: String {
        switch self {
        case .stress: return "stress"
        case .variability: return "variability"
        case .resting: return "resting"
        case .sleep: return "sleep"
        case .exercise: return "exercise"
        case .daylight: return "daylight"
        }
    }
}

struct AnalysisFavorites: Equatable, Sendable {
    private var identifiers: [String] = []

    func contains(_ metric: AnalysisMetric) -> Bool {
        identifiers.contains(metric.favoriteID)
    }

    mutating func toggle(_ metric: AnalysisMetric) {
        if let index = identifiers.firstIndex(of: metric.favoriteID) {
            identifiers.remove(at: index)
        } else {
            identifiers.append(metric.favoriteID)
        }
    }

    func setting(_ metric: AnalysisMetric, favorite: Bool) -> AnalysisFavorites {
        var updated = self
        if contains(metric) != favorite { updated.toggle(metric) }
        return updated
    }

    func orderedMetrics(excluding excluded: AnalysisMetric? = nil) -> [AnalysisMetric] {
        let options = AnalysisMetric.allCases.filter { $0 != excluded }
        let favorites = identifiers.compactMap { identifier in
            options.first { $0.favoriteID == identifier }
        }
        return favorites + options.filter { !contains($0) }
    }
}

extension AnalysisFavorites {
    private static let storageKey = "WatchHealth.analysisFavorites"

    static func load(from defaults: UserDefaults = .standard) -> AnalysisFavorites {
        var favorites = AnalysisFavorites()
        for value in defaults.array(forKey: storageKey) ?? [] {
            guard let stored = value as? String else { continue }
            let identifier = AnalysisMetric(rawValue: stored)?.favoriteID ?? stored
            if !identifier.isEmpty && !favorites.identifiers.contains(identifier) {
                favorites.identifiers.append(identifier)
            }
        }
        return favorites
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(identifiers, forKey: Self.storageKey)
    }

    static func update(_ metric: AnalysisMetric, favorite: Bool, in defaults: UserDefaults = .standard) -> AnalysisFavorites {
        let latest = load(from: defaults)
        let updated = latest.setting(metric, favorite: favorite)
        if updated != latest { updated.save(to: defaults) }
        return updated
    }
}
