import Foundation
import HealthKit

struct TodayReadings {
    private(set) var day: DashboardDay?
    var dashboard: Dashboard?
    var snapshots: [String: MetricSnapshot] = [:]

    func needsDayRefresh(for current: DashboardDay) -> Bool {
        guard let day else { return false }
        return day != current
    }

    func visible(for current: DashboardDay, access: HealthAccess) -> TodayReadings {
        access == .requested && day == current ? self : TodayReadings()
    }

    mutating func prepare(for newDay: DashboardDay, access: HealthAccess) {
        dashboard = nil
        snapshots.removeAll()
        day = access == .requested ? newDay : nil
    }

    func accepts(_ version: Int, current: Int, access: HealthAccess, today: DashboardDay) -> Bool {
        access == .requested && version == current && day == today
    }

    var readableCount: Int {
        let count = snapshots.values.reduce(0) { $0 + ($1.hasReadableData ? 1 : 0) }
        return count + (dashboard?.activity.readableTypeCount ?? 0)
    }

    var hasReadFailures: Bool {
        snapshots.values.contains { $0.latest.didFail || $0.today.didFail }
            || dashboard?.activity.failed == true || dashboard?.failedHistory.isEmpty == false
            || dashboard?.failedRecovery.isEmpty == false
    }

    var hasReadableContent: Bool {
        if snapshots.values.contains(where: \.hasReadableData) { return true }
        guard let dashboard else { return false }
        if dashboard.activity.readableTypeCount > 0 { return true }
        let report = dashboard.recovery
        return report.night.seconds != nil || report.night.hasUnstagedSleep || report.night.hasAwakeStage
            || report.sleepBaselineSeconds != nil || report.baselineDays > 0 || report.pulseBaselineDays > 0
            || dashboard.history.values.contains { $0.hasWeekData || $0.baseline != nil }
    }

    mutating func replace(_ snapshot: MetricSnapshot, for identifier: String) -> Bool {
        let previous = snapshots.updateValue(snapshot, forKey: identifier)
        let lostReading = previous.map { snapshot.lostReadings(since: $0) } ?? false
        if lostReading { dashboard = nil }
        return lostReading
    }

    func today(_ identifier: HKQuantityTypeIdentifier) -> Double? {
        guard let snapshot = snapshots[identifier.rawValue],
              case .value(.quantity(let value, _)) = snapshot.today else { return nil }
        return DashboardMath.nonnegative(value)
    }

    func activityRings(pending: Set<String>) -> ActivityRings {
        let source = dashboard?.activity ?? ActivityReadings()
        let summaryUnavailable = source.summaryFailed || pending.contains(HKObjectType.activitySummaryType().identifier)
        var activity = summaryUnavailable ? ActivityReadings() : source
        if source.standFromSamples {
            let blocked = source.standFailed || pending.contains(HKCategoryTypeIdentifier.appleStandHour.rawValue)
            activity.hours = blocked ? nil : source.hours
        }
        let energy = pending.contains(HKQuantityTypeIdentifier.activeEnergyBurned.rawValue) ? nil : today(.activeEnergyBurned)
        let exercise = pending.contains(HKQuantityTypeIdentifier.appleExerciseTime.rawValue) ? nil : today(.appleExerciseTime)
        return activity.rings(energy: energy, exercise: exercise)
    }
}

extension WatchActivity {
    init?(rings: ActivityRings) {
        let hasReference = [rings.move, rings.exercise, rings.stand].contains { $0.value != nil && $0.isReference }
        let value = rings.move.value
        let rounded = value.flatMap { Int(exactly: $0.rounded()) }
        self.init(move: rings.move.fraction, exercise: rings.exercise.fraction, stand: rings.stand.fraction,
                  moveValue: rounded, usesMoveTime: rings.usesMoveTime, hasReference: hasReference,
                  moveBelowUnit: (value ?? 0) > 0 && rounded == 0 ? true : nil)
        guard isValid else { return nil }
    }
}

extension WatchNightBand {
    init(_ status: VitalComparison.Status?) {
        switch status {
        case .below: self = .below
        case .within: self = .within
        case .above: self = .above
        case .none: self = .unavailable
        }
    }
}

