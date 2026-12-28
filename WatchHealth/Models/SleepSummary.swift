import Foundation
import HealthKit

struct SleepSummary: Identifiable, Sendable {
    struct Segment: Identifiable, Sendable {
        let stage: HKCategoryValueSleepAnalysis
        let start: Date
        var end: Date

        var id: Date { start }
        var duration: TimeInterval { end.timeIntervalSince(start) }
        var isValid: Bool {
            start.timeIntervalSinceReferenceDate.isFinite && end.timeIntervalSinceReferenceDate.isFinite
                && duration.isFinite && start < end
        }

        var isStagedSleep: Bool { stage != .awake && SleepSummary.stages.contains(stage) }
    }

    static let stages: [HKCategoryValueSleepAnalysis] = [.awake, .asleepREM, .asleepCore, .asleepDeep]

    static func windows(at now: Date, count: Int, calendar: Calendar) -> [DateInterval] {
        guard now.timeIntervalSinceReferenceDate.isFinite, count > 0 else { return [] }
        var wakeDay = calendar.startOfDay(for: now)
        var windows: [DateInterval] = []
        for _ in 0..<count {
            let previousDay = calendar.startOfDay(for: wakeDay.addingTimeInterval(-1))
            guard previousDay < wakeDay,
                  let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: previousDay),
                  let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: wakeDay),
                  evening < min(noon, now) else { return [] }
            windows.append(DateInterval(start: evening, end: min(noon, now)))
            wakeDay = previousDay
        }
        return windows
    }

    let endDate: Date
    let segments: [Segment]
    let hasUnstagedSleep: Bool
    private(set) var clippedStart = false
    private(set) var clippedEnd = false
    private(set) var isOngoing = false

    var boundaryNote: String? {
        if isOngoing { return "睡眠仍在记录，仅暂算当前统计时段内的时长。" }
        if clippedStart || clippedEnd { return "跨时段睡眠只显示本时段内的部分，截点不代表入睡或醒来。" }
        return nil
    }

    var id: Date { endDate }
    var asleepDuration: TimeInterval {
        duration(for: .asleepCore) + duration(for: .asleepDeep) + duration(for: .asleepREM)
    }
    var recordedSleepDuration: TimeInterval? { DashboardMath.positive(asleepDuration) }
    var totalDuration: TimeInterval { asleepDuration + duration(for: .awake) }

    func duration(for stage: HKCategoryValueSleepAnalysis) -> TimeInterval {
        segments.reduce(0) { total, segment in
            total + (segment.stage == stage ? segment.duration : 0)
        }
    }

    init(samples: [HKSample], within interval: DateInterval) {
        self.init(segments: Self.segments(from: samples), within: interval)
    }

    static func segments(from samples: [HKSample]) -> [Segment] {
        samples.compactMap { sample -> Segment? in
            guard let category = sample as? HKCategorySample,
                  let stage = HKCategoryValueSleepAnalysis(rawValue: category.value) else { return nil }
            return Segment(stage: stage, start: sample.startDate, end: sample.endDate)
        }
    }

    static func firstSleepStart(in segments: [Segment], before now: Date) -> Date? {
        segments.lazy.filter {
            $0.isValid && $0.start < now && ($0.isStagedSleep || $0.stage == .asleepUnspecified)
        }.map(\.start).min()
    }

    init(segments: [Segment], within interval: DateInterval, forNap: Bool = false, asOf now: Date? = nil) {
        endDate = interval.end
        guard interval.duration.isFinite, interval.duration > 0,
              interval.start.timeIntervalSinceReferenceDate.isFinite, interval.end.timeIntervalSinceReferenceDate.isFinite else {
            hasUnstagedSleep = false
            self.segments = []
            return
        }
        let overlapping = segments.filter { segment in
            segment.isValid && segment.start < interval.end && segment.end > interval.start
        }
        hasUnstagedSleep = overlapping.contains { $0.stage == .asleepUnspecified }
        let merged = Self.mergeOverlaps(overlapping.filter { Self.stages.contains($0.stage) }, within: interval)
        if forNap {
            self.segments = merged.indices.compactMap { index in
                let segment = merged[index]
                guard segment.stage == .awake else { return segment }
                guard index > 0, index + 1 < merged.count,
                      merged[index - 1].end == segment.start, segment.end == merged[index + 1].start else { return nil }
                return segment
            }
        } else {
            self.segments = merged
        }
        if let first = self.segments.first, first.isStagedSleep, first.start == interval.start {
            clippedStart = overlapping.contains { $0.isStagedSleep && $0.start < interval.start }
        }
        if let last = self.segments.last, last.isStagedSleep, last.end == interval.end {
            clippedEnd = overlapping.contains { $0.isStagedSleep && $0.end > interval.end }
            if let now, clippedEnd {
                isOngoing = overlapping.contains { $0.isStagedSleep && $0.end > now }
            }
        }
    }

    private static func mergeOverlaps(_ candidates: [Segment], within interval: DateInterval) -> [Segment] {
        func preferred(_ first: Segment, _ second: Segment) -> Bool {
            if first.stage != second.stage {
                if first.stage == .awake { return true }
                if second.stage == .awake { return false }
            }
            if first.duration != second.duration { return first.duration < second.duration }
            return first.stage.rawValue < second.stage.rawValue
        }
        let sorted = candidates.sorted { $0.start < $1.start }
        let boundaries = Set(candidates.flatMap { [max($0.start, interval.start), min($0.end, interval.end)] }).sorted()
        var index = 0
        var active: [Segment] = []
        var merged: [Segment] = []
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            active.removeAll { $0.end <= start }
            while index < sorted.count, sorted[index].start <= start {
                active.append(sorted[index])
                index += 1
            }
            guard let winner = active.min(by: preferred) else { continue }
            if let last = merged.last, last.stage == winner.stage, last.end == start {
                merged[merged.count - 1].end = end
            } else {
                merged.append(Segment(stage: winner.stage, start: start, end: end))
            }
        }
        return merged
    }
}
