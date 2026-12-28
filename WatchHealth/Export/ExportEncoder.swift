import Foundation

struct ExportRow: Encodable, Sendable {
    enum Value: Encodable, Sendable {
        case number(Double)
        case text(String)

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .number(let number): try container.encode(number)
            case .text(let text): try container.encode(text)
            }
        }
    }

    let startDate: String
    let endDate: String
    let metric: String
    let value: Value
    let unit: String
    let deviceName: String

    init(record: SampleRecord, metric: String, value: Value, unit: String) {
        let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        startDate = record.startDate.formatted(timestamp)
        endDate = record.endDate.formatted(timestamp)
        self.metric = metric
        self.value = value
        self.unit = unit
        deviceName = record.deviceName
    }
}

enum ExportFormat: String, CaseIterable, Sendable {
    case json = "JSON"
    case csv = "CSV"
}

struct ExportEncoder {
    let format: ExportFormat

    var header: Data {
        let prefix = format == .json ? "[" : "startDate,endDate,metric,value,unit,deviceName\r\n"
        return Data(prefix.utf8)
    }

    var footer: Data { format == .json ? Data("]".utf8) : Data() }

    func encode(_ rows: [ExportRow], afterPrevious: Bool) throws -> Data {
        var data = Data()
        let encoder = JSONEncoder()
        for row in rows {
            try Task.checkCancellation()
            switch format {
            case .json:
                if afterPrevious || !data.isEmpty { data.append(0x2C) }
                data.append(try encoder.encode(row))
            case .csv:
                let value: String
                switch row.value {
                case .number(let number): value = String(number)
                case .text(let text): value = quoted(text)
                }
                let columns = [
                    quoted(row.startDate), quoted(row.endDate), quoted(row.metric),
                    value, quoted(row.unit), quoted(row.deviceName)
                ]
                data.append(contentsOf: (columns.joined(separator: ",") + "\r\n").utf8)
            }
        }
        return data
    }

    private func quoted(_ text: String) -> String {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first
        let protect = first.map { "=+-@".contains($0) } ?? false
        let escaped = text.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"" + (protect ? "'" : "") + escaped + "\""
    }
}