extension WatchSnapshot {
    static func clear(for access: HealthAccess, at now: Date) -> WatchSnapshot {
        switch access {
        case .needsRequest: return .clear(at: now, reason: "pending")
        case .unavailable: return .clear(at: now, reason: "unavailable")
        case .failed: return .clear(at: now, reason: "failed")
        case .checking, .requested: return .clear(at: now)
        }
    }

    init?(readings: TodayReadings, access: HealthAccess, at now: Date, calendar: Calendar = .current,
          goals: DailyGoals = DailyGoals(), pending: Set<String> = []) {
        let day = DashboardDay(at: now, calendar: calendar)
        let visible = readings.visible(for: day, access: access)
        guard let dashboard = visible.dashboard,
              visible.snapshots[HKQuantityTypeIdentifier.restingHeartRate.rawValue] != nil,
              visible.snapshots[HKQuantityTypeIdentifier.stepCount.rawValue] != nil else { return nil }
        let cards = TodayCards(readings: visible, day: day, access: access, refreshing: false,
                               counts: nil, goals: goals, pendingReadIDs: pending)
        let report = cards.dashboardMessage == nil ? dashboard.recovery : RecoveryReport()
        let ongoing = report.night.isOngoing
        let hrvID = HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue
        let restingID = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        let stepID = HKQuantityTypeIdentifier.stepCount.rawValue
        let stress = pending.contains(hrvID) || dashboard.failedHistory.contains(hrvID) ? nil : dashboard.stress
        let stateAvailable = cards.dashboardMessage == nil && !pending.contains(hrvID) && !pending.contains(restingID)
            && !dashboard.failedRecovery.contains(hrvID) && !dashboard.failedHistory.contains(restingID)
        let steps = pending.contains(stepID) ? nil : visible.today(.stepCount)
        self.init(recoveryScore: report.score, state: stateAvailable ? cards.state : nil,
                  sleepMinutes: report.night.seconds.flatMap { MetricFormatter.wholeMinutes($0) },
                  steps: steps.flatMap { Int(exactly: $0.rounded()) },
                  updatedAt: now, schemaVersion: 2, readAt: dashboard.readAt,
                  reportingDay: WatchReportingDay.key(at: day.start, timeZone: day.timeZone))
        if !ongoing {
            let sleep = SleepData(summaries: report.recentSleep)
            if report.night.seconds != nil {
                sleepScore = sleep.score(goal: goals.sleep, calendar: calendar)?.total
                let blocked = pending.union(dashboard.failedRecovery)
                nightHRVBand = blocked.contains(hrvID) ? .unavailable : WatchNightBand(report.nightHRVStatus)
                nightPulseBand = blocked.contains(restingID) ? .unavailable : WatchNightBand(report.nightRestingStatus)
            }
            if !dashboard.tonightOngoing.didFail, dashboard.tonightOngoing.payload != true,
               let debt = sleep.debt(goal: goals.sleep) {
                sleepDebtNights = debt.recordedNights
                sleepDebtMinutes = debt.missingMinutes
                suggestedSleepMinutes = debt.suggestedMinutes
                debtUnderMinute = debt.underMinute ? true : nil
                suggestionCapped = debt.capped ? true : nil
            }
        }
        sleepOngoing = ongoing ? true : nil
        recoveryBuilding = report.score != nil && cards.showsBuilding ? true : nil
        stressScore = stress?.score
        dailyHRV = stress?.variability
        activity = WatchActivity(rings: cards.rings)
        if !hasReadings {
            let dailyIDs = [stepID, restingID, HKQuantityTypeIdentifier.activeEnergyBurned.rawValue,
                            HKQuantityTypeIdentifier.appleExerciseTime.rawValue]
            let otherIDs = [HealthMetric.sleep.id, hrvID, HKQuantityTypeIdentifier.heartRate.rawValue,
                            HKObjectType.activitySummaryType().identifier, HKCategoryTypeIdentifier.appleStandHour.rawValue]
            let waiting = !pending.isDisjoint(with: dailyIDs + otherIDs)
            let failed = dashboard.activity.failed || !dashboard.failedRecovery.isEmpty || dashboard.tonightOngoing.didFail
                || !dashboard.failedHistory.isDisjoint(with: [hrvID, restingID])
                || dailyIDs.contains { visible.snapshots[$0]?.today.didFail == true }
            self = .clear(at: now, reason: waiting ? "pending" : (failed ? "failed" : nil))
        }
    }
}

