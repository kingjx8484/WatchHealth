import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class CachePagingTests: XCTestCase {
    private let cutoff = Date(timeIntervalSinceReferenceDate: 0)
    private var now: Date { cutoff.addingTimeInterval(86_500) }

    private func record(at seconds: TimeInterval) -> SampleRecord {
        let date = cutoff.addingTimeInterval(seconds)
        return SampleRecord(id: UUID(), startDate: date, endDate: date, value: .quantity(1), deviceName: "测试设备")
    }

    func testForegroundNeverWaitsForShardsAndMaintenanceDoesNotRepeatLiveReads() {
        XCTAssertTrue(SyncPass.foreground.readsSnapshot(visible: true))
        XCTAssertFalse(SyncPass.foreground.waitsForCache)
        XCTAssertFalse(SyncPass.maintenance.readsSnapshot(visible: true))
        XCTAssertTrue(SyncPass.maintenance.waitsForCache)
        XCTAssertTrue(SyncPass.observer.readsSnapshot(visible: true))
        XCTAssertFalse(SyncPass.observer.readsSnapshot(visible: false))
        XCTAssertTrue(SyncPass.observer.waitsForCache)
    }

    func testForegroundMaintenanceRequiresLiveSnapshotButObserverCanSyncWhileSuspended() {
        let empty = MetricSnapshot(latest: .empty, today: .empty)
        let failed = MetricSnapshot(latest: .failed, today: .failed)
        XCTAssertNil(CacheAction(permitted: true, observed: false, snapshot: nil))
        XCTAssertEqual(CacheAction(permitted: true, observed: true, snapshot: nil), .synchronize)
        for observed in [true, false] {
            XCTAssertNil(CacheAction(permitted: false, observed: observed, snapshot: failed))
            XCTAssertEqual(CacheAction(permitted: true, observed: observed, snapshot: empty), .discard)
            XCTAssertEqual(CacheAction(permitted: true, observed: observed, snapshot: failed), .synchronize)
        }
    }

    func testRawPageCountDrivesPagingEvenWhenConversionDropsEveryRecord() throws {
        XCTAssertEqual(SampleChanges.pageLimit, 2_000)
        let cursor = HKQueryAnchor(fromValue: 1)
        let empty = SampleChanges(additions: [], deleted: [], anchor: cursor, received: 0)
        XCTAssertFalse(try empty.hasNextPage(after: cursor))
        for count in [1, SampleChanges.pageLimit] {
            let filtered = SampleChanges(additions: [], deleted: [], anchor: cursor, received: count)
            XCTAssertTrue(try filtered.hasNextPage(after: nil))
            XCTAssertThrowsError(try filtered.hasNextPage(after: cursor))
        }
    }

    func testPagesMergeSameBucketAndLateDeletionRemovesEarlierRecord() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = SampleCache(directory: root)
        let first = record(at: 1)
        let second = record(at: 2)
        let third = record(at: 86_401)
        let start = cutoff
        let changed = try await cache.synchronize(.sleep, cutoff: cutoff, now: now) { date, anchor in
            XCTAssertEqual(date, start)
            if anchor == nil {
                return SampleChanges(additions: [first, third], deleted: [], anchor: HKQueryAnchor(fromValue: 1), received: 2)
            }
            if anchor == HKQueryAnchor(fromValue: 1) {
                return SampleChanges(additions: [second], deleted: [], anchor: HKQueryAnchor(fromValue: 2), received: 1)
            }
            if anchor == HKQueryAnchor(fromValue: 2) {
                return SampleChanges(additions: [], deleted: [first.id], anchor: HKQueryAnchor(fromValue: 3), received: 1)
            }
            XCTAssertEqual(anchor, HKQueryAnchor(fromValue: 3))
            return SampleChanges(additions: [], deleted: [], anchor: HKQueryAnchor(fromValue: 4), received: 0)
        }
        XCTAssertTrue(changed)
        let folder = root.appendingPathComponent(HealthMetric.sleep.id)
        let shards = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { UUID(uuidString: $0.lastPathComponent) != nil }
        XCTAssertEqual(shards.count, 2)
        let records = try shards.flatMap { try JSONDecoder().decode([SampleRecord].self, from: Data(contentsOf: $0)) }
        XCTAssertEqual(Set(records.map(\.id)), [second.id, third.id])
        let unchanged = try await cache.synchronize(.sleep, cutoff: cutoff, now: now) { _, anchor in
            XCTAssertEqual(anchor, HKQueryAnchor(fromValue: 4))
            return SampleChanges(additions: [], deleted: [], anchor: try XCTUnwrap(anchor), received: 0)
        }
        XCTAssertFalse(unchanged)
    }

    func testStalledLaterPageKeepsCommittedIndexAndRemovesStagedShards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = SampleCache(directory: root)
        let initial = try await cache.synchronize(.sleep, cutoff: cutoff, now: now) { _, _ in
            SampleChanges(additions: [], deleted: [], anchor: HKQueryAnchor(fromValue: 1), received: 0)
        }
        XCTAssertTrue(initial)
        let folder = root.appendingPathComponent(HealthMetric.sleep.id)
        let index = folder.appendingPathComponent("index.json")
        let previous = try Data(contentsOf: index)
        let addition = record(at: 30)
        do {
            _ = try await cache.synchronize(.sleep, cutoff: cutoff, now: now) { _, _ in
                SampleChanges(additions: [addition], deleted: [], anchor: HKQueryAnchor(fromValue: 2), received: 1)
            }
            XCTFail("非空页面的锚点未前进时应中止同步")
        } catch SampleChanges.PagingError.stalled {}
        XCTAssertEqual(try Data(contentsOf: index), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["index.json"])
    }

    func testAdvancingCutoffSignalsChangeEvenWithEmptyPage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = SampleCache(directory: root)
        let start = cutoff
        _ = try await cache.synchronize(.sleep, cutoff: start, now: now) { _, _ in
            SampleChanges(additions: [], deleted: [], anchor: HKQueryAnchor(fromValue: 1), received: 0)
        }
        let advanced = try await cache.synchronize(.sleep, cutoff: start.addingTimeInterval(1), now: now) { date, anchor in
            XCTAssertEqual(date, start)
            return SampleChanges(additions: [], deleted: [], anchor: try XCTUnwrap(anchor), received: 0)
        }
        XCTAssertTrue(advanced)
    }
}
