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

    static func clock(_ date: Date, calendar: Calendar, showZone: Bool, seconds: Bool = false) -> String {
        let time = MetricFormatter.clock(date, calendar: calendar, includingSeconds: seconds)
        guard showZone else { return time }
        let offset = calendar.timeZone.secondsFromGMT(for: date) / 60
        let amount = String(format: "%02ld:%02ld", abs(offset) / 60, abs(offset) % 60)
        return time + "（UTC\(offset < 0 ? "-" : "+")\(amount)）"
    }

    struct TimelineRow: Identifiable {
        let start: Date
        let end: Date
        let stage: HKCategoryValueSleepAnalysis?
        fileprivate let calendar: Calendar
        fileprivate let firstStart: Date
        fileprivate let showZone: Bool
        var id: Date { start }
        var title: String { stage.map { MetricFormatter.sleepStage($0) } ?? "无记录间隔" }
        var timeLabel: String {
            let seconds = end.timeIntervalSince(start) < 60 || calendar.component(.second, from: start) != 0
                || calendar.component(.second, from: end) != 0
            return clock(start, seconds: seconds) + " 至 " + clock(end, seconds: seconds)
        }

        private func clock(_ date: Date, seconds: Bool) -> String {
            let prefix = calendar.isDate(firstStart, inSameDayAs: date) ? "" : "次日 "
            return prefix + SleepSummary.clock(date, calendar: calendar, showZone: showZone, seconds: seconds)
        }

        var durationLabel: String {
            let seconds = end.timeIntervalSince(start)
            guard seconds >= 1 else { return "不足 1 秒" }
            let remainder = Int(seconds.truncatingRemainder(dividingBy: 60))
            if seconds < 60 { return "\(remainder) 秒" }
            return MetricFormatter.duration(seconds) + (remainder == 0 ? "" : " \(remainder) 秒")
        }
    }

    func timelineRows(calendar: Calendar) -> [TimelineRow] {
        guard let first = segments.first, let last = segments.last else { return [] }
        let zone = calendar.timeZone
        let showZone = zone.secondsFromGMT(for: first.start) != zone.secondsFromGMT(for: last.end)
        func row(_ start: Date, _ end: Date, _ stage: HKCategoryValueSleepAnalysis?) -> TimelineRow {
            TimelineRow(start: start, end: end, stage: stage, calendar: calendar, firstStart: first.start, showZone: showZone)
        }
        var rows: [TimelineRow] = []
        rows.reserveCapacity(segments.count)
        for segment in segments {
            if let end = rows.last?.end, end < segment.start { rows.append(row(end, segment.start, nil)) }
            rows.append(row(segment.start, segment.end, segment.stage))
        }
        return rows
    }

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
    private let stageDurations: [HKCategoryValueSleepAnalysis: TimeInterval]
    let hasUnstagedSleep: Bool
    let hasAwakeStage: Bool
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

    var timelineDescription: String {
        if hasUnstagedSleep && recordedSleepDuration == nil { return SleepMode.night.emptyMessage(hasUnstagedSleep: true) }
        guard !segments.isEmpty else { return "暂无可读的睡眠分期" }
        guard let duration = recordedSleepDuration else { return "仅有清醒分期，无法计算实际睡眠时长" }
        return "共 \(segments.count) 段，实际睡眠 \(MetricFormatter.duration(duration))"
    }

    func duration(for stage: HKCategoryValueSleepAnalysis) -> TimeInterval {
        stageDurations[stage] ?? 0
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
            hasAwakeStage = false
            self.segments = []
            stageDurations = [:]
            return
        }
        let overlapping = segments.filter { segment in
            segment.isValid && segment.start < interval.end && segment.end > interval.start
        }
        hasUnstagedSleep = overlapping.contains { $0.stage == .asleepUnspecified }
        let merged = Self.mergeOverlaps(overlapping.filter { Self.stages.contains($0.stage) }, within: interval)
        hasAwakeStage = merged.contains { $0.stage == .awake }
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
        var totals: [HKCategoryValueSleepAnalysis: TimeInterval] = [:]
        for segment in self.segments { totals[segment.stage, default: 0] += segment.duration }
        stageDurations = totals
        if let first = self.segments.first, first.isStagedSleep, first.start == interval.start {
            clippedStart = overlapping.contains { $0.isStagedSleep && $0.start < interval.start }
        }
        if let last = self.segments.last, last.isStagedSleep, last.end == interval.end {
            clippedEnd = overlapping.contains { $0.isStagedSleep && $0.end > interval.end }
        }
        if let now, let lastSleep = self.segments.last(where: { $0.isStagedSleep }) {
            isOngoing = overlapping.contains {
                $0.isStagedSleep && $0.start < lastSleep.end && $0.end > max(now, interval.end)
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
