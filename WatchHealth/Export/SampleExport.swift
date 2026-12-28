import Foundation
import HealthKit

struct ExportFile: Identifiable, Sendable {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WatchHealth-Exports", isDirectory: true)
    let url: URL
    let count: Int
    let aggregateCount: Int
    let metricIDs: Set<String>
    var id: URL { url }

    static func temporaryURL() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("WatchHealth-\(UUID().uuidString).partial")
    }

    func permitted(by status: ReadAuthorization) -> Bool {
        status.access == .requested && metricIDs.isDisjoint(with: status.pending)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

enum ExportError: Error {
    case empty
}

struct ExportPages {
    private var files: [URL] = []
    private var lastPage: [SampleRecord] = []
    private var deleted: Set<UUID> = []
    private var latestPage: [UUID: Int] = [:]

    mutating func append(_ records: [SampleRecord], deletions: Set<UUID>) throws {
        try Task.checkCancellation()
        deleted.formUnion(deletions)
        guard !records.isEmpty else { return }
        if !lastPage.isEmpty {
            let url = try ExportFile.temporaryURL()
            do {
                let data = try JSONEncoder().encode(lastPage)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                files.append(url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
        for record in records { latestPage[record.id] = files.count }
        lastPage = records
    }

    func forEachPage(_ write: ([SampleRecord]) throws -> Void) throws {
        for index in 0...files.count {
            try Task.checkCancellation()
            let records: [SampleRecord]
            if index == files.count {
                records = lastPage
            } else {
                records = try JSONDecoder().decode([SampleRecord].self, from: Data(contentsOf: files[index]))
            }
            let retained = records.filter { latestPage[$0.id] == index && !deleted.contains($0.id) }
            if !retained.isEmpty { try write(retained) }
        }
    }

    func removeFiles() {
        for url in files { try? FileManager.default.removeItem(at: url) }
    }
}

extension HealthKitManager {
    func canShare(_ file: ExportFile) async -> Bool {
        guard file.permitted(by: await accessStatus()) else { return false }
        for metric in HealthMetric.all where file.metricIDs.contains(metric.id) {
            guard !Task.isCancelled, canQuery(metric.sampleType),
                  let samples = try? await recentSamples(for: metric, before: Date(), limit: 1), !samples.isEmpty else {
                return false
            }
        }
        return true
    }

    func export(metrics: [HealthMetric], range: SampleRange, format: ExportFormat) async throws -> ExportFile {
        let now = Date()
        let start = range.start(at: now)
        let encoder = ExportEncoder(format: format)
        let staging = try ExportFile.temporaryURL()
        let url = staging.deletingPathExtension().appendingPathExtension(format.rawValue.lowercased())
        defer { try? FileManager.default.removeItem(at: staging) }
        try Data().write(to: staging, options: [.atomic, .completeFileProtection])
        do {
            let file = try FileHandle(forWritingTo: staging)
            defer { try? file.close() }
            try file.write(contentsOf: encoder.header)
            var count = 0
            var aggregateCount = 0
            var metricIDs: Set<String> = []
            for metric in metrics {
                var pages = ExportPages()
                defer { pages.removeFiles() }
                var cursor: HKQueryAnchor?
                while true {
                    try Task.checkCancellation()
                    let page: SampleChanges
                    do {
                        page = try await changes(for: metric, since: start, through: now, anchor: cursor)
                    } catch let error as HKError where error.code == .errorNoData {
                        break
                    }
                    try Task.checkCancellation()
                    guard try page.hasNextPage(after: cursor) else { break }
                    cursor = page.anchor
                    let records = SampleProcessing.merge(
                        [], additions: page.additions, deleted: page.deleted, since: start ?? .distantPast, before: now
                    )
                    try pages.append(records, deletions: page.deleted)
                }
                try pages.forEachPage { records in
                    let rows = records.map { $0.exportRow(for: metric) }
                    let data = try encoder.encode(rows, afterPrevious: count > 0)
                    try Task.checkCancellation()
                    try file.write(contentsOf: data)
                    metricIDs.insert(metric.id)
                    count += rows.count
                    aggregateCount += records.lazy.filter { $0.seriesCount != nil }.count
                }
            }
            try Task.checkCancellation()
            guard count > 0 else { throw ExportError.empty }
            try file.write(contentsOf: encoder.footer)
            try file.synchronize()
            try file.close()
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: staging, to: url)
            try Task.checkCancellation()
            return ExportFile(url: url, count: count, aggregateCount: aggregateCount, metricIDs: metricIDs)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
