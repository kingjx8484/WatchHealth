import Foundation
import HealthKit

struct SleepWeek {
    struct Night: Identifiable {
        let day: Date
        let seconds: TimeInterval?
        let isOngoing: Bool
        let isClipped: Bool
        let portions: [SleepStages.Portion]
        var id: Date { day }

        var durationLabel: String? { seconds.map { MetricFormatter.duration($0) } }
        var statusLabel: String? {
            if isOngoing { return "暂计" }
            return isClipped ? "仅计时段内" : nil
        }

        func canOpen(in range: ClosedRange<Date>?) -> Bool {
            seconds != nil && range?.contains(day) == true
        }

        func readingLabel(showShares: Bool) -> String {
            guard let durationLabel else { return "暂无可统计的睡眠时长" }
            let prefix = isOngoing ? "仍在记录，暂计" : (isClipped ? "仅计统计时段内的睡眠，" : "实际睡眠")
            let duration = prefix + durationLabel
            guard showShares else { return duration }
            let shares = portions.map { "\(MetricFormatter.sleepStage($0.stage))\($0.displayPercent)%" }
            return ([duration] + shares).joined(separator: "，")
        }
    }

    let nights: [Night]
    let longest: TimeInterval?

    init?(data: SleepData, through day: Date, calendar: Calendar) {
        guard data.mode == .night else { return nil }
        let windows = SleepSummary.windows(at: day, count: 7, calendar: calendar)
        guard windows.count == 7 else { return nil }
        nights = windows.map { window in
            let wakeDay = calendar.startOfDay(for: window.end)
            let stages = data.comparisonNight(on: wakeDay, calendar: calendar)?.stages
            let summary = stages?.summary
            return Night(day: wakeDay, seconds: summary?.recordedSleepDuration,
                         isOngoing: summary?.isOngoing == true,
                         isClipped: summary?.clippedStart == true || summary?.clippedEnd == true,
                         portions: stages?.portions.filter { $0.seconds > 0 } ?? [])
        }
        longest = nights.compactMap(\.seconds).max()
    }

    func durationFraction(for night: Night) -> Double? {
        guard let seconds = night.seconds, let longest else { return nil }
        return DashboardMath.fraction(seconds, of: longest)
    }
}
