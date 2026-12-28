import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class SampleProcessingTests: XCTestCase {
    private let midnight = Date(timeIntervalSince1970: 0)

    private func record(_ number: Double, at start: TimeInterval, duration: TimeInterval = 0, id: UUID = UUID()) -> SampleRecord {
        SampleRecord(
            id: id, startDate: midnight.addingTimeInterval(start), endDate: midnight.addingTimeInterval(start + duration),
            value: .quantity(number), deviceName: "测试设备"
        )
    }

    func testMergeReplacesDuplicatesAppliesDeletionsAndExpiresOldRows() throws {
        let expired = record(1, at: -1)
        let boundary = record(2, at: 0)
        let removed = record(3, at: 10)
        let previous = record(4, at: 20)
        let replacement = record(5, at: 20, id: previous.id)
        let additions = [replacement, removed, replacement]
        let merged = SampleProcessing.merge(
            [previous, expired, removed, boundary], additions: additions, deleted: [removed.id], since: midnight
        )
        XCTAssertEqual(merged.map(\.id), [previous.id, boundary.id])
        let newest = try XCTUnwrap(merged.first)
        guard case .quantity(let number) = newest.value else { return XCTFail("应为数值样本") }
        XCTAssertEqual(number, 5)
        let replay = SampleProcessing.merge(merged, additions: additions, deleted: [removed.id], since: midnight)
        XCTAssertEqual(replay.map(\.id), merged.map(\.id))
    }

    func testStatisticsDelegateSourceMergingAndAveragesToHealthKit() {
        XCTAssertEqual(HKQuantityType(.heartRate).aggregationStyle, .discreteTemporallyWeighted)
        XCTAssertEqual(HKQuantityType(.headphoneAudioExposure).aggregationStyle, .discreteEquivalentContinuousLevel)
        XCTAssertEqual(HKQuantityType(.environmentalAudioExposure).aggregationStyle, .discreteEquivalentContinuousLevel)
        for trend in [false, true] {
            let steps = QuantityStatistics(type: HKQuantityType(.stepCount), trend: trend)
            XCTAssertEqual(steps.options, .cumulativeSum)
            XCTAssertEqual(steps.dateOptions, .strictStartDate)
            let discrete: [HKQuantityTypeIdentifier] = [.headphoneAudioExposure, .environmentalAudioExposure, .walkingSpeed]
            for identifier in discrete {
                let plan = QuantityStatistics(type: HKQuantityType(identifier), trend: trend)
                XCTAssertEqual(plan.options, .discreteAverage)
                XCTAssertEqual(plan.dateOptions, .strictEndDate)
            }
            let pulse = QuantityStatistics(type: HKQuantityType(.heartRate), trend: trend)
            let expected: HKStatisticsOptions = trend ? [.discreteAverage, .discreteMin, .discreteMax] : .discreteAverage
            XCTAssertEqual(pulse.options, expected)
            XCTAssertFalse(pulse.options.contains(.separateBySource))
        }
    }

    func testRawRecordCutoffUsesEndEvenWhenSampleStraddlesMidnight() {
        let earlier = record(1, at: -20, duration: 19)
        let crossing = record(2, at: -10, duration: 10)
        let retained = SampleProcessing.merge([], additions: [earlier, crossing], deleted: [], since: midnight)
        XCTAssertEqual(retained.map(\.id), [crossing.id])
    }

    func testCacheAndExportKeepTheSameHalfOpenEndDateWindow() {
        let records = [record(1, at: -1), record(2, at: -30, duration: 30), record(3, at: 59),
                       record(4, at: 10, duration: 50), record(5, at: 61)]
        let end = midnight.addingTimeInterval(60)
        let change = CacheUpdate(existing: [], records: records, deleted: [], cutoff: midnight,
                                 now: end, previousCutoff: nil)
        let exported = SampleProcessing.merge([], additions: records, deleted: [], since: midnight, before: end)
        XCTAssertEqual(exported.map(\.id), [records[2].id, records[1].id])
        XCTAssertEqual(Set(change.additions.values.flatMap { $0 }.map(\.id)), Set(exported.map(\.id)))
        XCTAssertEqual(change.deferredEnd, end)
    }

    func testAllQuantityQueriesMergeSourcesAndUseTheTypeAggregationStyle() {
        for metric in HealthMetric.all {
            guard case .quantity(let type, _) = metric.source else { continue }
            for trend in [true, false] {
                let plan = QuantityStatistics(type: type, trend: trend)
                XCTAssertFalse(plan.options.contains(.separateBySource), metric.title)
                if type.aggregationStyle == .cumulative {
                    XCTAssertEqual(plan.options, .cumulativeSum, metric.title)
                    XCTAssertEqual(plan.dateOptions, .strictStartDate, metric.title)
                } else {
                    XCTAssertTrue(plan.options.contains(.discreteAverage), metric.title)
                    XCTAssertFalse(plan.options.contains(.cumulativeSum), metric.title)
                    XCTAssertEqual(plan.dateOptions, .strictEndDate, metric.title)
                }
            }
        }
    }

    func testRangeIncludesTodayAcrossDaylightSavingAndLeapDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 12, hour: 20)))
        XCTAssertEqual(SampleRange.week.start(at: now, calendar: calendar),
                       calendar.date(from: DateComponents(year: 2024, month: 3, day: 6)))
        XCTAssertEqual(SampleRange.month.start(at: now, calendar: calendar),
                       calendar.date(from: DateComponents(year: 2024, month: 2, day: 12)))
        XCTAssertNil(SampleRange.all.start(at: now, calendar: calendar))
    }

    func testCacheAndExportRangesDoNotInheritAMissingMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2018, month: 11, day: 4, hour: 18)))
        XCTAssertEqual(calendar.component(.hour, from: calendar.startOfDay(for: now)), 1)
        let cases: [(SampleRange, Int)] = [(.week, 29), (.month, 6)]
        for (range, day) in cases {
            let start = try XCTUnwrap(range.start(at: now, calendar: calendar))
            XCTAssertEqual(start, calendar.date(from: DateComponents(year: 2018, month: 10, day: day, hour: 0)))
        }
    }

    func testAnchorTracksPrunedBoundarySeparatelyFromQueryStart() throws {
        var west = Calendar(identifier: .gregorian)
        west.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var east = west
        east.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(west.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 8)))
        let yesterday = try XCTUnwrap(west.date(byAdding: .day, value: -1, to: now))
        let original = try XCTUnwrap(SampleRange.month.start(at: yesterday, calendar: west))
        let pruned = try XCTUnwrap(SampleRange.month.start(at: now, calendar: west))
        let earlier = try XCTUnwrap(SampleRange.month.start(at: now, calendar: east))
        let first = CacheWindow(cutoff: original, now: yesterday)
        XCTAssertTrue(first.canResume(cutoff: pruned, now: now))
        let advanced = CacheWindow(cutoff: pruned, now: now, previous: first)
        XCTAssertEqual(advanced.queryStart, original)
        XCTAssertEqual(advanced.retainedSince, pruned)
        XCTAssertEqual(advanced.lastRebuild, yesterday)
        XCTAssertGreaterThan(earlier, original)
        XCTAssertLessThan(earlier, pruned)
        XCTAssertFalse(advanced.canResume(cutoff: earlier, now: now))
    }

    func testAnchorRebuildDeadlineSurvivesSerializationAndIncrementalSync() throws {
        let first = CacheWindow(cutoff: midnight, now: midnight)
        let next = CacheWindow(cutoff: midnight.addingTimeInterval(86_400),
                               now: midnight.addingTimeInterval(86_400), previous: first)
        let data = try JSONEncoder().encode(next)
        let decoded = try JSONDecoder().decode(CacheWindow.self, from: data)
        let deadline = midnight.addingTimeInterval(7 * 86_400)
        XCTAssertTrue(decoded.canResume(cutoff: decoded.retainedSince, now: deadline.addingTimeInterval(-1)))
        XCTAssertFalse(decoded.canResume(cutoff: decoded.retainedSince, now: deadline))
        XCTAssertFalse(decoded.canResume(cutoff: decoded.retainedSince, now: midnight.addingTimeInterval(-1)))
    }

    func testCacheRoundTripPreservesSampleIdentityAndValue() throws {
        let original = record(0.98, at: 10, duration: 15)
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SampleRecord.self, from: encoded)
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.endDate, original.endDate)
        XCTAssertEqual(decoded.deviceName, original.deviceName)
        guard case .quantity(let number) = decoded.value else { return XCTFail("应保留数值类型") }
        XCTAssertEqual(number, 0.98)
    }

    func testDiskSyncPreservesUntouchedShardsAndRebuildsAfterIdleClockRollback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let metric = try XCTUnwrap(HealthMetric.bodyMetrics.first { $0.id == HKQuantityTypeIdentifier.heartRate.rawValue })
        let cache = SampleCache(directory: root)
        let folder = root.appendingPathComponent(metric.id)
        func shards() throws -> Set<String> {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            return Set(names.filter { UUID(uuidString: $0) != nil })
        }
        let now = midnight.addingTimeInterval(90_000)
        let initial = [record(65, at: 10), record(75, at: 87_000)]
        _ = try await cache.synchronize(metric, cutoff: midnight, now: now) { _, anchor in
            if let anchor {
                XCTAssertEqual(anchor, HKQueryAnchor(fromValue: 1))
                return SampleChanges(additions: [], deleted: [], anchor: anchor, received: 0)
            }
            return SampleChanges(additions: initial, deleted: [], anchor: HKQueryAnchor(fromValue: 1), received: 2)
        }
        let before = try shards()
        XCTAssertEqual(before.count, 2)
        let addition = record(80, at: 89_000)
        _ = try await cache.synchronize(metric, cutoff: midnight, now: now.addingTimeInterval(10)) { _, anchor in
            if anchor == HKQueryAnchor(fromValue: 2) {
                return SampleChanges(additions: [], deleted: [], anchor: HKQueryAnchor(fromValue: 2), received: 0)
            }
            XCTAssertEqual(anchor, HKQueryAnchor(fromValue: 1))
            return SampleChanges(additions: [addition], deleted: [], anchor: HKQueryAnchor(fromValue: 2), received: 1)
        }
        let after = try shards()
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(before.intersection(after).count, 1)
        let unchanged = try await cache.synchronize(metric, cutoff: midnight, now: now.addingTimeInterval(30)) { _, anchor in
            SampleChanges(additions: [], deleted: [], anchor: try XCTUnwrap(anchor), received: 0)
        }
        XCTAssertFalse(unchanged)
        XCTAssertEqual(try shards(), after)
        let reopened = SampleCache(directory: root)
        let rebuilt = try await reopened.synchronize(metric, cutoff: midnight, now: now.addingTimeInterval(20)) { _, anchor in
            XCTAssertNil(anchor)
            return SampleChanges(additions: [], deleted: [], anchor: HKQueryAnchor(fromValue: 3), received: 0)
        }
        XCTAssertTrue(rebuilt)
        XCTAssertTrue(try shards().isEmpty)
    }

    func testCancelledAnchorReadCannotCommitAnIndex() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = SampleCache(directory: root)
        let cutoff = midnight
        let job = Task {
            try await cache.synchronize(.sleep, cutoff: cutoff, now: cutoff.addingTimeInterval(60)) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return SampleChanges(additions: [], deleted: [], anchor: HKQueryAnchor(fromValue: 1), received: 0)
            }
        }
        do {
            _ = try await job.value
            XCTFail("取消的查询不能提交新锚点")
        } catch is CancellationError {}
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(HealthMetric.sleep.id).path)
        XCTAssertTrue(files.isEmpty)
    }

    func testHighFrequencyAdditionTouchesOnlyItsBucketAndAdvancingCutoffPrunesEdges() {
        let first = CacheUpdate.bucket(midnight)
        let existing = Set(first..<(first + 30))
        let pulse = record(75, at: 29 * 86_400 + 30)
        let now = pulse.endDate.addingTimeInterval(1)
        let update = CacheUpdate(existing: existing, records: [pulse], deleted: [], cutoff: midnight, now: now, previousCutoff: midnight)
        XCTAssertEqual(update.affected, [first + 29])
        XCTAssertTrue(update.expired.isEmpty)
        let later = midnight.addingTimeInterval(86_415)
        let pruned = CacheUpdate(existing: existing, records: [record(66, at: 86_414)], deleted: [],
                                 cutoff: later, now: now, previousCutoff: midnight)
        XCTAssertEqual(pruned.expired, [first])
        XCTAssertEqual(pruned.affected, [first + 1])
        XCTAssertTrue(pruned.additions.isEmpty)
    }

    func testDeletionChecksAllRetainedBucketsAndRejectsMatchingAdditions() {
        let sample = record(60, at: 30)
        let first = CacheUpdate.bucket(midnight)
        let update = CacheUpdate(existing: [first - 1, first, first + 1], records: [sample], deleted: [sample.id],
                                 cutoff: midnight, now: midnight.addingTimeInterval(60), previousCutoff: midnight)
        XCTAssertEqual(update.affected, [first, first + 1])
        XCTAssertEqual(update.expired, [first - 1])
        XCTAssertTrue(update.additions.isEmpty)
        XCTAssertEqual(CacheUpdate.bucket(Date(timeIntervalSinceReferenceDate: -1)), -1)
    }

    func testFutureSamplesWaitForExclusiveEndAndForceRequeryWhenDue() {
        let now = midnight.addingTimeInterval(60)
        let records = [record(1, at: 59), record(2, at: 60), record(3, at: 61)]
        let change = CacheUpdate(existing: [], records: records, deleted: [], cutoff: midnight, now: now, previousCutoff: nil)
        XCTAssertEqual(change.additions.values.flatMap { $0 }.map(\.id), [records[0].id])
        XCTAssertEqual(change.deferredEnd, now)
        let window = CacheWindow(cutoff: midnight, now: now, deferredEnd: change.deferredEnd)
        XCTAssertTrue(window.canResume(cutoff: midnight, now: now))
        XCTAssertFalse(window.canResume(cutoff: midnight, now: now.addingTimeInterval(1)))
        let earlier = CacheWindow(cutoff: midnight, now: midnight)
        let latest = CacheWindow(cutoff: midnight, now: now, previous: earlier)
        XCTAssertFalse(latest.canResume(cutoff: midnight, now: midnight.addingTimeInterval(40)))
    }
}
