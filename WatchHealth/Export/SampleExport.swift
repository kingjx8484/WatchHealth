import Foundation
import HealthKit

struct ExportFile: Sendable {
    let url: URL
    let count: Int
    let aggregateCount: Int

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

enum ExportError: Error {
    case empty, stalled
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
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = try JSONEncoder().encode(lastPage)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            files.append(url)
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
    func export(metrics: [HealthMetric], range: SampleRange, format: ExportFormat) async throws -> ExportFile {
        let now = Date()
        let start = range.start(at: now)
        let encoder = ExportEncoder(format: format)
        let name = "WatchHealth-\(UUID().uuidString).\(format.rawValue.lowercased())"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try Data().write(to: url, options: [.atomic, .completeFileProtection])
        do {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.write(contentsOf: encoder.header)
            var count = 0
            var aggregateCount = 0
            for metric in metrics {
                var pages = ExportPages()
                defer { pages.removeFiles() }
                var cursor: HKQueryAnchor?
                while true {
                    try Task.checkCancellation()
                    let page: SampleChanges
                    do {
                        page = try await changes(for: metric, since: start, through: now, anchor: cursor, limit: 2_000)
                    } catch let error as HKError where error.code == .errorNoData {
                        break
                    }
                    try Task.checkCancellation()
                    guard page.received > 0 else { break }
                    guard page.anchor != cursor else { throw ExportError.stalled }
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
                    count += rows.count
                    aggregateCount += records.lazy.filter { $0.seriesCount != nil }.count
                }
            }
            try Task.checkCancellation()
            guard count > 0 else { throw ExportError.empty }
            try file.write(contentsOf: encoder.footer)
            try file.synchronize()
            try Task.checkCancellation()
            return ExportFile(url: url, count: count, aggregateCount: aggregateCount)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
