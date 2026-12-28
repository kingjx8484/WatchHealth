import Foundation
import HealthKit

extension GoalChange {
    typealias SelectedNight = (day: Date, data: SleepData?)

    var explanation: String {
        switch setting {
        case .cup: return "与“今日”喝水卡共用下一杯容量。已记的每笔毫升数和每日喝水目标不变，手表单独记住档位。"
        case .sleep: return "睡眠债、睡眠参考分和今日习惯按新目标重算。历史睡眠也按当前目标回算，实际睡眠时长不变。"
        case .exercise: return "这里按今日习惯预览，优先使用活动圆环汇总。分析页按每日累计锻炼时间判断。两处都按新目标重算，不改变系统活动圆环目标。"
        case .steps, .daylight, .water: return ""
        }
    }

    func waterImpact(counts: CheckIns?) -> String {
        guard let counts else { return "今日喝水记录读取失败。下一杯：\(original[.cup]) → \(preview[.cup]) 毫升" }
        let amount = MetricFormatter.number(counts.water(using: original).value)
        return "今天已记 \(counts.cups) 杯，共 \(amount) 毫升。下一杯：\(original[.cup]) → \(preview[.cup]) 毫升"
    }

    func healthImpact(readings: TodayReadings, access: HealthAccess, pending: Set<String>,
                      at now: Date, calendar: Calendar, isRefreshing: Bool = false, selectedNight: SelectedNight? = nil) -> [String] {
        switch access {
        case .checking: return ["正在检查健康数据读取权限。"]
        case .failed: return ["权限检查失败，暂时无法预览读数。"]
        case .unavailable: return ["此设备无法读取健康数据。"]
        case .needsRequest: return ["健康记录待授权，暂时无法预览读数。"]
        case .requested: break
        }
        let today = DashboardDay(at: now, calendar: calendar)
        guard readings.day == today else { return ["正在更新今天的记录…"] }
        if setting == .exercise {
            return [exerciseImpact(readings: readings, pending: pending, isRefreshing: isRefreshing)]
        }
        guard setting == .sleep else { return [] }
        if pending.contains(HealthMetric.sleep.id) { return ["睡眠记录待授权，暂时无法预览。"] }
        if let selectedNight {
            return sleepImpact(data: selectedNight.data, through: selectedNight.day, today: today.start, calendar: calendar)
        }
        guard let dashboard = readings.dashboard else { return ["正在读取夜间睡眠记录…"] }
        if dashboard.failedRecovery.contains(HealthMetric.sleep.id) { return ["夜间睡眠读取失败，请返回后下拉重试。"] }
        let data = SleepData(summaries: dashboard.recovery.recentSleep)
        return sleepImpact(data: data, through: today.start, today: today.start, calendar: calendar)
    }

    private func exerciseImpact(readings: TodayReadings, pending: Set<String>, isRefreshing: Bool) -> String {
        let exerciseID = HKQuantityTypeIdentifier.appleExerciseTime.rawValue
        let summaryID = HKObjectType.activitySummaryType().identifier
        let loading = "正在读取今日锻炼记录…"
        guard pending.contains(summaryID) || readings.dashboard != nil else { return loading }
        let activity: ActivityReadings? = pending.contains(summaryID) ? nil : readings.dashboard?.activity
        let snapshot: MetricSnapshot? = pending.contains(exerciseID) ? nil : readings.snapshots[exerciseID]
        let minutes: Double? = snapshot == nil ? nil : readings.today(.appleExerciseTime)
        let rings = (activity ?? ActivityReadings()).rings(energy: nil, exercise: minutes)
        guard let value = rings.exercise.value else {
            if isRefreshing && snapshot == nil && !pending.contains(exerciseID) { return loading }
            if activity?.summaryFailed == true || snapshot?.today.didFail == true {
                return "今日锻炼读取失败，请返回后下拉重试。"
            }
            if pending.contains(exerciseID) || pending.contains(summaryID) { return "锻炼或活动圆环记录待授权。" }
            return "今天暂无可读的锻炼记录，暂不判断是否达标。"
        }
        let before = GoalProgress(value, goal: original.habits.exerciseMinutes)
        let after = GoalProgress(value, goal: preview.habits.exerciseMinutes)
        let next = !after.achieved && (before.achieved || after.goal < before.goal) ? after : before
        let amount = MetricFormatter.progressValue(next, digits: 2)
        return "今天截至读取时已锻炼 \(amount) 分钟：\(before.achieved ? "已达标" : "未达标") → \(after.achieved ? "已达标" : "未达标")"
    }

    func sleepImpact(data: SleepData?, through day: Date, today: Date, calendar: Calendar) -> [String] {
        if data?.mode == .nap { return ["小憩不计入夜间睡眠债和参考分。"] }
        if data?.stages?.summary.isOngoing == true { return ["睡眠仍在记录，结束后再计算睡眠债和参考分。"] }
        let before = data?.debt(goal: original.sleep)
        let after = data?.debt(goal: preview.sleep)
        let summary = SleepDebtSummary(debt: before, through: day, today: today, calendar: calendar)
        var lines = [summary.coverage]
        if let excluded = summary.excluded { lines.append(excluded) }
        if let before, let after {
            lines.append("待补时长：\(before.missingLabel) → \(after.missingLabel)")
        } else {
            lines.append("近 \(SleepDebt.windowNights) 晚暂无可计入的分期，无法估算睡眠债。")
        }
        if let previous = data?.score(goal: original.sleep, calendar: calendar),
           let proposed = data?.score(goal: preview.sleep, calendar: calendar) {
            lines.append("该起床日的睡眠参考分：\(previous.total) → \(proposed.total) 分")
            if let note = data?.stages?.clippedBedtimeNote { lines.append(note) }
        } else {
            lines.append("该起床日暂无可评分的睡眠分期。")
        }
        return lines
    }
}
