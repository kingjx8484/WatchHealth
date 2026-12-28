import Foundation
import HealthKit

extension HealthKitManager {
    func dashboard(at now: Date) async -> Dashboard {
        async let recovery = recoveryReport(at: now)
        async let activity = activityReadings(at: now)
        var history: [String: MetricHistory] = [:]
        let baselines: [HKQuantityTypeIdentifier] = [.restingHeartRate, .appleSleepingWristTemperature, .oxygenSaturation]
        for metric in HealthMetric.bodyMetrics where metric.id != HKQuantityTypeIdentifier.vo2Max.rawValue {
            guard !Task.isCancelled else { break }
            let needsBaseline = baselines.contains { $0.rawValue == metric.id }
            let result = await trend(for: metric, period: needsBaseline ? .month : .week, at: now)
            if case .value(let series) = result {
                history[metric.id] = MetricHistory(
                    points: series.points, at: now, calendar: .current,
                    positiveOnly: metric.id == HKQuantityTypeIdentifier.restingHeartRate.rawValue
                )
            }
        }
        return await Dashboard(recovery: recovery, history: history, activity: activity)
    }

    private func recoveryReport(at now: Date) async -> RecoveryReport {
        let result = await sleepNights(at: now, count: RecoveryReport.historyDays + 1)
        guard !Task.isCancelled, case .value(let nights) = result,
              let start = nights.compactMap({ $0.segments.first?.start }).min(),
              let end = nights.compactMap({ $0.segments.last?.end }).max() else { return RecoveryReport() }
        let interval = DateInterval(start: start, end: end)
        async let hrv = readings(.heartRateVariabilitySDNN, unit: .milliseconds, in: interval)
        async let pulse = readings(.heartRate, unit: .perMinute, in: interval)
        let samples = await (hrv, pulse)
        guard !Task.isCancelled else { return RecoveryReport() }
        let records = NightReading.aggregate(nights: nights, hrv: samples.0, heartRate: samples.1)
        return RecoveryReport(newestFirst: records)
    }

    func readings(
        _ identifier: HKQuantityTypeIdentifier, unit: MetricUnit, in interval: DateInterval
    ) async -> [TimedReading] {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end,
                                                   options: identifier == .appleSleepingWristTemperature ? [] : .strictStartDate)
        guard let records = try? await samples(of: HKQuantityType(identifier), matching: predicate) else { return [] }
        return records.compactMap { sample in
            guard let sample = sample as? HKQuantitySample,
                  let value = try? numericValue(sample.quantity, in: unit) else { return nil }
            return TimedReading(date: sample.startDate, value: value, endDate: sample.endDate)
        }
    }

    private func activityReadings(at now: Date) async -> ActivityReadings {
        guard !Task.isCancelled else { return ActivityReadings() }
        let calendar = Calendar.current
        var components = calendar.dateComponents([.era, .year, .month, .day], from: now)
        components.calendar = calendar
        let predicate = HKQuery.predicateForActivitySummary(with: components)
        let query = HKActivitySummaryQueryDescriptor(predicate: predicate)
        var readings = ActivityReadings()
        if let summary = try? await run(query).first {
            func value(_ quantity: HKQuantity?, _ unit: HKUnit) -> Double? {
                guard let quantity, quantity.is(compatibleWith: unit) else { return nil }
                return DashboardMath.nonnegative(quantity.doubleValue(for: unit))
            }
            readings = ActivityReadings(
                calories: value(summary.activeEnergyBurned, .kilocalorie()),
                minutes: value(summary.appleExerciseTime, .minute()),
                hours: value(summary.appleStandHours, .count()),
                calorieGoal: value(summary.activeEnergyBurnedGoal, .kilocalorie()),
                minuteGoal: value(summary.exerciseTimeGoal, .minute()),
                hourGoal: value(summary.standHoursGoal, .count())
            )
        }
        if readings.hours == nil, !Task.isCancelled {
            let today = HKQuery.predicateForSamples(withStart: calendar.startOfDay(for: now), end: now, options: .strictStartDate)
            let results = try? await samples(of: HKCategoryType(.appleStandHour), matching: today)
            let hours = (results ?? []).compactMap { sample -> (date: Date, stood: Bool)? in
                guard let sample = sample as? HKCategorySample,
                      let category = HKCategoryValueAppleStandHour(rawValue: sample.value) else { return nil }
                return (sample.startDate, category == .stood)
            }
            readings.hours = ActivityReadings.stoodHours(hours, calendar: calendar)
        }
        return readings
    }
}
