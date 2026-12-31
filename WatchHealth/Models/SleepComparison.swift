import Foundation
import HealthKit

extension SleepData {
    func comparisonNight(on day: Date, calendar: Calendar) -> SleepData? {
        guard let night = nightSummaries.first(where: { calendar.isDate($0.endDate, inSameDayAs: day) }) else { return nil }
        return SleepData(summaries: [night])
    }
}

struct SleepComparison {
    struct Row: Identifiable {
        let title: String
        let selected: Double?
        let reference: Double?
        let difference: Double?
        let unit: String?
        let selectedMissing: String
        let referenceMissing: String
        var id: String { title }

        var selectedLabel: String { selected.map { label($0) } ?? selectedMissing }
        var referenceLabel: String { reference.map { label($0) } ?? referenceMissing }

        private func label(_ value: Double, delta: Bool = false) -> String {
            guard let unit else { return MetricFormatter.duration(value) }
            let number = MetricFormatter.metricNumber(value, unitName: unit)
            if unit == MetricUnit.percent.displayName { return number + (delta ? " 个百分点" : "%") }
            return "\(number) \(unit)"
        }

        var differenceLabel: String {
            guard let difference else { return "—" }
            if difference == 0 { return "相同" }
            return (difference > 0 ? "+" : "−") + label(abs(difference), delta: true)
        }
    }

    let selectedNote: String?
    let referenceNote: String?
    let rows: [Row]
    let shareRows: [Row]
    let vitalRows: [Row]

    static func referenceDay(_ chosen: Date?, selected: Date, range: ClosedRange<Date>, calendar: Calendar) -> Date? {
        let wakeDay = calendar.startOfDay(for: selected)
        let candidate = chosen ?? wakeDay.addingTimeInterval(-1)
        guard candidate.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let day = calendar.startOfDay(for: candidate)
        return range.contains(day) && day != wakeDay ? day : nil
    }

    init(selected: QueryResult<SleepData>, reference: QueryResult<SleepData>, goal: SleepGoal, calendar: Calendar,
         vitals: SleepVitals? = nil) {
        func note(_ result: QueryResult<SleepData>) -> String? {
            if result.didFail { return "睡眠读取失败，请返回睡眠页下拉重试。" }
            if let stages = result.payload?.stages {
                if stages.summary.isOngoing { return "仍在记录，仅列暂算值，结束后再比较。" }
                return stages.clippedBedtimeNote ?? stages.summary.boundaryNote
            }
            if result.payload?.hasUnstagedSleep == true { return SleepMode.night.emptyMessage(hasUnstagedSleep: true) }
            if result.payload?.awakeOnly == true { return "仅有清醒分期。" }
            return SleepMode.night.emptyMessage(hasUnstagedSleep: false)
        }
        selectedNote = note(selected)
        referenceNote = note(reference)
        let first = selected.payload?.stages
        let second = reference.payload?.stages
        let finished = first?.summary.isOngoing == false && second?.summary.isOngoing == false
        func row(_ title: String, _ left: Double?, _ right: Double?, unit: String? = nil,
                 selectedMissing: String = "—", referenceMissing: String = "—") -> Row {
            let difference: Double?
            if finished, let left, let right { difference = left - right } else { difference = nil }
            return Row(title: title, selected: left, reference: right, difference: difference, unit: unit,
                       selectedMissing: selectedMissing, referenceMissing: referenceMissing)
        }
        var measures = [row("实际睡眠", first?.summary.recordedSleepDuration, second?.summary.recordedSleepDuration)]
        var shares: [Row] = []
        for stage in SleepSummary.stages {
            let title = MetricFormatter.sleepStage(stage)
            let left = first?.portions.first { $0.stage == stage && $0.seconds > 0 }
            let right = second?.portions.first { $0.stage == stage && $0.seconds > 0 }
            measures.append(row(title, left?.seconds, right?.seconds))
            shares.append(row(title, left.map { Double($0.displayPercent) }, right.map { Double($0.displayPercent) },
                              unit: MetricUnit.percent.displayName))
        }
        shareRows = shares
        measures.append(row("醒来次数", first.map { Double($0.awakenings) }, second.map { Double($0.awakenings) }, unit: "次"))
        let selectedScore = selected.payload?.score(goal: goal, calendar: calendar)
        let referenceScore = reference.payload?.score(goal: goal, calendar: calendar)
        measures.append(row("睡眠参考分", selectedScore.map { Double($0.total) }, referenceScore.map { Double($0.total) }, unit: "分"))
        rows = measures

        guard let vitals else { vitalRows = []; return }
        func reading(_ vital: SleepVital, _ stages: SleepStages?) -> (value: Double?, missing: String) {
            guard let stages else { return (nil, "—") }
            guard let values = vitals.medians(for: stages.summary) else { return (nil, "未覆盖") }
            if vitals.pending.contains(vital) { return (nil, "待授权") }
            if vitals.failed.contains(vital) { return (nil, "读取失败") }
            return (values[vital], "无记录")
        }
        vitalRows = SleepVital.allCases.map { vital in
            let left = reading(vital, first)
            let right = reading(vital, second)
            return row(vital.rawValue, left.value, right.value, unit: vital.unit.displayName,
                       selectedMissing: left.missing, referenceMissing: right.missing)
        }
    }
}