struct TodayLayout {
    enum Section: Hashable {
        case loading(String), connection, accessGuide, retry(String)
        case quickRecords, state, baseline, habits, activity, metrics
    }

    static let connectionTitle = "连接健康数据"
    static let connectionAction = "选择读取项目"

    let connectionMessage: String
    let showsSummary: Bool
    let sections: [Section]

    init(cards: TodayCards, hasPendingTypes: Bool, syncMessage: String?, deliveryRetryMessage: String? = nil,
         preferences: TodayCardPreferences = TodayCardPreferences()) {
        showsSummary = cards.readings.hasReadableContent
        let quickRecordsVisible = !preferences.hidden.contains(.quickRecords)
        let showQuickRecords = cards.quickRecordsUnavailable || quickRecordsVisible
        let canRecord = quickRecordsVisible && !cards.quickRecordsUnavailable
        connectionMessage = "读取你允许的记录，用于展示恢复和活动。" + (canRecord ? "喝水、慢呼吸可直接使用。" : "")
        guard showsSummary else {
            let first: Section
            switch cards.access {
            case .checking: first = .loading("正在检查读取权限…")
            case .needsRequest: first = .connection
            case .unavailable, .failed: first = .accessGuide
            case .requested:
                if cards.refreshing || (!hasPendingTypes && cards.readings.dashboard == nil) {
                    first = .loading("正在读取健康记录…")
                } else {
                    first = .accessGuide
                }
            }
            var emptySections: [Section] = showQuickRecords ? [first, .quickRecords] : [first]
            if cards.access == .requested, !cards.refreshing, cards.readings.dashboard != nil, let deliveryRetryMessage {
                emptySections.insert(.retry(deliveryRetryMessage), at: 0)
            }
            sections = emptySections
            return
        }
        var content = preferences.order.compactMap { card -> Section? in
            let hidden = preferences.hidden.contains(card)
            switch card {
            case .quickRecords: return showQuickRecords ? .quickRecords : nil
            case .state: return hidden ? nil : .state
            case .baseline: return cards.showsBaseline(dismissed: hidden) ? .baseline : nil
            case .habits: return hidden ? nil : .habits
            case .activity: return hidden ? nil : .activity
            case .metrics: return hidden ? nil : .metrics
            }
        }
        if hasPendingTypes {
            let index = content.firstIndex(of: .metrics) ?? content.startIndex
            content.insert(.accessGuide, at: index)
        } else if cards.readings.hasReadFailures && !cards.refreshing && preferences.hidden.contains(where: { $0 != .quickRecords }) {
            content.insert(.retry("部分健康记录读取失败，请解锁后下拉重试。"), at: 0)
        }
        if let message = syncMessage ?? deliveryRetryMessage { content.insert(.retry(message), at: 0) }
        sections = content
    }
}

struct TodayCards {
    let readings: TodayReadings
    let access: HealthAccess
    let refreshing: Bool
    let quickRecordsUnavailable: Bool
    let report: RecoveryReport
    let state: DailyState?
    let rings: ActivityRings
    let habits: DailyHabits
    let pendingReadIDs: Set<String>

    init(readings: TodayReadings, day: DashboardDay, access: HealthAccess, refreshing: Bool, counts: CheckIns?,
         goals: DailyGoals = DailyGoals(), pendingReadIDs: Set<String> = []) {
        self.access = access
        self.pendingReadIDs = access == .requested ? pendingReadIDs : []
        self.refreshing = refreshing
        quickRecordsUnavailable = counts == nil
        let visible = readings.visible(for: day, access: access)
        self.readings = visible
        let dashboard = visible.dashboard ?? Dashboard()
        report = dashboard.recovery
        state = dashboard.state(restingRate: visible.today(.restingHeartRate))
        let activity = visible.activityRings(pending: self.pendingReadIDs)
        rings = activity
        habits = DailyHabits(sleepSeconds: report.night.seconds, steps: visible.today(.stepCount),
                             daylight: visible.today(.timeInDaylight), exercise: activity.exercise.value,
                             breaths: counts?.breaths, goals: goals.habits)
    }

