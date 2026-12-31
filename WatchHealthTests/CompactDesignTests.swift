import XCTest
@testable import WatchHealth

final class CompactDesignTests: XCTestCase {
    func testCompactTokensKeepCardsDenseAndConsistent() {
        XCTAssertEqual(HealthDesignTokens.cardInset, 16)
        XCTAssertEqual(HealthDesignTokens.cardCornerRadius, 20)
        XCTAssertEqual(HealthDesignTokens.cardSpacing, 12)
        XCTAssertEqual(HealthDesignTokens.gridSpacing, 14)
        XCTAssertEqual(HealthDesignTokens.primaryNumberPointSize, 28)
        XCTAssertLessThan(HealthDesignTokens.miniChartHeight, HealthDesignTokens.cardInset * 4)
    }

    func testTodayMetricGridKeepsTwoColumnsNormallyAndDropsToOneForLargeType() throws {
        let normal = DashboardLayout(typeSize: .large)
        XCTAssertEqual(normal.metricColumns.count, 2)
        for column in normal.metricColumns {
            XCTAssertEqual(try XCTUnwrap(column.spacing), HealthDesignTokens.gridSpacing)
        }

        let large = DashboardLayout(typeSize: .xLarge)
        XCTAssertEqual(large.metricColumns.count, 1)
    }

    func testWristTemperatureUsesCelsiusAndOneDecimal() {
        let reading = MetricFormatter.value(.quantity(36.126, .celsius))
        XCTAssertEqual(reading.main, "36.1")
        XCTAssertEqual(reading.detail, "°C")

        let zero = MetricFormatter.value(.quantity(0, .celsius))
        XCTAssertEqual(zero.main, "0.0")
        XCTAssertEqual(zero.detail, "°C")
    }

    func testWristTemperatureFailureDoesNotInventZero() {
        let failed = MetricFormatter.wristTemperature(.infinity)
        XCTAssertEqual(failed.main, "—")
        XCTAssertEqual(failed.detail, "°C")
    }

    func testWristTemperatureSummaryUsesOneDecimalAcrossViews() {
        XCTAssertEqual(MetricFormatter.metricNumber(35.25, unit: .celsius), "35.3")
        XCTAssertEqual(MetricFormatter.metricNumber(65, unit: .perMinute), "65")
    }
}
