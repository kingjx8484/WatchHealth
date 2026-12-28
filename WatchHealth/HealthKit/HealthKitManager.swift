import Foundation
import HealthKit

enum HealthAccess: Equatable {
    case checking, unavailable, needsRequest, requested, failed
}

struct HealthKitManager: Sendable {
    let store: HKHealthStore
    static let dashboardReadTypes: Set<HKObjectType> = {
        var types = Set(HealthMetric.all.map { $0.sampleType as HKObjectType })
        types.insert(HKObjectType.activitySummaryType())
        types.insert(HKCategoryType(.appleStandHour))
        return types
    }()

    init?() {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        store = HKHealthStore()
    }

    func accessStatus(requestAccess: Bool = false) async -> HealthAccess {
        let readTypes = Self.dashboardReadTypes
        do {
            try Task.checkCancellation()
            if requestAccess {
                try await store.requestAuthorization(toShare: [], read: readTypes)
                try Task.checkCancellation()
            }
            let status = try await store.statusForAuthorizationRequest(toShare: [], read: readTypes)
            switch status {
            case .shouldRequest: return .needsRequest
            case .unnecessary: return .requested
            case .unknown: return .failed
            @unknown default: return .failed
            }
        } catch {
            return .failed
        }
    }

    func snapshot(for metric: HealthMetric, at now: Date) async -> MetricSnapshot {
        let today = DateInterval(start: Calendar.current.startOfDay(for: now), end: now)
        async let latest = result { try await recentSamples(for: metric, before: now, limit: 1).first }
        async let summary = result { try await dailySummary(for: metric, in: today) }
        return await MetricSnapshot(latest: latest, today: summary)
    }

    func rawSamples(for metric: HealthMetric) async -> QueryResult<[MetricSample]> {
        await result {
            let records = try await recentSamples(for: metric, before: Date(), limit: 50)
            return records.isEmpty ? nil : records
        }
    }

    func result<Value: Sendable>(
        _ query: @Sendable () async throws -> Value?
    ) async -> QueryResult<Value> {
        do {
            try Task.checkCancellation()
            guard let value = try await query() else { return .empty }
            try Task.checkCancellation()
            return .value(value)
        } catch let error as HKError where error.code == .errorNoData {
            return .empty
        } catch {
            return .failed
        }
    }
}
