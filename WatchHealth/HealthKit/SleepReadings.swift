import Foundation
import HealthKit

extension HealthKitManager {
    func firstSleepStart(at now: Date) async -> QueryResult<Date> {
        await result {
            let asleep = HKCategoryValueSleepAnalysis.predicateForSamples(equalTo: [
                .asleepCore, .asleepDeep, .asleepREM, .asleepUnspecified
            ])
            let past = HKQuery.predicateForSamples(withStart: nil, end: now, options: [])
            let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [asleep, past])
            var limit = 8
            while true {
                let records = try await samples(of: HKCategoryType(.sleepAnalysis), matching: predicate,
                                                limit: limit, earliestStartFirst: true)
                if let start = SleepSummary.firstSleepStart(in: SleepSummary.segments(from: records), before: now) {
                    return start
                }
                guard records.count == limit, limit <= Int.max / 2 else { return nil }
                limit *= 2
            }
        }
    }

    func sleepNights(at now: Date, count: Int = 7, calendar: Calendar = .current) async -> QueryResult<[SleepSummary]> {
        await result {
            let nights = SleepSummary.windows(at: now, count: count, calendar: calendar)
            let summaries = try await sleepSummaries(in: nights, at: now)
            return summaries.allSatisfy { $0.segments.isEmpty && !$0.hasUnstagedSleep } ? nil : summaries
        }
    }

    private func sleepSummaries(in windows: [DateInterval], at now: Date, forNap: Bool = false) async throws -> [SleepSummary] {
        guard let newest = windows.first, let oldest = windows.last else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: oldest.start, end: newest.end, options: [])
        let records = try await samples(of: HKCategoryType(.sleepAnalysis), matching: predicate)
        let segments = SleepSummary.segments(from: records)
        return try windows.map { window in
            try Task.checkCancellation()
            return SleepSummary(segments: segments, within: window, forNap: forNap, asOf: now)
        }
    }

    func tonightOngoing(in window: DateInterval, at now: Date) async -> QueryResult<Bool> {
        await result {
            let tonight = try await sleepSummaries(in: [window], at: now)
            return tonight.first?.isOngoing
        }
    }

    func sleepData(mode: SleepMode, day: Date, at now: Date, calendar: Calendar) async -> QueryResult<SleepData> {
        await result {
            let windows = mode.windows(for: day, at: now, calendar: calendar)
            let summaries = try await sleepSummaries(in: windows, at: now, forNap: mode == .nap)
            try Task.checkCancellation()
            guard !summaries.isEmpty else { return nil }
            var data = SleepData(summaries: summaries, mode: mode)
            if let window = data.tonightWindow(through: day, at: now, calendar: calendar) {
                data.tonightOngoing = await tonightOngoing(in: window, at: now)
                try Task.checkCancellation()
            }
            return data
        }
    }

    func comparisonNight(day: Date, at now: Date, calendar: Calendar) async -> QueryResult<SleepData> {
        await result {
            guard let window = SleepMode.night.windows(for: day, at: now, calendar: calendar).first else { return nil }
            let summaries = try await sleepSummaries(in: [window], at: now)
            return SleepData(summaries: summaries)
        }
    }

    func sleepVitals(for nights: [SleepSummary]) async -> SleepVitals {
        guard let start = nights.compactMap({ $0.segments.first?.start }).min(),
              let end = nights.first?.segments.last?.end, start < end else { return SleepVitals() }
        let interval = DateInterval(start: start, end: end)
        async let variability = vitalReadings(.variability, in: interval)
        async let pulse = vitalReadings(.pulse, in: interval)
        async let breathing = vitalReadings(.breathing, in: interval)
        async let oxygen = vitalReadings(.oxygen, in: interval)
        async let wrist = vitalReadings(.wrist, in: interval)
        return await SleepVitals(newestFirst: nights, results: [
            .variability: variability, .pulse: pulse, .breathing: breathing, .oxygen: oxygen, .wrist: wrist
        ], pendingReadIDs: pendingReadIDs)
    }

    private func vitalReadings(_ vital: SleepVital, in interval: DateInterval) async -> QueryResult<[TimedReading]> {
        await readings(vital.identifier, unit: vital.unit, in: interval)
    }
}
