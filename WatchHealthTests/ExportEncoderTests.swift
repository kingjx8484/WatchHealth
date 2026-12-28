import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class ExportEncoderTests: XCTestCase {
    func testStartupCleanupOnlyRemovesPreviousExportDirectory() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let old = root.appendingPathComponent("WatchHealth-Exports", isDirectory: true)
        try manager.createDirectory(at: old, withIntermediateDirectories: true)
        let other = root.appendingPathComponent("其他文件")
        try Data([1]).write(to: old.appendingPathComponent("测试.partial"))
        try Data([2]).write(to: other)
        XCTAssertEqual(ExportFile.cleanPreviousExports(in: root), old)
        XCTAssertFalse(manager.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: other), Data([2]))
    }

    func testRepeatedExportDirectoryAccessKeepsCurrentStagingFiles() throws {
        let first = try ExportFile.temporaryURL()
        defer { try? FileManager.default.removeItem(at: first) }
        try Data([3]).write(to: first)
        let second = try ExportFile.temporaryURL()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.deletingLastPathComponent(), second.deletingLastPathComponent())
        XCTAssertEqual(try Data(contentsOf: first), Data([3]))
    }

    func testExportPagesRemoveAllStagedFiles() throws {
        let before = Set((try? FileManager.default.contentsOfDirectory(at: ExportFile.directory,
                                                                        includingPropertiesForKeys: nil)) ?? [])
        var pages = ExportPages()
        defer { pages.removeFiles() }
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let first = SampleRecord(id: UUID(), startDate: date, endDate: date, value: .quantity(60), deviceName: "测试设备")
        let second = SampleRecord(id: UUID(), startDate: date, endDate: date.addingTimeInterval(1), value: .quantity(61), deviceName: "测试设备")
        try pages.append([first], deletions: [])
        try pages.append([second], deletions: [])
        let staged = Set((try FileManager.default.contentsOfDirectory(at: ExportFile.directory,
                                                                       includingPropertiesForKeys: nil))).subtracting(before)
        XCTAssertFalse(staged.isEmpty)
        pages.removeFiles()
        XCTAssertTrue(staged.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testAggregateLabelSurvivesPagingWithoutChangingExportFields() throws {
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let metric = try XCTUnwrap(HealthMetric.bodyMetrics.first)
        let single = SampleRecord(id: UUID(), startDate: date, endDate: date, value: .quantity(60), deviceName: "手表")
        let series = SampleRecord(id: UUID(), startDate: date, endDate: date.addingTimeInterval(5),
                                  value: .quantity(60), deviceName: "手表", seriesCount: 3)
        var pages = ExportPages()
        defer { pages.removeFiles() }
        try pages.append([series], deletions: [])
        try pages.append([single], deletions: [])
        var records: [SampleRecord] = []
        try pages.forEachPage { records.append(contentsOf: $0) }
        XCTAssertEqual(records.map(\.seriesCount), [3, nil])
        let samples = records.compactMap { $0.metricSample(for: metric, recording: nil) }
        XCTAssertEqual(samples.first?.sourceLabel, "聚合样本（3 次测量）\n来源：手表")
        XCTAssertEqual(samples.last?.sourceLabel, "来源：手表")
        let encoder = ExportEncoder(format: .json)
        var data = encoder.header
        data.append(try encoder.encode(records.map { $0.exportRow(for: metric) }, afterPrevious: false))
        data.append(encoder.footer)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(rows.count, 2)
        let first = try XCTUnwrap(rows.first)
        XCTAssertEqual(Set(first.keys), ["startDate", "endDate", "metric", "value", "unit", "deviceName"])
        XCTAssertEqual(first["deviceName"] as? String, "手表")
        XCTAssertEqual(first["value"] as? Double, 60)
    }

    private func row(device: String, value: ExportRow.Value = .number(98.5)) -> ExportRow {
        let record = SampleRecord(
            id: UUID(), startDate: Date(timeIntervalSince1970: 0), endDate: Date(timeIntervalSince1970: 1.25),
            value: .quantity(0.985), deviceName: device
        )
        return ExportRow(record: record, metric: "血氧", value: value, unit: "%")
    }

    func testCSVQuotesCommasDoubleQuotesAndLineBreaks() throws {
        let encoder = ExportEncoder(format: .csv)
        let sample = row(device: "Watch, \"A\"\r\n二代")
        let data = try encoder.encode([sample], afterPrevious: false)
        let expected = "\"\(sample.startDate)\",\"\(sample.endDate)\",\"血氧\",98.5,\"%\",\"Watch, \"\"A\"\"\r\n二代\"\r\n"
        XCTAssertEqual(String(decoding: data, as: UTF8.self), expected)
        XCTAssertEqual(String(decoding: encoder.header, as: UTF8.self), "startDate,endDate,metric,value,unit,deviceName\r\n")
        XCTAssertTrue(encoder.footer.isEmpty)
    }

    func testCSVGuardsTextFormulasButPreservesNegativeNumbers() throws {
        let encoder = ExportEncoder(format: .csv)
        let sample = row(device: "  =1+2", value: .number(-1.5))
        let data = try encoder.encode([sample], afterPrevious: true)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasSuffix(",-1.5,\"%\",\"'  =1+2\"\r\n"))
    }

    func testJSONPagesPreserveTypesAndUnicode() throws {
        let encoder = ExportEncoder(format: .json)
        let first = row(device: "手表, 甲")
        let second = row(device: "设备\n乙", value: .text("分期\"A\""))
        var data = encoder.header
        data.append(try encoder.encode([first], afterPrevious: false))
        data.append(try encoder.encode([], afterPrevious: true))
        data.append(try encoder.encode([second, first], afterPrevious: true))
        data.append(encoder.footer)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(rows.count, 3)
        let numeric = try XCTUnwrap(rows.first)
        XCTAssertEqual(Set(numeric.keys), ["startDate", "endDate", "metric", "value", "unit", "deviceName"])
        XCTAssertEqual(numeric["value"] as? Double, 98.5)
        XCTAssertEqual(numeric["metric"] as? String, "血氧")
        XCTAssertEqual(numeric["unit"] as? String, "%")
        XCTAssertEqual(numeric["deviceName"] as? String, "手表, 甲")
        let text = try XCTUnwrap(rows.dropFirst().first)
        XCTAssertEqual(text["value"] as? String, "分期\"A\"")
        XCTAssertEqual(text["deviceName"] as? String, "设备\n乙")
    }

    func testEmptyJSONAndNonFiniteNumber() throws {
        let encoder = ExportEncoder(format: .json)
        var data = encoder.header
        data.append(try encoder.encode([], afterPrevious: false))
        data.append(encoder.footer)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[]")
        let invalid = row(device: "测试", value: .number(.nan))
        XCTAssertThrowsError(try encoder.encode([invalid], afterPrevious: false))
    }

    func testRepeatedIdentifiersUseLastPageAndDeletionsWinAcrossAllPages() throws {
        let date = Date(timeIntervalSince1970: 0)
        func record(_ id: UUID, _ value: Double) -> SampleRecord {
            SampleRecord(id: id, startDate: date, endDate: date, value: .quantity(value), deviceName: "手表")
        }
        let duplicate = UUID()
        let removed = UUID()
        let unique = UUID()
        var pages = ExportPages()
        defer { pages.removeFiles() }
        try pages.append([record(duplicate, 1), record(removed, 2)], deletions: [])
        try pages.append([], deletions: [removed])
        try pages.append([record(unique, 3)], deletions: [])
        try pages.append([record(duplicate, 4), record(removed, 5)], deletions: [])
        var exported: [SampleRecord] = []
        try pages.forEachPage { exported.append(contentsOf: $0) }
        XCTAssertEqual(exported.map(\.id), [unique, duplicate])
        guard case .quantity(let value) = try XCTUnwrap(exported.last).value else { return XCTFail("应为数值采样") }
        XCTAssertEqual(value, 4)
    }

    func testLateDeletionsFilterEarlierPagesWithoutChangingEncodedRows() throws {
        let start = Date(timeIntervalSince1970: 0)
        let moment = Date(timeIntervalSince1970: 1.25)
        func sample(_ name: String) -> SampleRecord {
            SampleRecord(id: UUID(), startDate: start, endDate: moment, value: .quantity(0.985), deviceName: name)
        }
        let removed = sample("已删除")
        let kept = sample("手表, 甲")
        let last = sample("设备\n乙")
        var pages = ExportPages()
        defer { pages.removeFiles() }
        try pages.append([removed], deletions: [])
        try pages.append([kept], deletions: [])
        try pages.append([last], deletions: [])
        try pages.append([], deletions: [removed.id])

        var records: [SampleRecord] = []
        try pages.forEachPage { records.append(contentsOf: $0) }
        XCTAssertEqual(records.map(\.id), [kept.id, last.id])
        XCTAssertEqual(records.map(\.startDate), [start, start])
        XCTAssertEqual(records.map(\.endDate), [moment, moment])
        let encoder = ExportEncoder(format: .csv)
        let rows = records.map { ExportRow(record: $0, metric: "血氧", value: .number(98.5), unit: "%") }
        let data = try encoder.encode(rows, afterPrevious: false)
        XCTAssertEqual(data, try encoder.encode([row(device: kept.deviceName), row(device: last.deviceName)],
                                                afterPrevious: false))
    }
}
