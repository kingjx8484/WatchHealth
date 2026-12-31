import Foundation
import HealthKit
import XCTest
@testable import WatchHealth

final class DetailStateTests: XCTestCase {
    func testOnlyTwoSuccessfulEmptyQueriesSuggestCheckingAccess() {
        XCTAssertTrue(MetricSnapshot(latest: .empty, today: .empty).isEmpty)
        XCTAssertFalse(MetricSnapshot(latest: .failed, today: .empty).isEmpty)
        XCTAssertFalse(MetricSnapshot(latest: .empty, today: .failed).isEmpty)
        XCTAssertFalse(MetricSnapshot(latest: .failed, today: .failed).isEmpty)
    }

    func testPartialReadAndRecordedZeroAreNotEmpty() {
        let sample = MetricSample(id: UUID(), value: .quantity(0, .steps), endDate: Date(timeIntervalSince1970: 0),
                                  sourceName: "测试设备")
        XCTAssertFalse(MetricSnapshot(latest: .value(sample), today: .failed).isEmpty)
        XCTAssertFalse(MetricSnapshot(latest: .empty, today: .value(.quantity(0, .steps))).isEmpty)
        XCTAssertFalse(MetricSnapshot(latest: .failed, today: .value(.recordingCount(0))).isEmpty)
    }

    func testPendingDetailRoutesBlockOnlyTheirOwnMetric() {
        let exercise = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        let waiting: Set<String> = [exercise, HealthMetric.sleep.id, HealthMetric.ecg.id]
        let direct = DashboardRoute.metric(exercise)
        for route in [direct, .groupMetric(exercise), .sleep, .metric(HealthMetric.ecg.id), .recording(UUID())] {
            XCTAssertTrue(route.isPending(in: waiting))
            XCTAssertFalse(route.isPending(in: []))
        }
        XCTAssertFalse(DashboardRoute.metric(HKQuantityTypeIdentifier.stepCount.rawValue).isPending(in: waiting))
        XCTAssertFalse(DashboardRoute.group(.mobility).isPending(in: waiting))
        XCTAssertFalse(DashboardRoute.export.isPending(in: waiting))
    }

    func testPeriodsSurviveTabSwitchAndRemainIndependentByRouteAndTab() {
        var navigation = TabNavigation()
        let steps = HKQuantityTypeIdentifier.stepCount.rawValue
        let direct = DashboardRoute.metric(steps)
        let grouped = DashboardRoute.groupMetric(steps)
        XCTAssertEqual(navigation[.today, direct].period, .week)
        XCTAssertEqual(navigation[.analysis, grouped].period, .month)
        navigation[.today, direct].period = .month
        navigation.selection = .analysis
        navigation[.analysis, grouped].period = .week
        navigation.selection = .today
        XCTAssertEqual(navigation[.today, direct].period, .month)
        XCTAssertEqual(navigation[.analysis, direct].period, .week)
        XCTAssertEqual(navigation[.analysis, grouped].period, .week)
        XCTAssertEqual(navigation[.today, .metric(HealthMetric.ecg.id)].period, .week)
    }

    func testSleepWeekAndExportFiltersSurviveInvalidationWithoutRestoringReadings() {
        var navigation = TabNavigation()
        navigation[.sleep, .sleep].showWeek = true
        let options = ExportOptions(range: .all, format: .csv, selected: [HealthMetric.ecg.id, HealthMetric.sleep.id])
        navigation[.settings, .export].export = options
        var readings = TodayReadings()
        let day = DashboardDay(at: Date(timeIntervalSinceReferenceDate: 0))
        readings.prepare(for: day, access: .requested)
        readings.snapshots[HealthMetric.ecg.id] = MetricSnapshot(latest: .empty, today: .value(.recordingCount(1)))
        for access in [HealthAccess.checking, .requested, .needsRequest, .requested] {
            readings.prepare(for: day, access: access)
            XCTAssertTrue(readings.snapshots.isEmpty)
            XCTAssertNil(readings.dashboard)
            navigation.selection = .settings
            XCTAssertEqual(navigation[.settings, .export].export, options)
            navigation.selection = .sleep
            XCTAssertTrue(navigation[.sleep, .sleep].showWeek)
            XCTAssertFalse(navigation[.today, .sleep].showWeek)
        }
    }

