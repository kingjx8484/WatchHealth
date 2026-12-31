import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class MetricCardTests: XCTestCase {
    func testEmptyMetricCardCopyIsCompactForEmptyFailureAndAuthorization() {
        XCTAssertEqual(MetricCardCopy.status(for: MetricSnapshot(latest: .empty, today: .empty), placeholder: "正在读取…"), "暂无记录")
        XCTAssertEqual(MetricCardCopy.status(for: MetricSnapshot(latest: .failed, today: .failed), placeholder: "正在读取…"), "读取失败 · 下拉重试")
        XCTAssertEqual(MetricCardCopy.status(for: nil, placeholder: "等待授权"), "等待授权")
        XCTAssertEqual(MetricCardCopy.status(for: nil, placeholder: "正在读取…"), "读取中")
        XCTAssertEqual(MetricCardCopy.status(for: nil, placeholder: "暂无可读记录"), "暂无记录")
    }

    func testTodayAggregateKeepsARealZeroWhenLatestSampleIsMissing() {
        let sample = MetricSample(id: UUID(), value: .quantity(0, .steps),
                                  endDate: Date(timeIntervalSinceReferenceDate: 0), sourceName: "合成测试设备")
        let snapshot = MetricSnapshot(latest: .empty, today: .value(sample.value))
        XCTAssertEqual(MetricCardCopy.status(for: snapshot, placeholder: "等待授权"), "今日汇总")
        XCTAssertEqual(MetricCardCopy.reading(for: snapshot)?.main, "0")
        XCTAssertEqual(MetricFormatter.value(sample.value).main, "0")

        let failedLatest = MetricSnapshot(latest: .failed, today: .value(sample.value))
        XCTAssertEqual(MetricCardCopy.status(for: failedLatest, placeholder: "等待授权"), "今日汇总")
    }

    func testWristTemperatureCardFormatUsesCelsiusAndOneDecimal() {
        let reading = MetricFormatter.value(.quantity(36.126, .celsius))
        XCTAssertEqual(reading.main, "36.1")
        XCTAssertEqual(reading.detail, "°C")
    }
}
