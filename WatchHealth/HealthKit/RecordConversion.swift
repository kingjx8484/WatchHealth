import Foundation
import HealthKit

extension SampleRecord {
    func metricSample(for metric: HealthMetric, recording: HKElectrocardiogram? = nil) -> MetricSample? {
        let reading: MetricValue
        switch (metric.source, value) {
        case (.quantity(_, let unit), .quantity(let number)):
            reading = .quantity(number, unit)
        case (.sleep, .sleep(let code)):
            guard let stage = HKCategoryValueSleepAnalysis(rawValue: code) else { return nil }
            reading = .sleepStage(stage, duration: endDate.timeIntervalSince(startDate))
        case (.electrocardiogram, .electrocardiogram(let code)):
            if let recording {
                reading = .electrocardiogram(recording)
            } else {
                reading = .cachedECG(HKElectrocardiogram.Classification(rawValue: code) ?? .unrecognized)
            }
        default:
            return nil
        }
        return MetricSample(id: id, value: reading, endDate: endDate, sourceName: deviceName)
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
            exported = .text(stage.map(MetricFormatter.sleepStage) ?? "未知阶段")
            unit = "分期"
        case .electrocardiogram(let code):
            let classification = HKElectrocardiogram.Classification(rawValue: code) ?? .unrecognized
            exported = .text(MetricFormatter.ecgClassification(classification))
            unit = "分类"
        }
        return ExportRow(record: self, metric: metric.title, value: exported, unit: unit)
    }
}
