import Foundation
import HealthKit

struct NightSampleBatch {
    let wrist: Bool
    private(set) var seriesIDs: Set<UUID> = []
    private(set) var points: [TimedReading] = []

    mutating func collect(id: UUID, count: Int, point: @autoclosure () throws -> TimedReading) rethrows {
        if count > 1 && !wrist {
            seriesIDs.insert(id)
        } else {
            points.append(try point())
        }
    }
}

extension ActivityReadings {
    init(summary: HKActivitySummary) {
        func value(_ quantity: HKQuantity?, _ unit: HKUnit) -> Double? {
            guard let quantity, quantity.is(compatibleWith: unit) else { return nil }
            return DashboardMath.nonnegative(quantity.doubleValue(for: unit))
        }
        let timed = summary.activityMoveMode == .appleMoveTime
        self.init(
            calories: timed ? nil : value(summary.activeEnergyBurned, .kilocalorie()),
            minutes: value(summary.appleExerciseTime, .minute()), hours: value(summary.appleStandHours, .count()),
            calorieGoal: timed ? nil : value(summary.activeEnergyBurnedGoal, .kilocalorie()),
            minuteGoal: value(summary.exerciseTimeGoal, .minute()), hourGoal: value(summary.standHoursGoal, .count()),
            usesMoveTime: timed, moveMinutes: timed ? value(summary.appleMoveTime, .minute()) : nil,
            moveMinuteGoal: timed ? value(summary.appleMoveTimeGoal, .minute()) : nil
        )
    }
}

extension Dashboard {
    static func canCompareNightResting(newestFirst nights: [SleepSummary]) -> Bool {
        guard let current = nights.first, current.recordedSleepDuration != nil, !current.isOngoing else { return false }
        let history = nights.dropFirst().prefix(RecoveryReport.historyDays)
        return history.compactMap(\.recordedSleepDuration).count >= VitalComparison.minimumNights
    }

    static func aggregateRecovery(
        sleep: QueryResult<[SleepSummary]>, hrv: QueryResult<[TimedReading]> = .empty,
        heartRate: QueryResult<[TimedReading]> = .empty, restingHeartRate: QueryResult<[TimedReading]> = .empty
    ) -> (RecoveryReport, Set<String>) {
        var failed: Set<String> = []
        if sleep.didFail { failed.insert(HealthMetric.sleep.id) }
        if hrv.didFail { failed.insert(HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue) }
        if heartRate.didFail { failed.insert(HKQuantityTypeIdentifier.heartRate.rawValue) }
        if restingHeartRate.didFail { failed.insert(HKQuantityTypeIdentifier.restingHeartRate.rawValue) }
        let nights = sleep.payload ?? []
        let records = NightReading.aggregate(nights: nights, hrv: hrv.payload ?? [], heartRate: heartRate.payload ?? [])
        return (RecoveryReport(newestFirst: records, sleepSummaries: nights,
                               restingHeartRate: restingHeartRate.payload ?? []), failed)
    }
}

extension HealthKitManager {
    func dashboard(at now: Date) async -> Dashboard {
        async let recovery = recoveryReport(at: now)
        async let activity = activityReadings(at: now)
        var history: [String: MetricHistory] = [:]
        var failedHistory: Set<String> = []
        var stress: DailyStress?
        let baselines: [HKQuantityTypeIdentifier] = [.restingHeartRate, .appleSleepingWristTemperature, .oxygenSaturation,
                                                      .heartRateVariabilitySDNN]
        for metric in HealthMetric.bodyMetrics where metric.id != HKQuantityTypeIdentifier.vo2Max.rawValue {
            guard !Task.isCancelled else { break }
            let needsBaseline = baselines.contains { $0.rawValue == metric.id }
            let result = await trend(for: metric, period: needsBaseline ? .month : .week, at: now)
            if result.didFail { failedHistory.insert(metric.id) }
            if case .value(let series) = result {
                if metric.id == HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue {
                    stress = DailyStress(points: series.points, at: now, calendar: .current)
                }
                history[metric.id] = MetricHistory(
                    points: series.points, at: now, calendar: .current,
                    positiveOnly: metric.id == HKQuantityTypeIdentifier.restingHeartRate.rawValue
                )
            }
        }
        let (report, failed) = await recovery
        var dashboard = await Dashboard(recovery: report, history: history, activity: activity,
                                        failedHistory: failedHistory, failedRecovery: failed, readAt: now, stress: stress)
        if !Task.isCancelled, !pendingReadIDs.contains(HealthMetric.sleep.id),
           let window = SleepData(summaries: report.recentSleep).tonightWindow(through: now, at: now, calendar: .current,
                                                                              minimumNights: 1) {
            dashboard.tonightOngoing = await tonightOngoing(in: window, at: now)
        }
        return dashboard
    }