    private var accessMessage: String? {
        switch access {
        case .checking: return "正在检查读取权限…"
        case .needsRequest: return "等待授权"
        case .unavailable: return "健康数据不可用"
        case .failed: return "权限检查失败，请下拉重试"
        case .requested: return nil
        }
    }

    var dashboardMessage: String? {
        if let accessMessage { return accessMessage }
        if pendingReadIDs.contains(HealthMetric.sleep.id) { return "睡眠记录待授权。" }
        guard let dashboard = readings.dashboard else { return "正在读取…" }
        return dashboard.failedRecovery.contains(HealthMetric.sleep.id) ? "睡眠分期读取失败，请下拉重试。" : nil
    }

    private func failedNight(_ identifier: HKQuantityTypeIdentifier) -> Bool {
        readings.dashboard?.failedRecovery.contains(identifier.rawValue) == true
    }

    private func pending(_ identifier: HKQuantityTypeIdentifier) -> Bool {
        pendingReadIDs.contains(identifier.rawValue)
    }

    private var pendingNightInputs: [String] {
        var names: [String] = []
        if pending(.heartRateVariabilitySDNN) { names.append("夜间心率变异性") }
        if pending(.heartRate) { names.append("睡眠心率") }
        return names
    }

    func historyMessage(for metric: HealthMetric) -> String? {
        guard metric.id != HKQuantityTypeIdentifier.vo2Max.rawValue, access == .requested else { return nil }
        guard let dashboard = readings.dashboard else { return "正在读取趋势…" }
        if dashboard.failedHistory.contains(metric.id) { return "趋势读取失败，请下拉重试" }
        if metric.id == HKQuantityTypeIdentifier.oxygenSaturation.rawValue {
            guard readings.snapshots[metric.id]?.latest.hasValue == true else { return nil }
            return dashboard.history[metric.id]?.baseline == nil ? "最新值 · 暂无此前 28 天常态" : "最新值 · 此前 28 天常态"
        }
        return dashboard.history[metric.id]?.hasWeekData == true ? nil : "近 7 天暂无记录"
    }

    var baselineMessage: String {
        if let dashboardMessage { return dashboardMessage }
        if pending(.heartRateVariabilitySDNN) { return "夜间心率变异性待授权。" }
        if failedNight(.heartRateVariabilitySDNN) { return "夜间心率变异性读取失败，请下拉重试。" }
        guard report.baselineDays > 0 else { return "暂无夜间心率变异性记录" }
        return "已有 \(report.baselineDays) 天记录 / \(RecoveryReport.targetDays) 天"
    }

    func showsBaseline(dismissed: Bool) -> Bool {
        !dismissed && report.baselineDays < RecoveryReport.targetDays
    }

    var showsBuilding: Bool {
        dashboardMessage == nil && pendingNightInputs.isEmpty && report.isBuilding && !report.night.isOngoing
    }

    var buildingReason: String? {
        guard showsBuilding else { return nil }
        var history: [String] = []
        var missing: [String] = []
        var failed: [String] = []
        func check(_ type: HKQuantityTypeIdentifier, _ name: String, days: Int, current: Double?) {
            if failedNight(type) {
                failed.append(name)
                return
            }
            if days < RecoveryReport.targetDays { history.append("\(name) \(days)/\(RecoveryReport.targetDays) 晚") }
            if report.night.seconds != nil && current == nil { missing.append(name) }
        }
        check(.heartRateVariabilitySDNN, "心率变异性", days: report.baselineDays, current: report.night.hrv)
        check(.heartRate, "睡眠心率", days: report.pulseBaselineDays, current: report.night.heartRate)
        var reasons: [String] = []
        if !history.isEmpty { reasons.append("历史基线：" + history.joined(separator: "、")) }
        if !missing.isEmpty { reasons.append("昨夜缺少：" + missing.joined(separator: "、")) }
        if !failed.isEmpty { reasons.append("读取失败：" + failed.joined(separator: "、")) }
        return reasons.isEmpty ? nil : reasons.joined(separator: "\n")
    }

