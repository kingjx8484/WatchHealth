import Foundation
import HealthKit

extension SampleRecord {
    func metricSample(for metric: HealthMetric, recording: HKElectrocardiogram?) -> MetricSample? {
        let reading: MetricValue
        switch (metric.source, value) {
        case (.quantity(_, let unit), .quantity(let number)):
            reading = .quantity(number, unit)
        case (.sleep, .sleep(let code)):
            guard let stage = HKCategoryValueSleepAnalysis(rawValue: code) else { return nil }
            reading = .sleepStage(stage, duration: endDate.timeIntervalSince(startDate))
        case (.electrocardiogram, .electrocardiogram):
            guard let recording, recording.uuid == id else { return nil }
            reading = .electrocardiogram(recording)
        default:
            return nil
        }
        return MetricSample(id: id, value: reading, endDate: endDate, sourceName: deviceName, seriesCount: seriesCount)
    }

    func exportRow(for metric: HealthMetric) -> ExportRow {
        let exported: ExportRow.Value
        let unit: String
        switch value {
        case .quantity(let number):
            guard case .quantity(_, let measurementUnit) = metric.source else {
                return ExportRow(record: self, metric: metric.title, value: .number(number), unit: "")
            }
            exported = .number(measurementUnit.displayValue(number))
            unit = measurementUnit.rawValue
        case .sleep(let code):
            let stage = HKCategoryValueSleepAnalysis(rawValue: code)
            exported = .text(stage == .asleepREM ? "REM" : (stage.map(MetricFormatter.sleepStage) ?? "未知阶段"))
            unit = "分期"
        case .electrocardiogram(let code):
            let classification = HKElectrocardiogram.Classification(rawValue: code) ?? .unrecognized
            exported = .text(MetricFormatter.ecgClassification(classification))
            unit = "分类"
        }
        return ExportRow(record: self, metric: metric.title, value: exported, unit: unit)
    }
}
