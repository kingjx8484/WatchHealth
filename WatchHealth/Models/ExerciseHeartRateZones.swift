import Foundation

struct ExerciseWindows: Sendable {
    let intervals: [DateInterval]
    let span: DateInterval

    static func dayInterval(for day: Date, through now: Date, calendar: Calendar) -> DateInterval? {
        guard day.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite,
              let local = calendar.dateInterval(of: .day, for: day), local.start == day, day < now else { return nil }
        return DateInterval(start: day, end: min(local.end, now))
    }

    init?(samples: [TimedReading], within day: DateInterval) {
        let windows = samples.compactMap { sample -> DateInterval? in
            guard let minutes = DashboardMath.positive(sample.value), let end = sample.endDate,
                  sample.date.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite,
                  end.timeIntervalSince(sample.date) / 60 <= minutes else { return nil }
            let start = max(day.start, sample.date)
            let stop = min(day.end, end)
            return start < stop ? DateInterval(start: start, end: stop) : nil
        }.sorted { $0.start < $1.start }
        var merged: [DateInterval] = []
        for window in windows {
            if let last = merged.last, window.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, window.end))
            } else {
                merged.append(window)
            }
        }
        guard let first = merged.first, let last = merged.last else { return nil }
        intervals = merged
        span = DateInterval(start: first.start, end: last.end)
    }
}

struct ExerciseHeartRateZones: Sendable {
    enum Zone: String, CaseIterable, Sendable {
        case first = "低于 60%"
        case second = "60% 至不足 70%"
        case third = "70% 至不足 80%"
        case fourth = "80% 至不足 90%"
        case fifth = "90% 及以上"

        init(rate: Double, peak: Double) {
            if rate < peak * 6 / 10 { self = .first }
            else if rate < peak * 7 / 10 { self = .second }
            else if rate < peak * 8 / 10 { self = .third }
            else if rate < peak * 9 / 10 { self = .fourth }
            else { self = .fifth }
        }
    }

    static let maximumGap: TimeInterval = 60
    let peak: Double
    private let durations: [Zone: TimeInterval]
    var coveredSeconds: TimeInterval { durations.values.reduce(0, +) }

    func seconds(in zone: Zone) -> TimeInterval { durations[zone] ?? 0 }

    private static func orderedSamples(_ heartRates: [TimedReading]) -> [TimedReading] {
        var byStart: [Date: TimedReading] = [:]
        for sample in heartRates {
            let end = sample.endDate ?? sample.date
            guard sample.date.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite,
                  end >= sample.date, DashboardMath.positive(sample.value) != nil,
                  sample.value <= Double.greatestFiniteMagnitude / 10 else { continue }
            if let previous = byStart[sample.date] {
                let previousEnd = previous.endDate ?? previous.date
                if previousEnd > end || (previousEnd == end && previous.value >= sample.value) { continue }
            }
            byStart[sample.date] = sample
        }
        return byStart.values.sorted { $0.date < $1.date }
    }

    init?(windows: ExerciseWindows, heartRates: [TimedReading]) {
        let samples = Self.orderedSamples(heartRates)
        var index = 0
        var active: [(rate: Double, end: Date)] = []
        var segments: [(rate: Double, seconds: TimeInterval)] = []
        var highest = 0.0
        for window in windows.intervals {
            var cursor = window.start
            while cursor < window.end {
                while index < samples.count, samples[index].date <= cursor {
                    let sample = samples[index]
                    index += 1
                    if let end = sample.endDate, end > sample.date {
                        if end > cursor { active.append((sample.value, end)) }
                    } else if sample.date >= window.start, index < samples.count {
                        let next = samples[index]
                        guard next.date < window.end,
                              next.date.timeIntervalSince(sample.date) <= Self.maximumGap else { continue }
                        active.append((sample.value, next.date))
                        highest = max(highest, next.value)
                    }
                }
                while let latest = active.last, latest.end <= cursor { active.removeLast() }
                let boundary = index < samples.count ? min(samples[index].date, window.end) : window.end
                guard let latest = active.last else {
                    cursor = boundary
                    continue
                }
                let stop = min(latest.end, boundary)
                highest = max(highest, latest.rate)
                segments.append((latest.rate, stop.timeIntervalSince(cursor)))
                cursor = stop
            }
        }
        guard !segments.isEmpty else { return nil }
        peak = highest
        var totals: [Zone: TimeInterval] = [:]
        for segment in segments {
            let zone = Zone(rate: segment.rate, peak: highest)
            totals[zone, default: 0] += segment.seconds
        }
        durations = totals
    }
}
