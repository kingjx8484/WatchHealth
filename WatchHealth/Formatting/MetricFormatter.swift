import Foundation
import HealthKit

enum MetricFormatter {
    private static let chinese = Locale(identifier: "zh_CN")

    static func value(_ value: MetricValue) -> (main: String, detail: String) {
        switch value {
        case .quantity(let number, let unit):
            let digits: Int
            switch unit {
            case .steps, .floors: digits = 0
            case .celsius, .metersPerSecond, .kilocalories: digits = 2
            default: digits = 1
            }
            let scaled = unit.displayValue(number)
            let text = scaled.formatted(.number.precision(.fractionLength(0...digits)).locale(chinese))
            return (text, unit.rawValue)
        case .sleepStage(let stage, let seconds):
            return (sleepStage(stage), duration(seconds))
        case .sleepDuration(let seconds):
            return (duration(seconds), "")
        case .electrocardiogram(let recording):
            return (ecgClassification(recording.classification), "")
        case .cachedECG(let classification):
            return (ecgClassification(classification), "")
        case .recordingCount(let count):
            return (String(count), "次")
        }
    }

    static func summary(_ result: QueryResult<MetricValue>, for metric: HealthMetric) -> String {
        let label: String
        switch metric.source {
        case .quantity(let type, _):
            label = type.aggregationStyle == .cumulative ? "今日累计" : "今日均值"
        case .sleep: label = "今日睡眠"
        case .electrocardiogram: label = "今日记录"
        }

        switch result {
        case .value(let reading):
            let parts = value(reading)
            return [label, parts.main, parts.detail].filter { !$0.isEmpty }.joined(separator: " ")
        case .empty: return "\(label) —"
        case .failed: return "今日汇总失败"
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

    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0,
              let minutes = Int(exactly: (seconds / 60).rounded(.down)) else { return "—" }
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
        case .asleepREM: return "REM"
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
