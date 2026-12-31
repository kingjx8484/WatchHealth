import Foundation
import HealthKit

enum MetricFormatter {
    private static let chinese = Locale(identifier: "zh_CN")

    static func number(_ value: Double?, digits: Int = 0) -> String {
        guard let value, value.isFinite else { return "—" }
        let precision = min(15, max(0, digits))
        return value.formatted(.number.precision(.fractionLength(0...precision)).locale(chinese))
    }

    static func change(_ value: Double?, unit: String) -> String {
        guard let value, value.isFinite else { return "基线 —" }
        let displayed = abs(value) < 0.05 ? 0 : value
        return "较基线 " + (displayed > 0 ? "+" : "") + number(displayed, digits: 1) + unit
    }

    static func trendNumber(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        if value == 0 { return "0" }
        let text = number(value, digits: 2)
        guard text == "0" || text == "-0" else { return text }
        return value > 0 ? "不足 0.01" : "大于 -0.01"
    }

    static func medianDifference(_ delta: Double, unit: String) -> String {
        if delta == 0 { return "与本期中位数相同" }
        let direction = delta > 0 ? "高于" : "低于"
        return "\(direction)本期中位数 \(trendNumber(abs(delta))) \(unit)"
    }

    static func recordingEndLabel(start: Date, end: Date, calendar: Calendar = .current) -> String? {
        guard !calendar.isDate(start, inSameDayAs: end) else { return nil }
        return "结束：" + sampleTime(end, includingSeconds: true)
    }

    static func progressValue(_ progress: GoalProgress, digits: Int = 0) -> String {
        guard let value = progress.value else { return "—" }
        let precision = min(15, max(0, digits))
        let text = number(value, digits: precision)
        if value > 0 && text == "0" {
            return "不足" + number(pow(0.1, Double(precision)), digits: precision)
        }
        if value < progress.goal, text == number(progress.goal, digits: precision) {
            return "不足" + text
        }
        return text
    }

    static func activityGoal(_ progress: GoalProgress, unit: String) -> String {
        guard DashboardMath.positive(progress.goal) != nil, !progress.isReference || progress.value != nil else {
            return "\(unit) · 目标 —"
        }
        let label = progress.isReference ? "参考目标 " : "系统目标 "
        return "/ \(label)\(number(progress.goal)) \(unit)"
    }

    static func scoreLabel(_ title: String, score: Int?) -> String {
        guard let score else { return "\(title)，暂未评分" }
        return "\(title)，\(score) 分"
    }

    static func habitReading(_ progress: GoalProgress, unit: String) -> (value: String, spoken: String) {
        guard progress.value != nil else { return ("—", "暂无记录") }
        let value = progressValue(progress, digits: unit == "小时" ? 1 : 0)
        return (value, "\(value)\(unit)")
    }

    static func habitGoal(_ progress: GoalProgress, unit: String, personal: Bool) -> String {
        let label = personal ? "个人目标" : "固定目标"
        return "\(label) \(number(progress.goal, digits: 1))\(unit)"
    }

    static func value(_ value: MetricValue) -> (main: String, detail: String) {
        switch value {
        case .quantity(let number, let unit):
            if unit == .celsius { return wristTemperature(number) }
            let digits: Int
            switch unit {
            case .steps, .floors: digits = 0
            case .metersPerSecond, .kilocalories: digits = 2
            default: digits = 1
            }
            let scaled = unit.displayValue(number)
            if unit == .minutes { return (trendNumber(scaled), unit.displayName) }
            return (Self.number(scaled, digits: digits), unit.displayName)
        case .sleepStage(let stage, let seconds):
            return (sleepStage(stage), duration(seconds))
        case .sleepDuration(let seconds):
            return (duration(seconds), "")
        case .electrocardiogram(let recording):
            return (ecgClassification(recording.classification), "")
        case .recordingCount(let count):
            return (String(count), "次")
        }
    }