    private var scoreInputFailed: Bool {
        failedNight(.heartRateVariabilitySDNN) || failedNight(.heartRate)
            || readings.dashboard?.failedRecovery.contains(HealthMetric.sleep.id) == true
    }

    var recoveryMessage: String {
        if let dashboardMessage { return dashboardMessage }
        if report.night.isOngoing { return "睡眠仍在记录，结束后再评估恢复情况。" }
        guard let level = report.level else {
            if report.night.hasUnstagedSleep { return "昨夜有睡眠记录，但缺少可评分的睡眠分期。" }
            if report.night.hasAwakeStage { return "昨夜仅有清醒分期，无法估算恢复分。" }
            return "昨夜暂无可读的睡眠记录。"
        }
        if !pendingNightInputs.isEmpty {
            let failed = scoreInputFailed ? "另有指标读取失败，请下拉重试。" : ""
            return pendingNightInputs.joined(separator: "、") + "待授权，恢复分仅按可用项估算。" + failed
        }
        if scoreInputFailed {
            return "部分夜间指标读取失败，分数仅按可用项估算，请下拉重试。"
        }
        if report.hrvChange == nil || report.pulseDifference == nil { return "恢复分仅按可用项估算。" }
        return level.message
    }

    var recoveryBasis: String? {
        guard report.score != nil, report.hrvChange != nil, report.pulseDifference != nil,
              report.night.restorativeShare != nil, !scoreInputFailed else { return nil }
        return "依据：夜间心率变异性、心率与睡眠"
    }

    var comparisonNote: String? {
        guard dashboardMessage == nil, !report.night.isOngoing else { return nil }
        let variability = report.hrvChange != nil && !failedNight(.heartRateVariabilitySDNN)
        let pulse = report.pulseDifference != nil && !failedNight(.heartRate)
        guard variability || pulse || report.sleepDifferenceMinutes != nil else { return nil }
        return "变化量与此前 \(RecoveryReport.historyDays) 晚个人中位数比较"
    }

    var hrvCaption: String {
        if pending(.heartRateVariabilitySDNN) { return "心率变异性待授权" }
        if failedNight(.heartRateVariabilitySDNN) { return "读取失败，请下拉重试" }
        guard report.night.hrv != nil else { return dashboardMessage ?? "暂无夜间记录" }
        if report.night.isOngoing { return "截至目前" }
        return report.hrvChange == nil ? "基线建立中" : MetricFormatter.change(report.hrvChange, unit: "%")
    }

    var pulseCaption: String {
        if pending(.heartRate) { return "心率待授权" }
        if failedNight(.heartRate) { return "读取失败，请下拉重试" }
        guard report.night.heartRate != nil else { return dashboardMessage ?? "暂无睡眠心率" }
        if report.night.isOngoing { return "截至目前" }
        return report.pulseDifference == nil ? "基线建立中" : MetricFormatter.change(report.pulseDifference, unit: "次/分")
    }

    var sleepCaption: String {
        guard let share = report.night.restorativeShare else { return dashboardMessage ?? "暂无睡眠分期" }
        return "深睡和快速眼动 \(MetricFormatter.number(share * 100))%"
    }

    var sleepComparison: String? {
        guard report.night.seconds != nil else { return nil }
        if report.night.isOngoing { return "截至目前" }
        guard let difference = report.sleepDifferenceMinutes else { return "时长基线建立中" }
        return MetricFormatter.change(difference, unit: "分钟")
    }

