import Foundation
import HealthKit

enum HealthAccess: Equatable {
    case checking, unavailable, needsRequest, requested, failed
}

struct HealthKitManager: Sendable {
    let store: HKHealthStore
    private let readTypes: Set<HKObjectType>

    init?() {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        store = HKHealthStore()
        readTypes = Set(HealthMetric.all.map { $0.sampleType as HKObjectType })
    }

    func accessStatus(requestAccess: Bool = false) async -> HealthAccess {
        do {
            if requestAccess {
                try await store.requestAuthorization(toShare: [], read: readTypes)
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

    func snapshot(for metric: HealthMetric, at now: Date, cached: MetricSnapshot? = nil) async -> MetricSnapshot {
        let today = DateInterval(start: Calendar.current.startOfDay(for: now), end: now)
        if let cached {
            if case .empty = cached.latest {
                let latest = await result { try await recentSamples(for: metric, before: now, limit: 1).first }
                return MetricSnapshot(latest: latest, today: cached.today)
            }
            guard case .quantity = metric.source else { return cached }
            let summary = await result { try await dailySummary(for: metric, in: today) }
            if case .failed = summary { return cached }
            return MetricSnapshot(latest: cached.latest, today: summary)
        }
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
        _ query: () async throws -> Value?
    ) async -> QueryResult<Value> {
        do {
            guard let value = try await query() else { return .empty }
            return .value(value)
        } catch let error as HKError where error.code == .errorNoData {
            return .empty
        } catch {
            return .failed
        }
    }
}