    static func wristTemperature(_ value: Double?) -> (main: String, detail: String) {
        guard let value, value.isFinite else { return ("—", MetricUnit.celsius.rawValue) }
        return (value.formatted(.number.precision(.fractionLength(1)).locale(chinese)), MetricUnit.celsius.rawValue)
    }

    static func metricNumber(_ value: Double, unit: MetricUnit) -> String {
        unit == .celsius ? wristTemperature(value).main : trendNumber(value)
    }

    static func metricNumber(_ value: Double, unitName: String) -> String {
        unitName == MetricUnit.celsius.rawValue ? wristTemperature(value).main : trendNumber(value)
    }

    static func summary(_ result: QueryResult<MetricValue>, for metric: HealthMetric) -> String {
        let label: String
        switch metric.source {
        case .quantity(let type, _):
            label = type.aggregationStyle == .cumulative ? "今日累计" : "今日均值"
        case .sleep: label = "零点后睡眠（含小憩）"
        case .electrocardiogram: label = "今日记录"
        }

        switch result {
        case .value(let reading):
            let parts = value(reading)
            return [label, parts.main, parts.detail].filter { !$0.isEmpty }.joined(separator: " ")
        case .empty: return "\(label) —"
        case .failed:
            if case .sleep = metric.source { return "\(label) 汇总失败" }
            return "今日汇总失败"
        }
    }

    static func sampleTime(_ date: Date, includingSeconds: Bool = false) -> String {
        let calendar = Calendar.current
        let clock = Date.FormatStyle().hour().minute().locale(chinese)
        let time = date.formatted(includingSeconds ? clock.second() : clock)
        if calendar.isDateInToday(date) { return "今天 \(time)" }
        if calendar.isDateInYesterday(date) { return "昨天 \(time)" }
        let day = date.formatted(.dateTime.year().month().day().locale(chinese))
        return "\(day) \(time)"
    }

    static func clock(_ date: Date, calendar: Calendar = .current, includingSeconds: Bool = false) -> String {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return "—" }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        guard let hour = parts.hour, let minute = parts.minute else { return "—" }
        if includingSeconds, let second = parts.second { return String(format: "%02ld:%02ld:%02ld", hour, minute, second) }
        return String(format: "%02ld:%02ld", hour, minute)
    }

    static func wholeMinutes(_ seconds: TimeInterval) -> Int? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return Int(exactly: (seconds / 60).rounded(.down))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard let minutes = wholeMinutes(seconds) else { return "—" }
        if seconds == 0 { return "0 分钟" }
        if minutes == 0 { return "不足 1 分钟" }
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remainder) 分"
    }

    static func sleepStage(_ stage: HKCategoryValueSleepAnalysis) -> String {
        switch stage {
        case .inBed: return "在床"
        case .awake: return "清醒"
        case .asleepUnspecified: return "睡着（未分期）"
        case .asleepCore: return "核心睡眠"
        case .asleepDeep: return "深度睡眠"
        case .asleepREM: return "快速眼动"
        @unknown default: return "未知阶段"
        }
    }

    static func ecgHeartRate(_ recording: HKElectrocardiogram) -> String {
        let unit = MetricUnit.perMinute.healthKitUnit
        guard let rate = recording.averageHeartRate, rate.is(compatibleWith: unit) else { return "暂无数据" }
        let parts = value(.quantity(rate.doubleValue(for: unit), .perMinute))
        return "\(parts.main) \(parts.detail)"
    }

    static func ecgClassification(_ classification: HKElectrocardiogram.Classification) -> String {
        switch classification {
        case .sinusRhythm: return "窦性心律"
        case .atrialFibrillation: return "房颤迹象"
        case .inconclusiveHighHeartRate: return "心率高，无法分类"
        case .inconclusiveLowHeartRate: return "心率低，无法分类"
        case .inconclusivePoorReading: return "记录质量不佳"
        case .inconclusiveOther: return "无法分类"
        case .notSet: return "未分类"
        case .unrecognized: return "未识别"
        @unknown default: return "未知分类"
        }
    }
}
