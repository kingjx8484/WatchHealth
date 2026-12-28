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
            let records = try await samples(of: HKCategoryType(.sleepAnalysis), matching: predicate,
                                            limit: 1, earliestStartFirst: true)
            return records.first?.startDate
        }
    }

    func sleepNights(at now: Date, count: Int = 7, calendar: Calendar = .current) async -> QueryResult<[SleepSummary]> {
        await result {
            let nights = SleepSummary.windows(at: now, count: count, calendar: calendar)
            let summaries = try await sleepSummaries(in: nights)
            return summaries.allSatisfy { $0.segments.isEmpty && !$0.hasUnstagedSleep } ? nil : summaries
        }
    }

    private func sleepSummaries(in windows: [DateInterval], forNap: Bool = false) async throws -> [SleepSummary] {
        guard let newest = windows.first, let oldest = windows.last else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: oldest.start, end: newest.end, options: [])
        let records = try await samples(of: HKCategoryType(.sleepAnalysis), matching: predicate)
        let segments = SleepSummary.segments(from: records)
        return try windows.map { window in
            try Task.checkCancellation()
            return SleepSummary(segments: segments, within: window, forNap: forNap)
        }
    }

    func sleepData(mode: SleepMode, day: Date, at now: Date, calendar: Calendar) async -> QueryResult<SleepData> {
        await result {
            let windows = mode.windows(for: day, at: now, calendar: calendar)
            let summaries = try await sleepSummaries(in: windows, forNap: mode == .nap)
            try Task.checkCancellation()
            guard let current = summaries.first else { return nil }
            guard mode == .night, current.recordedSleepDuration != nil,
                  let start = summaries.compactMap({ $0.segments.first?.start }).min(),
                  let end = current.segments.last?.end else {
                return SleepData(summaries: summaries, mode: mode)
            }
            let interval = DateInterval(start: start, end: end)
            async let variability = readings(.heartRateVariabilitySDNN, unit: .milliseconds, in: interval)
            async let pulse = readings(.heartRate, unit: .perMinute, in: interval)
            async let breathing = readings(.respiratoryRate, unit: .perMinute, in: interval)
            async let oxygen = readings(.oxygenSaturation, unit: .percent, in: interval)
            async let wrist = readings(.appleSleepingWristTemperature, unit: .celsius, in: interval)
            let samples: [SleepVital: [TimedReading]] = await [
                .variability: variability, .pulse: pulse, .breathing: breathing, .oxygen: oxygen, .wrist: wrist
            ]
            try Task.checkCancellation()
            return SleepData(summaries: summaries, vitals: SleepVitals(newestFirst: summaries, samples: samples))
        }
    }
}
