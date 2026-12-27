import Foundation
import HealthKit

extension HealthKitManager {
    func sleepNights(at now: Date) async -> QueryResult<[SleepSummary]> {
        await result {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: now)
            let nights = (0..<7).compactMap { offset -> DateInterval? in
                guard let wakeDay = calendar.date(byAdding: .day, value: -offset, to: today),
                      let previousDay = calendar.date(byAdding: .day, value: -1, to: wakeDay),
                      let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: previousDay),
                      let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: wakeDay) else {
                    return nil
                }
                return DateInterval(start: evening, end: min(noon, now))
            }
            guard let newest = nights.first, let oldest = nights.last else { return nil }
            let predicate = HKQuery.predicateForSamples(withStart: oldest.start, end: newest.end, options: [])
            let records = try await samples(of: HKCategoryType(.sleepAnalysis), matching: predicate)
            let summaries = nights.map { SleepSummary(samples: records, within: $0) }
            return summaries.allSatisfy { $0.segments.isEmpty } ? nil : summaries
        }
    }
}
