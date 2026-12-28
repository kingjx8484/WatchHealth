import Foundation

struct ECGWaveform: Equatable, Sendable {
    struct Point: Identifiable, Equatable, Sendable {
        let seconds: TimeInterval
        let millivolts: Double

        var id: TimeInterval { seconds }
    }

    static let pointLimit = 2_000
    let points: [Point]
    let originalCount: Int

    init(measurements: [Point]) {
        originalCount = measurements.count
        let ordered = measurements.sorted { $0.seconds < $1.seconds }
        guard ordered.count > Self.pointLimit else {
            points = ordered
            return
        }

        let interiorCount = ordered.count - 2
        let bucketCount = (Self.pointLimit - 2) / 2
        var reduced = [ordered[0]]
        reduced.reserveCapacity(Self.pointLimit)
        for bucket in 0..<bucketCount {
            let start = 1 + bucket * interiorCount / bucketCount
            let end = 1 + (bucket + 1) * interiorCount / bucketCount
            var lowest = start
            var highest = start
            for index in (start + 1)..<end {
                if ordered[index].millivolts < ordered[lowest].millivolts { lowest = index }
                if ordered[index].millivolts >= ordered[highest].millivolts { highest = index }
            }
            reduced.append(ordered[min(lowest, highest)])
            if lowest != highest { reduced.append(ordered[max(lowest, highest)]) }
        }
        reduced.append(ordered[ordered.count - 1])
        points = reduced
    }
}
