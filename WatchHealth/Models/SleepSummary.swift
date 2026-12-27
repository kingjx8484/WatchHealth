import Foundation
import HealthKit

struct SleepSummary: Identifiable, Sendable {
    struct Segment: Identifiable, Sendable {
        let stage: HKCategoryValueSleepAnalysis
        let start: Date
        var end: Date

        var id: Date { start }
        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    static let stages: [HKCategoryValueSleepAnalysis] = [.awake, .asleepREM, .asleepCore, .asleepDeep]

    let endDate: Date
    let segments: [Segment]

    var id: Date { endDate }
    var asleepDuration: TimeInterval {
        duration(for: .asleepCore) + duration(for: .asleepDeep) + duration(for: .asleepREM)
    }
    var totalDuration: TimeInterval { asleepDuration + duration(for: .awake) }

    func duration(for stage: HKCategoryValueSleepAnalysis) -> TimeInterval {
        segments.reduce(0) { total, segment in
            total + (segment.stage == stage ? segment.duration : 0)
        }
    }

    init(samples: [HKSample], within interval: DateInterval) {
        let stages = samples.compactMap { sample -> Segment? in
            guard let category = sample as? HKCategorySample,
                  let stage = HKCategoryValueSleepAnalysis(rawValue: category.value) else { return nil }
            return Segment(stage: stage, start: sample.startDate, end: sample.endDate)
        }
        self.init(segments: stages, within: interval)
    }

    init(segments: [Segment], within interval: DateInterval) {
        endDate = interval.end
        let candidates = segments.compactMap { segment -> Segment? in
            guard Self.stages.contains(segment.stage) else { return nil }
            let start = max(segment.start, interval.start)
            let end = min(segment.end, interval.end)
            guard start < end else { return nil }
            return Segment(stage: segment.stage, start: start, end: end)
        }
        self.segments = Self.mergeOverlaps(candidates)
    }

    private static func mergeOverlaps(_ candidates: [Segment]) -> [Segment] {
        let prioritized = candidates.sorted { first, second in
            if first.stage != second.stage {
                if first.stage == .awake { return true }
                if second.stage == .awake { return false }
            }
            if first.duration != second.duration { return first.duration < second.duration }
            return first.stage.rawValue < second.stage.rawValue
        }
        let boundaries = Set(candidates.flatMap { [$0.start, $0.end] }).sorted()
        var merged: [Segment] = []
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            guard let active = prioritized.first(where: { $0.start <= start && $0.end >= end }) else {
                continue
            }
            if let last = merged.last, last.stage == active.stage, last.end == start {
                merged[merged.count - 1].end = end
            } else {
                merged.append(Segment(stage: active.stage, start: start, end: end))
            }
        }
        return merged
    }
}
