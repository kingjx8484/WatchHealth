import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class MetricFormatterTests: XCTestCase {
    func testScoreLabelsDistinguishUnratedFromARealZeroForBothPhoneHeaders() {
        for title in ["恢复分", "睡眠参考分"] {
            XCTAssertEqual(MetricFormatter.scoreLabel(title, score: nil), "\(title)，暂未评分")
            XCTAssertEqual(MetricFormatter.scoreLabel(title, score: 0), "\(title)，0 分")
            XCTAssertEqual(MetricFormatter.scoreLabel(title, score: 100), "\(title)，100 分")
        }
    }

    func testHabitReadingSpeaksMissingValuesWithoutUnitsAndKeepsGoalPrecision() {
        let missing = MetricFormatter.habitReading(GoalProgress(nil, goal: 30), unit: "分")
        XCTAssertEqual(missing.value, "—")
        XCTAssertEqual(missing.spoken, "暂无记录")
        let zero = MetricFormatter.habitReading(GoalProgress(0, goal: 30), unit: "分")
        XCTAssertEqual(zero.value, "0")
        XCTAssertEqual(zero.spoken, "0分")
        let short = MetricFormatter.habitReading(GoalProgress(6.99, goal: 7), unit: "小时")
        XCTAssertEqual(short.value, "不足7")
        XCTAssertEqual(short.spoken, "不足7小时")
    }

    func testUnsafePrecisionScalingAndSignedZero() {
        XCTAssertEqual(MetricFormatter.number(3.3, digits: -1), "3")
        XCTAssertEqual(MetricFormatter.number(3.5, digits: .max), "3.5")
        XCTAssertEqual(MetricFormatter.value(.quantity(.greatestFiniteMagnitude, .percent)).main, "—")
        XCTAssertEqual(MetricFormatter.change(-0.02, unit: "%"), "较基线 0%")
        XCTAssertEqual(MetricFormatter.change(0.02, unit: "%"), "较基线 0%")
    }

    func testRoundingNeverShowsAnUnfinishedGoalAsCompleted() {
        XCTAssertEqual(MetricFormatter.progressValue(GoalProgress(29.9, goal: 30)), "不足30")
        XCTAssertEqual(MetricFormatter.progressValue(GoalProgress(6.99, goal: 7), digits: 1), "不足7")
        XCTAssertEqual(MetricFormatter.progressValue(GoalProgress(7, goal: 7), digits: 1), "7")
        XCTAssertEqual(MetricFormatter.progressValue(GoalProgress(nil, goal: 7)), "—")
    }

    func testDashboardChangesAndMissingValues() {
        XCTAssertEqual(MetricFormatter.number(nil), "—")
        XCTAssertEqual(MetricFormatter.number(.infinity), "—")
        XCTAssertEqual(MetricFormatter.change(nil, unit: "%"), "基线 —")
        XCTAssertEqual(MetricFormatter.change(12.5, unit: "%"), "较基线 +12.5%")
        XCTAssertEqual(MetricFormatter.change(0, unit: "次/分"), "较基线 0次/分")
    }

    func testQuantityScalingAndPrecision() {
        let oxygen = MetricFormatter.value(.quantity(0.975, .percent))
        XCTAssertEqual(oxygen.main, "97.5")
        XCTAssertEqual(oxygen.detail, "%")
        XCTAssertEqual(MetricFormatter.value(.quantity(36.126, .celsius)).main, "36.13")
        XCTAssertEqual(MetricFormatter.value(.quantity(42.2, .steps)).main, "42")
        XCTAssertEqual(MetricFormatter.value(.quantity(65, .perMinute)).detail, "次/分")
    }

    func testChineseDisplayUnitsPreserveOriginalExportUnits() throws {
        let cases: [(HKQuantityTypeIdentifier, String, String)] = [
            (.appleSleepingWristTemperature, "摄氏度", "°C"),
            (.vo2Max, "毫升/千克/分", "mL/kg/min"),
            (.environmentalAudioExposure, "A 计权分贝", "dB(A)")
        ]
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let record = SampleRecord(id: UUID(), startDate: date, endDate: date, value: .quantity(36), deviceName: "手表")
        for (identifier, display, exported) in cases {
            let metric = try XCTUnwrap(HealthMetric.all.first { $0.id == identifier.rawValue })
            let sample = try XCTUnwrap(record.metricSample(for: metric, recording: nil))
            XCTAssertEqual(MetricFormatter.value(sample.value).detail, display)
            XCTAssertEqual(record.exportRow(for: metric).unit, exported)
        }
    }

    func testClockUsesLocal24HourTimeAndDurationDoesNotRoundUp() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(MetricFormatter.clock(Date(timeIntervalSince1970: -60), calendar: calendar), "23:59")
        XCTAssertEqual(MetricFormatter.clock(Date(timeIntervalSince1970: 65), calendar: calendar), "00:01")
        XCTAssertEqual(MetricFormatter.clock(Date(timeIntervalSinceReferenceDate: .nan), calendar: calendar), "—")
        XCTAssertEqual(MetricFormatter.wholeMinutes(3599.9), 59)
        XCTAssertNil(MetricFormatter.wholeMinutes(.infinity))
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
        XCTAssertEqual(sleep.main, "快速眼动")
        XCTAssertEqual(sleep.detail, "2 分钟")
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let record = SampleRecord(id: UUID(), startDate: start, endDate: start.addingTimeInterval(120),
                                  value: .sleep(HKCategoryValueSleepAnalysis.asleepREM.rawValue), deviceName: "测试设备")
        guard case .text(let exported) = record.exportRow(for: .sleep).value else { return XCTFail("必须导出分期名称") }
        XCTAssertEqual(exported, "REM")
        XCTAssertEqual(MetricFormatter.ecgClassification(.sinusRhythm), "窦性心律")
        XCTAssertEqual(MetricFormatter.ecgClassification(.inconclusivePoorReading), "记录质量不佳")
        XCTAssertEqual(MetricFormatter.summary(.empty, for: .ecg), "今日记录 —")
        XCTAssertEqual(MetricFormatter.summary(.failed, for: .ecg), "今日汇总失败")
    }
}
