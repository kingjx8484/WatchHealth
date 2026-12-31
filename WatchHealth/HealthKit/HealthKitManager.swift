import Foundation
import HealthKit

enum HealthAccess: Equatable, Sendable {
    case checking, unavailable, needsRequest, requested, failed
}

enum HealthReadBatches {
    static func split<Element>(_ items: [Element]) -> [[Element]] {
        let limit = 3
        return stride(from: 0, to: items.count, by: limit).map { start in
            Array(items[start..<min(start + limit, items.count)])
        }
    }
}

struct ReadAuthorization: Sendable {
    let access: HealthAccess
    let pending: Set<String>

    init(access: HealthAccess, pending: Set<String> = []) {
        self.access = access
        self.pending = pending
    }

    init(statuses: [String: HKAuthorizationRequestStatus]) {
        pending = Set(statuses.filter { $0.value == .shouldRequest }.keys)
        guard !statuses.isEmpty, statuses.values.allSatisfy({ $0 == .unnecessary || $0 == .shouldRequest }) else {
            access = .failed
            return
        }
        access = pending.count == statuses.count ? .needsRequest : .requested
    }

    func canQuery(_ identifier: String) -> Bool {
        access == .requested && !pending.contains(identifier)
    }

    static func checking(
        _ types: [HKObjectType],
        status: @escaping @Sendable (HKObjectType) async throws -> HKAuthorizationRequestStatus
    ) async -> ReadAuthorization {
        var statuses: [String: HKAuthorizationRequestStatus] = [:]
        for batch in HealthReadBatches.split(types) {
            guard !Task.isCancelled else { return ReadAuthorization(access: .failed) }
            await withTaskGroup(of: (String, HKAuthorizationRequestStatus).self) { group in
                for type in batch {
                    group.addTask {
                        let result = (try? await status(type)) ?? .unknown
                        return (type.identifier, result)
                    }
                }
                for await (identifier, result) in group { statuses[identifier] = result }
            }
        }
        guard !Task.isCancelled else { return ReadAuthorization(access: .failed) }
        return ReadAuthorization(statuses: statuses)
    }
}

struct HealthKitManager: Sendable {
    let store: HKHealthStore
    var readAuthorization = ReadAuthorization(access: .checking)
    var pendingReadIDs: Set<String> { readAuthorization.pending }

    func canQuery(_ type: HKObjectType) -> Bool { readAuthorization.canQuery(type.identifier) }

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

    static func requestTypes(for selected: Set<String>, status: ReadAuthorization) -> Set<HKObjectType> {
        guard status.access == .needsRequest || status.access == .requested else { return [] }
        let pending = selected.intersection(status.pending)
        return dashboardReadTypes.filter { pending.contains($0.identifier) }
    }

    func requestReadAccess(_ selected: Set<String>) async throws -> ReadAuthorization {
        let checked = await accessStatus()
        let types = Self.requestTypes(for: selected, status: checked)
        guard !types.isEmpty else { return checked }
        try Task.checkCancellation()
        try await store.requestAuthorization(toShare: [], read: types)
        try Task.checkCancellation()
        return await accessStatus()
    }

    func accessStatus() async -> ReadAuthorization {
        let readTypes = Self.dashboardReadTypes
        do {
            try Task.checkCancellation()
            let status = try await store.statusForAuthorizationRequest(toShare: [], read: readTypes)
            switch status {
            case .shouldRequest:
                return await ReadAuthorization.checking(Array(readTypes)) { [store] type in
                    try Task.checkCancellation()
                    return try await store.statusForAuthorizationRequest(toShare: [], read: [type])
                }
            case .unnecessary: return ReadAuthorization(access: .requested)
            default: return ReadAuthorization(access: .failed)
            }
        } catch {
            return ReadAuthorization(access: .failed)
        }
    }

    static func todayInterval(at now: Date, calendar: Calendar = .current) -> DateInterval {
        DateInterval(start: calendar.startOfDay(for: now), end: now)
    }

    func snapshot(for metric: HealthMetric, at now: Date) async -> MetricSnapshot {
        let today = Self.todayInterval(at: now)
        async let latest: QueryResult<MetricSample> = result {
            let records = try await recentSamples(for: metric, before: now, limit: 1)
            return records.first
        }
        async let summary: QueryResult<MetricValue> = result { try await dailySummary(for: metric, in: today) }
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
