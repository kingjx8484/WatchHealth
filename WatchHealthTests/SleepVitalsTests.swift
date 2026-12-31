import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class SleepVitalsTests: XCTestCase {
    private func date(_ minute: Int) -> Date { Date(timeIntervalSince1970: Double(minute) * 60) }

    private func night(_ offset: Int) -> SleepSummary {
        let start = offset * 1440
        return SleepSummary(segments: [
            .init(stage: .asleepCore, start: date(start), end: date(start + 120)),
            .init(stage: .awake, start: date(start + 20), end: date(start + 40))
        ], within: DateInterval(start: date(start - 60), end: date(start + 180)))
    }

    private func nightSamples(_ values: [Double?]) -> [TimedReading] {
        values.enumerated().compactMap { offset, value in
            guard let value else { return nil }
            return TimedReading(date: date(10 - offset * 1440), value: value)
        }
    }

    func testNightBandsUseInclusivePersonalBoundariesAndIndependentDirections() {
        let nights = [night(0), night(-1), night(-2), night(-3)]
        let cases: [(Double, WatchNightBand, WatchNightBand)] = [
            (29, .below, .above), (30, .within, .within), (40, .within, .within),
            (50, .within, .within), (51, .above, .below)
        ]
        for (current, variability, resting) in cases {
            let samples = nightSamples([current, 30, 40, 50])
            let opposite = nightSamples([80 - current, 30, 40, 50])
            let sleep = SleepVitals(newestFirst: nights, samples: [.variability: samples])
            let report = Dashboard.aggregateRecovery(sleep: .value(Array(nights.reversed())), hrv: .value(samples),
                                                      restingHeartRate: .value(opposite)).0
            XCTAssertEqual(report.nightHRVStatus, sleep.comparisons[.variability]?.status)
            XCTAssertEqual(WatchNightBand(report.nightHRVStatus), variability)
            XCTAssertEqual(WatchNightBand(report.nightRestingStatus), resting)
        }
    }

    func testNightRestingFailureIsDiagnosedWithoutDowngradingRecovery() throws {
        let nights = [night(0), night(-1), night(-2), night(-3)]
        let samples = nightSamples([29, 30, 40, 50])
        let (report, failed) = Dashboard.aggregateRecovery(sleep: .value(nights), hrv: .value(samples),
                                                           heartRate: .value(samples), restingHeartRate: .failed)
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        XCTAssertEqual(failed, [resting])
        XCTAssertNil(report.nightRestingStatus)
        XCTAssertEqual(report.nightHRVStatus, .below)
        let day = DashboardDay(at: date(180))
        var readings = TodayReadings()
        readings.prepare(for: day, access: .requested)
        readings.dashboard = Dashboard(recovery: report, failedRecovery: failed)
        readings.snapshots[resting] = MetricSnapshot(latest: .empty, today: .value(.quantity(62, .perMinute)))
        XCTAssertTrue(readings.hasReadFailures)
        let status = HealthReadStatus(access: .requested, pending: [], readings: readings, isRefreshing: false)
        let row = try XCTUnwrap(status.groups.flatMap(\.items).first { $0.id == resting })
        XCTAssertEqual(row.state, .partial)
        XCTAssertEqual(row.failures, ["夜间个人过往范围"])
        let cards = TodayCards(readings: readings, day: day, access: .requested, refreshing: false, counts: nil)
        XCTAssertNotNil(cards.recoveryBasis)
        XCTAssertFalse(cards.recoveryMessage.contains("失败"))
    }

    func testNightRestingEmptyReadIsNotAQueryFailure() {
        let (report, failed) = Dashboard.aggregateRecovery(sleep: .value([night(0), night(-1), night(-2), night(-3)]),
                                                           restingHeartRate: .empty)
        XCTAssertTrue(failed.isEmpty)
        XCTAssertNil(report.nightRestingStatus)
    }

    func testNightBandsRespectAwakeGapsAndNeverSubstituteOrdinaryPulseForResting() {
        let nights = [night(0), night(-1), night(-2), night(-3)]
        let history = nightSamples([nil, 30, 40, 50])
        let valid = [TimedReading(date: date(0), value: 30), TimedReading(date: date(40), value: 70)]
        let excluded = [-1, 20, 39, 120].map { TimedReading(date: date($0), value: 99) }
        let samples = history + valid + excluded
        let pulse = nightSamples([29, 30, 40, 50])
        let ordinary = Dashboard.aggregateRecovery(sleep: .value(nights), hrv: .value(samples), heartRate: .value(pulse)).0
        let report = Dashboard.aggregateRecovery(sleep: .value(nights), hrv: .value(samples), heartRate: .value(pulse),
                                                  restingHeartRate: .value(samples)).0
        XCTAssertEqual(report.night.hrv, 50)
        XCTAssertEqual(report.nightHRVStatus, .within)
        XCTAssertEqual(report.night.heartRate, 29)
        XCTAssertNil(ordinary.nightRestingStatus)
        XCTAssertEqual(report.nightRestingStatus, .within)
        XCTAssertEqual(ordinary.score, report.score)
        XCTAssertEqual(ordinary.pulseDifference, report.pulseDifference)
    }

    func testNightBandsNeedThreePriorNightsWithinTwentyEightCalendarSlots() {
        let nights = (0...29).map { night(-$0) }
        var values = Array<Double?>(repeating: nil, count: nights.count)
        values[0] = 51
        values[1] = 30
        values[2] = 40
        values[3] = Double.nan
        values[4] = 0
        values[5] = Double.infinity
        values[29] = 90
        func report(_ readings: [Double?]) -> RecoveryReport {
            let samples = nightSamples(readings)
            return Dashboard.aggregateRecovery(sleep: .value(nights), hrv: .value(samples), restingHeartRate: .value(samples)).0
        }
        let sparse = report(values)
        XCTAssertEqual(WatchNightBand(sparse.nightHRVStatus), .unavailable)
        XCTAssertEqual(WatchNightBand(sparse.nightRestingStatus), .unavailable)
        values[28] = 50
        let enough = report(values)
        XCTAssertEqual(enough.nightHRVStatus, .above)
        XCTAssertEqual(enough.nightRestingStatus, .above)
        values[0] = nil
        XCTAssertNil(report(values).nightHRVStatus)
        XCTAssertNil(report(values).nightRestingStatus)
    }

    func testNightRestingQuerySkipsUnfinishedAbsentAndTooSparseSleepWindows() {
        let history = [night(-1), night(-2), night(-3)]
        let empty = SleepSummary(segments: [], within: DateInterval(start: date(-60), end: date(180)))
        let ongoing = SleepSummary(segments: [.init(stage: .asleepCore, start: date(0), end: date(150))],
                                   within: DateInterval(start: date(-60), end: date(90)), asOf: date(90))
        XCTAssertTrue(ongoing.isOngoing)
        XCTAssertFalse(Dashboard.canCompareNightResting(newestFirst: []))
        XCTAssertFalse(Dashboard.canCompareNightResting(newestFirst: history))
        XCTAssertTrue(Dashboard.canCompareNightResting(newestFirst: [night(0)] + history))
        let gaps = (3...28).map { offset in
            let start = date(-offset * 1440)
            return SleepSummary(segments: [], within: DateInterval(start: start, duration: 3600))
        }
        XCTAssertFalse(Dashboard.canCompareNightResting(newestFirst: [night(0), night(-1), night(-2)] + gaps + [night(-29)]))
        let samples = nightSamples([29, 30, 40, 50])
        for current in [empty, ongoing] {
            let nights = [current] + history
            XCTAssertFalse(Dashboard.canCompareNightResting(newestFirst: nights))
            let report = Dashboard.aggregateRecovery(sleep: .value(nights), hrv: .value(samples), restingHeartRate: .value(samples)).0
            XCTAssertNil(report.nightHRVStatus)
            XCTAssertNil(report.nightRestingStatus)
        }
    }

    func testVitalQueryTypesAndUnitsMatchTheReadOnlyCatalog() throws {
        let identifiers = Set(SleepVital.allCases.map { $0.identifier.rawValue })
        XCTAssertEqual(identifiers.count, 5)
        for vital in SleepVital.allCases {
            let metric = try XCTUnwrap(HealthMetric.bodyMetrics.first { $0.id == vital.identifier.rawValue })
            guard case .quantity(let type, let unit) = metric.source else { return XCTFail("体征须使用数值采样") }
            XCTAssertTrue(HealthKitManager.dashboardReadTypes.contains(type))
            XCTAssertEqual(unit, vital.unit)
        }
    }

    func testPendingVitalExcludesOldValuesAndDoesNotMaskOtherFailures() {
        let readings = [TimedReading(date: date(1), value: 48)]
        let waiting: Set<String> = [HKQuantityTypeIdentifier.heartRate.rawValue]
        let results: [SleepVital: QueryResult<[TimedReading]>] = [.pulse: .value(readings), .variability: .value(readings)]
        let partial = SleepVitals(newestFirst: [night(0)], results: results, pendingReadIDs: waiting)
        XCTAssertEqual(partial.conclusion, .pending)
        XCTAssertEqual(partial.status(for: .pulse), "待授权")
        XCTAssertNil(partial.comparisons[.pulse]?.value)
        XCTAssertEqual(partial.comparisons[.variability]?.value, 48)
        XCTAssertEqual(partial.status(for: .variability), "积累中")
        let failed = SleepVitals(newestFirst: [night(0)], results: [.pulse: .failed, .wrist: .failed], pendingReadIDs: waiting)
        XCTAssertEqual(failed.failed, [.wrist])
        XCTAssertEqual(failed.conclusion, .failed)
        XCTAssertEqual(failed.status(for: .wrist), "读取失败")
        XCTAssertEqual(failed.status(for: .oxygen), "暂无")
        XCTAssertEqual(SleepEvidence.links(mode: .night, hasScore: false, conclusion: failed.conclusion), [.vitals])
    }

    func testActualSleepMediansRejectAwakeGapsAndScaleOxygenOnce() {
        let readings: [TimedReading] = [
            .init(date: date(120), value: 0.1), .init(date: date(20), value: 0.3),
            .init(date: date(0), value: 0.96), .init(date: date(40), value: 0.98),
            .init(date: date(50), value: .infinity), .init(date: date(55), value: 2)
        ]
        let values = SleepVital.oxygen.nightlyMedians(readings, oldestFirst: [night(0), night(1)])
        XCTAssertEqual(values, [97, nil])
        let wrist: [TimedReading] = [
            .init(date: date(-20), value: 36.3, endDate: date(121)),
            .init(date: date(20), value: 38, endDate: date(40)),
            .init(date: date(-30), value: 35, endDate: date(0))
        ]
        XCTAssertEqual(SleepVital.wrist.nightlyMedians(wrist, oldestFirst: [night(0)]), [36.3])
    }

    func testRangeExcludesCurrentAndOlderThan28AndKeepsMissingSlots() {
        let readings: [Double?] = [70, 45, 55] + Array<Double?>(repeating: nil, count: 25) + [65, 90]
        let comparison = VitalComparison(newestFirst: readings)
        XCTAssertEqual(comparison.range, 45...65)
        XCTAssertEqual(comparison.status, .above)
        XCTAssertEqual(comparison.position, 1)
        let below = VitalComparison(newestFirst: [40, 50, 50, 50])
        XCTAssertEqual(below.status, .below)
        XCTAssertEqual(below.position, 0)
        let flat = VitalComparison(newestFirst: [50, 50, 50, 50])
        XCTAssertEqual(flat.status, .within)
        XCTAssertEqual(flat.position, 0.5)
        XCTAssertNil(VitalComparison(newestFirst: [50, 40, nil, 60, .nan, 0]).range)
        XCTAssertNil(VitalComparison(newestFirst: [nil, 40, 50, 60]).position)
    }

    func testStableRequiresFiveComparableVitalsAndDeviationHasPriority() {
        let nights = [night(0), night(-1), night(-2), night(-3)]
        var samples: [SleepVital: [TimedReading]] = [:]
        for vital in SleepVital.allCases {
            samples[vital] = (0...3).map { TimedReading(date: date(-1440 * $0), value: vital == .oxygen ? 0.96 : 45) }
        }
        XCTAssertEqual(SleepVitals(newestFirst: nights, samples: samples).conclusion, .stable)
        samples[.wrist] = nil
        XCTAssertEqual(SleepVitals(newestFirst: nights, samples: samples).conclusion, .insufficient)
        samples[.pulse] = [.init(date: date(0), value: 64), .init(date: date(-1440), value: 53),
                           .init(date: date(-2880), value: 51), .init(date: date(-4320), value: 54)]
        let vitals = SleepVitals(newestFirst: nights, samples: samples)
        XCTAssertEqual(vitals.conclusion, .deviation)
        XCTAssertEqual(vitals.comparisons[.pulse]?.value, 64)
        XCTAssertEqual(vitals.comparisons[.pulse]?.range, 51...54)
        XCTAssertEqual(SleepVitals().conclusion, .insufficient)
    }

    func testWristIntervalsRejectInvalidEndsAndDoNotCountOneRecordTwice() {
        let samples: [TimedReading] = [
            .init(date: date(10), value: 30, endDate: date(9)),
            .init(date: date(-5), value: 31, endDate: Date(timeIntervalSinceReferenceDate: .infinity)),
            .init(date: date(0), value: 36, endDate: date(120)),
            .init(date: date(40), value: 37, endDate: date(40)),
            .init(date: date(120), value: 40, endDate: date(121))
        ]
        XCTAssertEqual(SleepVital.wrist.nightlyMedians(samples, oldestFirst: [night(0)]), [36.5])
    }

    func testEmptySingleNightAndMissingCurrentCannotProduceAComparison() {
        let empty = VitalComparison(newestFirst: [])
        XCTAssertNil(empty.value)
        XCTAssertNil(empty.position)
        let only = VitalComparison(newestFirst: [45])
        XCTAssertEqual(only.value, 45)
        XCTAssertNil(only.range)
        XCTAssertNil(only.status)
        XCTAssertNil(only.position)
        let invalid: [Double?] = [nil, 0, -1, .nan, .infinity, -.infinity]
        for reading in invalid {
            let comparison = VitalComparison(newestFirst: [reading, 40, 50, 60])
            XCTAssertEqual(comparison.range, 40...60)
            XCTAssertNil(comparison.value)
            XCTAssertNil(comparison.status)
            XCTAssertNil(comparison.position)
        }
    }

    func testPositionIncludesBothEndpointsAndSeparatesOutliersFromBand() throws {
        let cases: [(Double, VitalComparison.Status, Double)] = [
            (39, .below, 0), (40, .within, 0.2), (45, .within, 0.35), (50, .within, 0.5),
            (55, .within, 0.65), (60, .within, 0.8), (61, .above, 1)
        ]
        for (value, expected, position) in cases {
            let comparison = VitalComparison(newestFirst: [value, 60, 40, 50])
            XCTAssertEqual(comparison.status, expected)
            XCTAssertEqual(try XCTUnwrap(comparison.position), position, accuracy: 1e-12)
        }
    }

    func testPositionStaysFiniteAcrossExtremeAndConstantRanges() throws {
        let maximum = Double.greatestFiniteMagnitude
        let middle = VitalComparison(newestFirst: [maximum / 2, .leastNonzeroMagnitude, maximum, 1, .infinity])
        XCTAssertEqual(try XCTUnwrap(middle.position), 0.5, accuracy: 1e-12)
        for current in [maximum, maximum.nextDown] {
            let comparison = VitalComparison(newestFirst: [current, maximum, maximum, maximum])
            XCTAssertEqual(comparison.position, current == maximum ? 0.5 : 0)
            XCTAssertEqual(comparison.status, current == maximum ? .within : .below)
        }
    }

    func testAllFiveVitalsUseBothSidesOfMidnightAndExcludeWakeInstant() throws {
        let nights = (0...3).map { offset -> SleepSummary in
            let midnight = -1440 * offset
            let window = DateInterval(start: date(midnight - 360), end: date(midnight + 720))
            return SleepSummary(segments: [
                .init(stage: .asleepDeep, start: date(midnight - 60), end: date(midnight + 60))
            ], within: window)
        }
        var samples: [SleepVital: [TimedReading]] = [:]
        for vital in SleepVital.allCases {
            let scale = vital == .oxygen ? 100.0 : 1.0
            let center = vital == .oxygen ? 96.0 : 36.0
            var values: [TimedReading] = [
                .init(date: date(-60), value: (center - 1) / scale),
                .init(date: date(59), value: (center + 1) / scale),
                .init(date: date(60), value: 1 / scale)
            ]
            for offset in 1...3 {
                values.append(.init(date: date(-1440 * offset), value: (center + Double(offset - 2)) / scale))
            }
            samples[vital] = values
        }
        let vitals = SleepVitals(newestFirst: nights, samples: samples)
        XCTAssertEqual(vitals.conclusion, .stable)
        for vital in SleepVital.allCases {
            let comparison = try XCTUnwrap(vitals.comparisons[vital])
            XCTAssertEqual(try XCTUnwrap(comparison.value), vital == .oxygen ? 96 : 36, accuracy: 1e-12)
            XCTAssertEqual(try XCTUnwrap(comparison.position), 0.5, accuracy: 1e-12)
        }
    }
}
