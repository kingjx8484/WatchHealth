import Foundation
import HealthKit

struct ExportFile: Sendable {
    let url: URL
    let count: Int

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

enum ExportError: Error {
    case empty, stalled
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
            for metric in metrics {
                var cursor: HKQueryAnchor?
                while true {
                    try Task.checkCancellation()
                    let page: SampleChanges
                    do {
                        page = try await changes(for: metric, since: start, through: now, anchor: cursor, limit: 2_000)
                    } catch let error as HKError where error.code == .errorNoData {
                        break
                    }
                    guard page.received > 0 else { break }
                    guard page.anchor != cursor else { throw ExportError.stalled }
                    cursor = page.anchor
                    let records = SampleProcessing.merge(
                        [], additions: page.additions, deleted: page.deleted, since: start ?? .distantPast
                    )
                    let rows = records.map { $0.exportRow(for: metric) }
                    try file.write(contentsOf: encoder.encode(rows, afterPrevious: count > 0))
                    count += rows.count
                }
            }
            try Task.checkCancellation()
            guard count > 0 else { throw ExportError.empty }
            try file.write(contentsOf: encoder.footer)
            try file.synchronize()
            return ExportFile(url: url, count: count)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