    var stateMessage: String {
        if let state { return state.message }
        if let dashboardMessage { return dashboardMessage }
        if report.night.isOngoing { return "等待本次睡眠记录结束。" }
        let resting = HKQuantityTypeIdentifier.restingHeartRate.rawValue
        if failedNight(.heartRateVariabilitySDNN) || readings.dashboard?.failedHistory.contains(resting) == true
            || readings.snapshots[resting]?.today.didFail == true { return "状态指标读取失败，请下拉重试。" }
        if pending(.heartRateVariabilitySDNN) { return "夜间心率变异性待授权。" }
        if pending(.restingHeartRate) { return "静息心率待授权。" }
        if report.hrvChange == nil { return "等待夜间心率变异性和个人基线。" }
        if refreshing && readings.snapshots[resting] == nil { return "正在读取今日静息心率…" }
        if DashboardMath.positive(readings.today(.restingHeartRate)) == nil { return "今天暂无可读的静息心率。" }
        return "静息心率记录不足，暂时无法评估状态。"
    }

    var habitNote: String? {
        if access == .needsRequest { return "授权后可读取前四项，慢呼吸可先打卡。" }
        if let accessMessage { return accessMessage }
        var metrics: [HKQuantityTypeIdentifier] = [.stepCount, .timeInDaylight]
        if habits.exercise.value == nil { metrics.append(.appleExerciseTime) }
        let waiting = pendingReadIDs.contains(HealthMetric.sleep.id) || metrics.contains(where: { pending($0) }) ||
            (habits.exercise.value == nil && pendingReadIDs.contains(HKObjectType.activitySummaryType().identifier))
        let failed = readings.dashboard?.failedRecovery.contains(HealthMetric.sleep.id) == true ||
            (habits.exercise.value == nil && readings.dashboard?.activity.summaryFailed == true) ||
            metrics.contains(where: { readings.snapshots[$0.rawValue]?.today.didFail == true })
        if waiting && failed { return "部分习惯指标待授权，另有读取失败的项目，请下拉重试。" }
        if waiting { return "部分习惯指标待授权，已读取的记录仍会显示。" }
        if failed { return "部分习惯读取失败，请下拉重试。" }
        if readings.dashboard == nil || (refreshing && metrics.contains { readings.snapshots[$0.rawValue] == nil }) {
            return "正在读取今日习惯…"
        }
        let goals = [habits.sleep, habits.steps, habits.daylight, habits.exercise]
        if goals.allSatisfy({ $0.value == nil }) {
            return "暂无可读的健康记录，慢呼吸可单独打卡。"
        }
        return goals.contains { $0.value == nil } ? "横线表示尚未读到记录。" : nil
    }

    var activityNote: String? {
        if let accessMessage { return accessMessage }
        guard let dashboard = readings.dashboard else { return "正在读取今日活动…" }
        var missing: [HKQuantityTypeIdentifier] = []
        if !rings.usesMoveTime && rings.move.value == nil { missing.append(.activeEnergyBurned) }
        if rings.exercise.value == nil { missing.append(.appleExerciseTime) }
        let waiting = missing.contains(where: { pending($0) }) ||
            (rings.stand.value == nil && pendingReadIDs.contains(HKCategoryTypeIdentifier.appleStandHour.rawValue)) ||
            pendingReadIDs.contains(HKObjectType.activitySummaryType().identifier)
        let failed = dashboard.activity.failed || missing.contains(where: { readings.snapshots[$0.rawValue]?.today.didFail == true })
        if waiting && failed { return "部分活动指标待授权，另有读取失败的项目，请解锁后下拉重试。" }
        if waiting { return "部分活动指标待授权。" }
        if failed { return "部分活动读取失败，请解锁后下拉重试。" }
        if refreshing && missing.contains(where: { readings.snapshots[$0.rawValue] == nil }) {
            return "正在读取今日活动…"
        }
        let values = [rings.move.value, rings.exercise.value, rings.stand.value]
        if values.allSatisfy({ $0 == nil }) {
            return "今天暂无可读的活动记录。"
        }
        return values.contains(nil) ? "部分活动暂无可读记录。" : nil
    }

    func metricPlaceholder(for metric: HealthMetric) -> String {
        if let accessMessage { return accessMessage }
        if pendingReadIDs.contains(metric.id) { return "等待授权" }
        guard let snapshot = readings.snapshots[metric.id] else { return refreshing ? "正在读取…" : "暂无可读记录" }
        if case .failed = snapshot.latest { return "读取失败，请下拉重试" }
        return "暂无可读记录"
    }
}
