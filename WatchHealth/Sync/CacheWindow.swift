import Foundation

struct CacheWindow: Codable, Sendable {
    let queryStart: Date
    let retainedSince: Date
    let lastRebuild: Date
    let lastSync: Date
    let deferredEnd: Date?

    init(cutoff: Date, now: Date, previous: CacheWindow? = nil, deferredEnd: Date? = nil) {
        queryStart = previous?.queryStart ?? cutoff
        retainedSince = cutoff
        lastRebuild = previous?.lastRebuild ?? now
        lastSync = now
        self.deferredEnd = [previous?.deferredEnd, deferredEnd].compactMap { $0 }.min()
    }

    func canResume(cutoff: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(lastRebuild)
        guard now >= lastSync, deferredEnd.map({ now <= $0 }) ?? true else { return false }
        return queryStart <= retainedSince && retainedSince <= cutoff && age >= 0 && age < 7 * 86_400
    }
}
