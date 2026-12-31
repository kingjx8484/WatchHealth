import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class ExportVerificationTests: XCTestCase {
    private func sample(endingAt end: Date) -> SampleRecord {
        SampleRecord(id: UUID(), startDate: end.addingTimeInterval(-60), endDate: end,
                     value: .sleep(HKCategoryValueSleepAnalysis.asleepCore.rawValue), deviceName: "合成设备")
    }

    @MainActor
    func testSparseMonthExportsAndSharesOnlyRetainedHistoricalSample() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = Date(timeIntervalSince1970: 29 * 86400 + 3600)
        let start = Date(timeIntervalSince1970: 0)
        let kept = sample(endingAt: start)
        let removed = sample(endingAt: start.addingTimeInterval(50))
        let input = [sample(endingAt: start.addingTimeInterval(-1)), kept, removed, sample(endingAt: now)]
        let file = try await ExportFile.generate(metrics: [.sleep, .ecg], range: .month, format: .json,
                                                 at: now, calendar: calendar) { metric, lower, upper, cursor in
            XCTAssertEqual(lower, start)
            XCTAssertEqual(upper, now)
            if metric.id == HealthMetric.sleep.id {
                if cursor == nil {
                    return SampleChanges(additions: input, deleted: [], anchor: HKQueryAnchor(fromValue: 1), received: 4)
                }
                if cursor == HKQueryAnchor(fromValue: 1) {
                    return SampleChanges(additions: [], deleted: [removed.id], anchor: HKQueryAnchor(fromValue: 2), received: 1)
                }
            }
            return SampleChanges(additions: [], deleted: [], anchor: HKQueryAnchor(fromValue: 2), received: 0)
        }
        defer { file.remove() }
        XCTAssertEqual(file.count, 1)
        XCTAssertEqual(file.sampleIDs, [HealthMetric.sleep.id: [kept.id]])
        let data = try Data(contentsOf: file.url)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["endDate"] as? String, kept.exportRow(for: .sleep).endDate)
        let session = ExportSession()
        session.prepare(file)
        let status = ReadAuthorization(access: .requested, pending: [HealthMetric.ecg.id])
        let readable = await file.canShare(status: status) { metric, identifier in
            XCTAssertEqual(metric.id, HealthMetric.sleep.id)
            XCTAssertEqual(identifier, [kept.id])
            return [kept.id]
        }
        XCTAssertTrue(readable)
        if readable { session.beginSharing(id: file.id) }
        XCTAssertEqual(session.sharing?.id, file.id)
        session.finishSharing()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
    }

    @MainActor
    func testFileRemovedBetweenVerificationAndSheetPresentationIsDiscarded() async throws {
        let url = try ExportFile.temporaryURL()
        let file = ExportFile(url: url, count: 1, aggregateCount: 0, sampleIDs: [HealthMetric.sleep.id: [UUID()]])
        defer { file.remove() }
        try Data("[]".utf8).write(to: url)
        let session = ExportSession()
        session.prepare(file)
        let verified = await file.canShare(status: ReadAuthorization(access: .requested)) { _, identifier in identifier }
        XCTAssertTrue(verified)
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(session.beginSharing(id: file.id))
        XCTAssertNil(session.prepared)
        XCTAssertNil(session.sharing)
        XCTAssertNil(session.cleanup)
    }

    func testShareRejectsUnrelatedSamplePermissionLossQueryFailureAndMissingFile() async throws {
        let url = try ExportFile.temporaryURL()
        let file = ExportFile(url: url, count: 2, aggregateCount: 0,
                              sampleIDs: [HealthMetric.sleep.id: [UUID()], HealthMetric.ecg.id: [UUID()]])
        defer { file.remove() }
        try Data("[]".utf8).write(to: url)
        let requested = ReadAuthorization(access: .requested)
        let unrelated = await file.canShare(status: requested) { _, _ in [UUID()] }
        XCTAssertFalse(unrelated)
        let revoked = await file.canShare(status: requested) { metric, identifier in
            metric.id == HealthMetric.ecg.id ? [] : identifier
        }
        XCTAssertFalse(revoked)
        let failed = await file.canShare(status: requested) { _, _ in throw ExportError.empty }
        XCTAssertFalse(failed)
        let pending = ReadAuthorization(access: .requested, pending: [HealthMetric.sleep.id])
        let blocked = await file.canShare(status: pending) { _, identifier in identifier }
        XCTAssertFalse(blocked)
        let expired = await file.canShare(status: requested) { _, identifier in
            file.remove()
            return identifier
        }
        XCTAssertFalse(expired)
        let gone = await file.canShare(status: requested) { _, _ in XCTFail("文件已删除，不应查询"); return [] }
        XCTAssertFalse(gone)
    }

    func testShareChecksEveryRetainedRecordAcrossPages() async throws {
        let now = Date(timeIntervalSince1970: 86400)
        let records = (1...5).map { sample(endingAt: now.addingTimeInterval(-Double($0))) }
        let file = try await ExportFile.generate(metrics: [.sleep], range: .all, format: .csv, at: now) { _, _, _, cursor in
            if cursor == nil {
                return SampleChanges(additions: records, deleted: [], anchor: HKQueryAnchor(fromValue: 1), received: 5)
            }
            if cursor == HKQueryAnchor(fromValue: 1) {
                return SampleChanges(additions: [records[2], records[3]], deleted: [records[4].id],
                                     anchor: HKQueryAnchor(fromValue: 2), received: 3)
            }
            return SampleChanges(additions: [], deleted: [], anchor: HKQueryAnchor(fromValue: 2), received: 0)
        }
        defer { file.remove() }
        let expected = records.prefix(4).map(\.id)
        XCTAssertEqual(file.count, 4)
        XCTAssertEqual(file.sampleIDs[HealthMetric.sleep.id], expected)
        let status = ReadAuthorization(access: .requested)
        for missing in expected {
            let allowed = await file.canShare(status: status) { _, identifiers in identifiers.subtracting([missing]) }
            XCTAssertFalse(allowed)
        }
        let allowed = await file.canShare(status: status) { _, identifiers in
            XCTAssertEqual(identifiers, Set(expected))
            return identifiers
        }
        XCTAssertTrue(allowed)
    }

    func testVerificationRejectsMissingLastBatchAndStopsOnCancellation() async throws {
        let url = try ExportFile.temporaryURL()
        let identifiers = (0...ExportFile.verificationBatchSize).map { _ in UUID() }
        let file = ExportFile(url: url, count: identifiers.count, aggregateCount: 0,
                              sampleIDs: [HealthMetric.sleep.id: identifiers])
        defer { file.remove() }
        try Data("[]".utf8).write(to: url)
        let status = ReadAuthorization(access: .requested)
        let missing = await file.canShare(status: status) { _, batch in
            XCTAssertLessThanOrEqual(batch.count, ExportFile.verificationBatchSize)
            return batch.count == 1 ? [] : batch
        }
        XCTAssertFalse(missing)
        let task = Task {
            await file.canShare(status: status) { _, batch in
                XCTAssertEqual(batch.count, ExportFile.verificationBatchSize)
                withUnsafeCurrentTask { $0?.cancel() }
                return batch
            }
        }
        let allowed = await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertFalse(allowed)
    }

    func testShareRejectsEqualCountSubstitutionsAcrossBatchesAndMetrics() async throws {
        let url = try ExportFile.temporaryURL()
        let limit = ExportFile.verificationBatchSize
        let sleep = (0...(2 * limit)).map { _ in UUID() }
        let ecg = [UUID(), UUID()]
        let file = ExportFile(url: url, count: sleep.count + ecg.count, aggregateCount: 0,
                              sampleIDs: [HealthMetric.sleep.id: sleep, HealthMetric.ecg.id: ecg])
        defer { file.remove() }
        try Data("[]".utf8).write(to: url)
        let status = ReadAuthorization(access: .requested)
        let valid = await file.canShare(status: status) { metric, batch in
            XCTAssertFalse(batch.isEmpty)
            XCTAssertLessThanOrEqual(batch.count, 200)
            if metric.id == HealthMetric.sleep.id {
                XCTAssertTrue(batch.isSubset(of: Set(sleep)))
            } else {
                XCTAssertEqual(metric.id, HealthMetric.ecg.id)
                XCTAssertEqual(batch, Set(ecg))
            }
            return batch
        }
        XCTAssertTrue(valid)
        for missing in [sleep[limit - 1], sleep[limit], sleep[2 * limit], ecg[1]] {
            let allowed = await file.canShare(status: status) { _, batch in
                guard batch.contains(missing) else { return batch }
                let substituted = batch.subtracting([missing]).union([UUID()])
                XCTAssertEqual(substituted.count, batch.count)
                return substituted
            }
            XCTAssertFalse(allowed)
        }
    }

    func testVerificationStopsBeforeLookupForUntrackedRowsAndBetweenBatchesForRemovedFile() async throws {
        let url = try ExportFile.temporaryURL()
        let identifiers = (0...ExportFile.verificationBatchSize).map { _ in UUID() }
        let index = [HealthMetric.sleep.id: identifiers]
        let file = ExportFile(url: url, count: identifiers.count, aggregateCount: 0, sampleIDs: index)
        defer { file.remove() }
        try Data("[]".utf8).write(to: url)
        let status = ReadAuthorization(access: .requested)
        let incomplete = ExportFile(url: url, count: identifiers.count + 1, aggregateCount: 0, sampleIDs: index)
        let unchecked = await incomplete.canShare(status: status) { _, batch in
            XCTFail("存在未登记的导出行，不应开始复核")
            return batch
        }
        XCTAssertFalse(unchecked)
        let removed = await file.canShare(status: status) { _, batch in
            XCTAssertEqual(batch, Set(identifiers.dropLast()))
            file.remove()
            return batch
        }
        XCTAssertFalse(removed)
        XCTAssertFalse(file.isReadable)
    }

    func testCancellationDuringPagingNeverReturnsShareableFile() async throws {
        let now = Date(timeIntervalSince1970: 86400)
        let record = sample(endingAt: now.addingTimeInterval(-1))
        let task = Task {
            try await ExportFile.generate(metrics: [.sleep], range: .all, format: .csv, at: now) { _, start, _, cursor in
                XCTAssertNil(start)
                if cursor != nil { withUnsafeCurrentTask { $0?.cancel() } }
                return SampleChanges(additions: [record], deleted: [], anchor: HKQueryAnchor(fromValue: 1), received: 1)
            }
        }
        do {
            let file = try await task.value
            file.remove()
            XCTFail("取消后不应返回文件")
        } catch is CancellationError {
            XCTAssertTrue(task.isCancelled)
        }
    }
}