    private func recoveryReport(at now: Date) async -> (RecoveryReport, Set<String>) {
        let result = await sleepNights(at: now, count: RecoveryReport.historyDays + 1)
        guard !Task.isCancelled, case .value(let nights) = result,
              let start = nights.compactMap({ $0.segments.first?.start }).min(),
              let end = nights.compactMap({ $0.segments.last?.end }).max() else {
            return Dashboard.aggregateRecovery(sleep: result)
        }
        let interval = DateInterval(start: start, end: end)
        async let hrv = readings(.heartRateVariabilitySDNN, unit: .milliseconds, in: interval)
        async let pulse = readings(.heartRate, unit: .perMinute, in: interval)
        let resting: QueryResult<[TimedReading]>
        if Dashboard.canCompareNightResting(newestFirst: nights), canQuery(HKQuantityType(.restingHeartRate)) {
            resting = await readings(.restingHeartRate, unit: .perMinute, in: interval)
        } else {
            resting = .empty
        }
        let samples = await (hrv, pulse)
        guard !Task.isCancelled else { return (RecoveryReport(), []) }
        return Dashboard.aggregateRecovery(sleep: result, hrv: samples.0, heartRate: samples.1, restingHeartRate: resting)
    }

    func readings(
        _ identifier: HKQuantityTypeIdentifier, unit: MetricUnit, in interval: DateInterval
    ) async -> QueryResult<[TimedReading]> {
        await result {
            let type = HKQuantityType(identifier)
            let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: [])
            let records = try await samples(of: type, matching: predicate)
            var batch = NightSampleBatch(wrist: identifier == .appleSleepingWristTemperature)
            for case let sample as HKQuantitySample in records {
                try Task.checkCancellation()
                try batch.collect(id: sample.uuid, count: sample.count, point: TimedReading(
                    date: sample.startDate, value: try numericValue(sample.quantity, in: unit), endDate: sample.endDate
                ))
            }
            var points = batch.points
            if !batch.seriesIDs.isEmpty {
                let series = HKQuery.predicateForObjects(with: batch.seriesIDs)
                let query = HKQuantitySeriesSampleQueryDescriptor(
                    predicate: .quantitySample(type: type, predicate: series),
                    options: .orderByQuantitySampleStartDate
                )
                for try await entry in query.results(for: store) {
                    try Task.checkCancellation()
                    points.append(TimedReading(date: entry.dateInterval.start, value: try numericValue(entry.quantity, in: unit),
                                               endDate: entry.dateInterval.end))
                }
            }
            return points.isEmpty ? nil : points
        }
    }

    private func activityReadings(at now: Date) async -> ActivityReadings {
        guard !Task.isCancelled else { return ActivityReadings() }
        let calendar = Calendar.current
        let summary: QueryResult<ActivityReadings> = await result {
            guard canQuery(HKObjectType.activitySummaryType()) else { return nil }
            var components = calendar.dateComponents([.era, .year, .month, .day], from: now)
            components.calendar = calendar
            let predicate = HKQuery.predicateForActivitySummary(with: components)
            let query = HKActivitySummaryQueryDescriptor(predicate: predicate)
            let summaries = try await run(query)
            return summaries.first.map { ActivityReadings(summary: $0) }
        }
        var readings = summary.payload ?? ActivityReadings()
        readings.summaryFailed = summary.didFail
        if readings.hours == nil, !Task.isCancelled {
            let standHours: QueryResult<Double> = await result {
                let today = HKQuery.predicateForSamples(
                    withStart: calendar.startOfDay(for: now), end: now, options: .strictStartDate
                )
                let records = try await samples(of: HKCategoryType(.appleStandHour), matching: today)
                let hours = records.compactMap { sample -> (date: Date, stood: Bool)? in
                    guard let sample = sample as? HKCategorySample,
                          let category = HKCategoryValueAppleStandHour(rawValue: sample.value) else { return nil }
                    return (sample.startDate, category == .stood)
                }
                return ActivityReadings.stoodHours(hours, calendar: calendar)
            }
            readings.standFailed = standHours.didFail
            readings.hours = standHours.payload
            readings.standFromSamples = readings.hours != nil
        }
        return readings
    }
}
