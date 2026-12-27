import Foundation
import XCTest
@testable import WatchHealth

final class ExportEncoderTests: XCTestCase {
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
}