    func testPendingMetricsAreNotExportedOrCountedWithRestoredSelection() {
        let selected: Set<String> = [HealthMetric.sleep.id, HealthMetric.ecg.id]
        let options = ExportOptions(range: .month, format: .csv, selected: selected)
        XCTAssertEqual(options.enabledIDs(among: [HealthMetric.sleep.id]), [HealthMetric.sleep.id])
        XCTAssertTrue(options.enabledIDs(among: []).isEmpty)
        XCTAssertEqual(options.enabledIDs(among: selected), selected)
    }

    func testExportRequestRejectsStaleGenerationRevisionPermissionAndOptions() throws {
        let sleep = HealthMetric.sleep.id
        let ecg = HealthMetric.ecg.id
        var options = ExportOptions(range: .month, format: .csv, selected: [sleep, ecg])
        func request(_ available: Set<String>, generation: Int = 1, revision: Int = 0) -> ExportRequest? {
            ExportRequest(options: options, available: available) { "\($0.id):\(generation):\(revision)" }
        }
        let initial = try XCTUnwrap(request([sleep]))
        XCTAssertEqual(initial.metrics.map(\.id), [sleep])
        XCTAssertEqual(request([sleep, HKQuantityTypeIdentifier.stepCount.rawValue]), initial)
        XCTAssertNil(request([]))
        XCTAssertNotEqual(request([sleep], generation: 2), initial)
        XCTAssertNotEqual(request([sleep], revision: 1), initial)
        XCTAssertNotEqual(request([sleep, ecg]), initial)
        options.format = .json
        XCTAssertNotEqual(request([sleep]), initial)
    }

    private func file() throws -> ExportFile {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("[]".utf8).write(to: url)
        return ExportFile(url: url, count: 1, aggregateCount: 0, sampleIDs: [HealthMetric.sleep.id: [UUID()]])
    }

    @MainActor
    func testDiscardDeletesPreparedFileButNotExplicitShareUntilCompletionOrCancellation() async throws {
        let session = ExportSession()
        let draft = try file()
        defer { draft.remove() }
        session.prepare(draft)
        session.discardPrepared()
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.url.path))
        for completed in [true, false] {
            let output = try file()
            defer { output.remove() }
            session.prepare(output)
            session.beginSharing(id: output.id)
            session.discardPrepared()
            XCTAssertNil(session.prepared)
            XCTAssertEqual(session.sharing?.id, output.id)
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.url.path))
            if completed { session.finishSharing(id: output.id) } else { session.finishSharing() }
            XCTAssertNil(session.sharing)
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.url.path))
        }
    }

    @MainActor
    func testExpiredShareAndUnsharedFileAreRemovedWithoutViewCallbacks() async throws {
        for share in [false, true] {
            let session = ExportSession(timeout: .zero)
            let output = try file()
            defer { output.remove() }
            session.prepare(output)
            if share { session.beginSharing(id: output.id) }
            let cleanup = try XCTUnwrap(session.cleanup)
            await cleanup.value
            XCTAssertNil(session.prepared)
            XCTAssertNil(session.sharing)
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.url.path))
        }
    }

    @MainActor
    func testPermissionLossClearsPreparedAndSharingFilesButUnrelatedPendingTypeDoesNot() async throws {
        let session = ExportSession()
        for status in [ReadAuthorization(access: .failed), ReadAuthorization(access: .needsRequest),
                       ReadAuthorization(access: .requested, pending: [HealthMetric.sleep.id])] {
            for share in [false, true] {
                let output = try file()
                defer { output.remove() }
                session.prepare(output)
                if share { session.beginSharing(id: output.id) }
                session.revalidate(ReadAuthorization(access: .requested, pending: [HealthMetric.ecg.id]))
                XCTAssertTrue(FileManager.default.fileExists(atPath: output.url.path))
                session.revalidate(status)
                XCTAssertNil(session.prepared)
                XCTAssertNil(session.sharing)
                XCTAssertFalse(FileManager.default.fileExists(atPath: output.url.path))
            }
        }
    }

    @MainActor
    func testStaleCallbacksCannotShareOrDeleteReplacementAndLostReadingRevokesIt() async throws {
        let session = ExportSession()
        let first = try file()
        defer { first.remove() }
        let second = try file()
        defer { second.remove() }
        session.prepare(first)
        session.prepare(second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
        session.beginSharing(id: first.id)
        XCTAssertNil(session.sharing)
        session.beginSharing(id: second.id)
        session.finishSharing(id: first.id)
        session.invalidate(metricID: HealthMetric.ecg.id)
        XCTAssertEqual(session.sharing?.id, second.id)
        session.invalidate(metricID: HealthMetric.sleep.id)
        XCTAssertNil(session.sharing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.url.path))
    }
}
