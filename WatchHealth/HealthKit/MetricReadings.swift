import Foundation
import HealthKit

extension HealthKitManager {
    private enum ReadingError: Error {
        case incompatibleUnit
        case nonFiniteValue
    }

    func numericValue(_ quantity: HKQuantity, in unit: MetricUnit) throws -> Double {
        let target = unit.healthKitUnit
        guard quantity.is(compatibleWith: target) else { throw ReadingError.incompatibleUnit }
        let value = quantity.doubleValue(for: target)
        guard value.isFinite else { throw ReadingError.nonFiniteValue }
        return value
    }

    func recentSamples(for metric: HealthMetric, before date: Date, limit: Int) async throws -> [MetricSample] {
        let predicate = Self.recordPredicate(since: nil, through: date)
        let matches = try await samples(of: metric.sampleType, matching: predicate, limit: limit)
        return try matches.compactMap { sample in
            try record(sample, for: metric)?.metricSample(for: metric, recording: sample as? HKElectrocardiogram)
        }
    }

    func exerciseHeartRateZones(on day: Date, at now: Date, calendar: Calendar = .current) async -> QueryResult<ExerciseHeartRateZones> {
        guard canQuery(HealthMetric.exerciseTime.sampleType), canQuery(HealthMetric.heartRate.sampleType),
              let interval = ExerciseWindows.dayInterval(for: day, through: now, calendar: calendar) else { return .empty }
        let exercise = await readings(.appleExerciseTime, unit: .minutes, in: interval)
        if exercise.didFail { return .failed }
        guard !Task.isCancelled, let samples = exercise.payload,
              let windows = ExerciseWindows(samples: samples, within: interval) else { return .empty }
        let pulse = await readings(.heartRate, unit: .perMinute, in: windows.span)
        if pulse.didFail { return .failed }
        guard !Task.isCancelled, let heartRates = pulse.payload,
              let zones = ExerciseHeartRateZones(windows: windows, heartRates: heartRates) else { return .empty }
        return .value(zones)
    }

    func record(_ sample: HKSample, for metric: HealthMetric) throws -> SampleRecord? {
        let value: SampleRecord.Value
        var seriesCount: Int?
        switch metric.source {
        case .quantity(_, let unit):
            guard let reading = sample as? HKQuantitySample else { return nil }
            value = .quantity(try numericValue(reading.quantity, in: unit))
            if reading.count > 1 { seriesCount = reading.count }
        case .sleep:
            guard let category = sample as? HKCategorySample else { return nil }
            value = .sleep(category.value)
        case .electrocardiogram:
            guard let ecg = sample as? HKElectrocardiogram else { return nil }
            value = .electrocardiogram(ecg.classification.rawValue)
        }
        return SampleRecord(
            id: sample.uuid, startDate: sample.startDate, endDate: sample.endDate, value: value,
            deviceName: sample.device?.name ?? sample.device?.model ?? sample.sourceRevision.source.name,
            seriesCount: seriesCount
        )
    }

    func dailySummary(for metric: HealthMetric, in interval: DateInterval) async throws -> MetricValue? {
        switch metric.source {
        case .quantity(let type, let unit):
            guard let quantity = try await statistic(for: type, in: interval) else { return nil }
            return .quantity(try numericValue(quantity, in: unit), unit)
        case .sleep:
            let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end)
            let stages = try await samples(of: metric.sampleType, matching: predicate)
            let summary = SleepSummary(samples: stages, within: interval)
            return summary.recordedSleepDuration.map(MetricValue.sleepDuration)
        case .electrocardiogram:
            let predicate = HKQuery.predicateForSamples(
                withStart: interval.start, end: interval.end, options: .strictStartDate
            )
            let recordings = try await samples(of: metric.sampleType, matching: predicate)
            return recordings.isEmpty ? nil : .recordingCount(recordings.count)
        }
    }
}
