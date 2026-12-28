import XCTest
@testable import WatchHealth

final class ECGWaveformTests: XCTestCase {
    func testChartEqualityTracksVoltageAndTimeNotJustPointIdentifiers() {
        let first = ECGWaveform.Point(seconds: 0, millivolts: -0.1)
        let last = ECGWaveform.Point(seconds: 1, millivolts: 0.4)
        let waveform = ECGWaveform(measurements: [first, last])
        XCTAssertEqual(waveform, ECGWaveform(measurements: [last, first]))
        XCTAssertNotEqual(waveform, ECGWaveform(measurements: [first, .init(seconds: 1, millivolts: 0.5)]))
        XCTAssertNotEqual(waveform, ECGWaveform(measurements: [first, .init(seconds: 2, millivolts: 0.4)]))
    }

    func testShortSeriesIsSortedWithoutDroppingPoints() {
        let waveform = ECGWaveform(measurements: [
            .init(seconds: 1, millivolts: 0.1), .init(seconds: 0, millivolts: -0.2)
        ])
        XCTAssertEqual(waveform.points.map(\.seconds), [0, 1])
        XCTAssertTrue(ECGWaveform(measurements: []).points.isEmpty)
    }

    func testReductionPreservesEndpointsPeaksAndOrder() {
        for count in [2_000, 2_001, 15_360] {
            let input = (0..<count).map { index -> ECGWaveform.Point in
                let voltage: Double = index == 102 ? 2 : (index == 103 ? -3 : 0)
                return ECGWaveform.Point(seconds: Double(index) / 512, millivolts: voltage)
            }
            let waveform = ECGWaveform(measurements: input)
            XCTAssertEqual(waveform.originalCount, count)
            XCTAssertLessThanOrEqual(waveform.points.count, 2_000)
            XCTAssertEqual(waveform.points.first?.seconds, input.first?.seconds)
            XCTAssertEqual(waveform.points.last?.seconds, input.last?.seconds)
            XCTAssertEqual(waveform.points.map(\.millivolts).max(), 2)
            XCTAssertEqual(waveform.points.map(\.millivolts).min(), -3)
            let times = waveform.points.map(\.seconds)
            XCTAssertEqual(times, times.sorted())
            XCTAssertEqual(Set(times).count, times.count)
        }
    }
}
