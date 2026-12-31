import Foundation
import HealthKit

struct ExportFile: Identifiable, Sendable {
    static let directory = cleanPreviousExports(in: FileManager.default.temporaryDirectory)
    let url: URL
    let count: Int
    let aggregateCount: Int
    static let verificationBatchSize = 200
    let sampleIDs: [String: [UUID]]
    var metricIDs: Set<String> { Set(sampleIDs.keys) }
    var id: URL { url }
    var isReadable: Bool { FileManager.default.isReadableFile(atPath: url.path) }

    static func cleanPreviousExports(in parent: URL) -> URL {
        let folder = parent.appendingPathComponent("WatchHealth-Exports", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        return folder
    }

    static func temporaryURL() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("WatchHealth-\(UUID().uuidString).partial")
    }

    func permitted(by status: ReadAuthorization) -> Bool {
        status.access == .requested && !sampleIDs.isEmpty && metricIDs.isDisjoint(with: status.pending)
    }

    func canShare(status: ReadAuthorization, lookup: @Sendable (HealthMetric, Set<UUID>) async throws -> Set<UUID>) async -> Bool {
        guard permitted(by: status), isReadable, count > 0,
              sampleIDs.values.reduce(0, { $0 + $1.count }) == count else { return false }
        for (identifier, identifiers) in sampleIDs {
            guard let metric = HealthMetric.all.first(where: { $0.id == identifier }) else { return false }
            for offset in stride(from: 0, to: identifiers.count, by: Self.verificationBatchSize) {
                guard !Task.isCancelled, isReadable else { return false }
                let batch = Set(identifiers.dropFirst(offset).prefix(Self.verificationBatchSize))
                guard let found = try? await lookup(metric, batch), found == batch else { return false }
            }
        }
        return !Task.isCancelled && isReadable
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
        await file.canShare(status: await accessStatus()) { metric, identifiers in
            let predicate = HKQuery.predicateForObjects(with: identifiers)
            let matches = try await samples(of: metric.sampleType, matching: predicate, limit: identifiers.count)
            return Set(matches.map(\.uuid))
        }
    }

    func export(metrics: [HealthMetric], range: SampleRange, format: ExportFormat) async throws -> ExportFile {
        try await ExportFile.generate(metrics: metrics, range: range, format: format, at: Date()) { metric, start, end, cursor in
            try await changes(for: metric, since: start, through: end, anchor: cursor)
        }
    }
}

extension ExportFile {
    static func generate(metrics: [HealthMetric], range: SampleRange, format: ExportFormat, at now: Date,
                         calendar: Calendar = .current,
                         read: @Sendable (HealthMetric, Date?, Date, HKQueryAnchor?) async throws -> SampleChanges) async throws -> ExportFile {
        try Task.checkCancellation()
        let start = range.start(at: now, calendar: calendar)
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
            var sampleIDs: [String: [UUID]] = [:]
            for metric in metrics {
                var pages = ExportPages()
                defer { pages.removeFiles() }
                var cursor: HKQueryAnchor?
                while true {
                    try Task.checkCancellation()
                    let page: SampleChanges
                    do {
                        page = try await read(metric, start, now, cursor)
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
                    sampleIDs[metric.id, default: []].append(contentsOf: records.map(\.id))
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
            return ExportFile(url: url, count: count, aggregateCount: aggregateCount, sampleIDs: sampleIDs)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
