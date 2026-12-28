import Foundation
import HealthKit

extension HealthKitManager {
    func recording(with identifier: UUID) async -> QueryResult<HKElectrocardiogram> {
        await result {
            let predicate = HKQuery.predicateForObject(with: identifier)
            let matches = try await samples(of: HealthMetric.ecg.sampleType, matching: predicate, limit: 1)
            return matches.first as? HKElectrocardiogram
        }
    }

    func waveform(for recording: HKElectrocardiogram) async -> QueryResult<ECGWaveform> {
        await result {
            try Task.checkCancellation()
            let descriptor = HKElectrocardiogramQueryDescriptor(recording)
            let unit = HKUnit.voltUnit(with: .milli)
            var measurements: [ECGWaveform.Point] = []
            measurements.reserveCapacity(recording.numberOfVoltageMeasurements)
            for try await measurement in descriptor.results(for: store) {
                try Task.checkCancellation()
                guard let voltage = measurement.quantity(for: .appleWatchSimilarToLeadI),
                      voltage.is(compatibleWith: unit) else { continue }
                let seconds = measurement.timeSinceSampleStart
                let millivolts = voltage.doubleValue(for: unit)
                guard seconds.isFinite, millivolts.isFinite else { continue }
                measurements.append(ECGWaveform.Point(seconds: seconds, millivolts: millivolts))
            }
            try Task.checkCancellation()
            guard !measurements.isEmpty else { return nil }
            return ECGWaveform(measurements: measurements)
        }
    }
}
