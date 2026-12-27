import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class MetricFormatterTests: XCTestCase {
    func testQuantityScalingAndPrecision() {
        let oxygen = MetricFormatter.value(.quantity(0.975, .percent))
        XCTAssertEqual(oxygen.main, "97.5")
        XCTAssertEqual(oxygen.detail, "%")
        XCTAssertEqual(MetricFormatter.value(.quantity(36.126, .celsius)).main, "36.13")
        XCTAssertEqual(MetricFormatter.value(.quantity(42.2, .steps)).main, "42")
        XCTAssertEqual(MetricFormatter.value(.quantity(65, .perMinute)).detail, "次/分")
    }

    func testDurationBoundaries() {
        XCTAssertEqual(MetricFormatter.duration(0), "0 分钟")
        XCTAssertEqual(MetricFormatter.duration(59.9), "不足 1 分钟")
        XCTAssertEqual(MetricFormatter.duration(60), "1 分钟")
        XCTAssertEqual(MetricFormatter.duration(3_599), "59 分钟")
        XCTAssertEqual(MetricFormatter.duration(3_600), "1 小时")
        XCTAssertEqual(MetricFormatter.duration(3_661), "1 小时 1 分")
    }

    func testInvalidDurationDoesNotTrap() {
        let invalid: [TimeInterval] = [-1, .nan, .infinity, .greatestFiniteMagnitude]
        for seconds in invalid {
            XCTAssertEqual(MetricFormatter.duration(seconds), "—")
        }
    }

    func testSleepAndECGLabels() {
        let sleep = MetricFormatter.value(.sleepStage(.asleepREM, duration: 120))
        XCTAssertEqual(sleep.main, "REM")
        XCTAssertEqual(sleep.detail, "2 分钟")
        XCTAssertEqual(MetricFormatter.value(.cachedECG(.sinusRhythm)).main, "窦性心律")
        XCTAssertEqual(MetricFormatter.ecgClassification(.inconclusivePoorReading), "记录质量不佳")
        XCTAssertEqual(MetricFormatter.summary(.empty, for: .ecg), "今日记录 —")
        XCTAssertEqual(MetricFormatter.summary(.failed, for: .ecg), "今日汇总失败")
    }
}
