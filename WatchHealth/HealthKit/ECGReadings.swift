import Foundation
import HealthKit

extension HealthKitManager {
    private enum ECGReadError: Error {
        case unsupportedResult
    }

    func waveform(for recording: HKElectrocardiogram) async -> QueryResult<ECGWaveform> {
        await result {
            var measurements: [ECGWaveform.Point] = []
            measurements.reserveCapacity(recording.numberOfVoltageMeasurements)
            for try await point in voltageStream(for: recording) {
                measurements.append(point)
            }
            try Task.checkCancellation()
            guard !measurements.isEmpty else { return nil }
            return ECGWaveform(measurements: measurements)
        }
    }

    private func voltageStream(
        for recording: HKElectrocardiogram
    ) -> AsyncThrowingStream<ECGWaveform.Point, Error> {
        AsyncThrowingStream { continuation in
            let unit = HKUnit.voltUnit(with: .milli)
            let query = HKElectrocardiogramQuery(recording) { _, result in
                switch result {
                case .measurement(let measurement):
                    guard let voltage = measurement.quantity(for: .appleWatchSimilarToLeadI),
                          voltage.is(compatibleWith: unit) else { return }
                    let seconds = measurement.timeSinceSampleStart
                    let millivolts = voltage.doubleValue(for: unit)
                    guard seconds.isFinite, millivolts.isFinite else { return }
                    continuation.yield(ECGWaveform.Point(seconds: seconds, millivolts: millivolts))
                case .done:
                    continuation.finish()
                case .error(let error):
                    continuation.finish(throwing: error)
                @unknown default:
                    continuation.finish(throwing: ECGReadError.unsupportedResult)
                }
            }
            store.execute(query)
        }
    }
}
