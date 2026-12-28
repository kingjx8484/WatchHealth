import HealthKit

struct TodayReadings {
    private(set) var day: DashboardDay?
    var dashboard: Dashboard?
    var snapshots: [String: MetricSnapshot] = [:]

    func needsDayRefresh(for current: DashboardDay) -> Bool {
        guard let day else { return false }
        return day != current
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
        let count = snapshots.values.filter(\.hasReadableData).count
        guard count == 0, let activity = dashboard?.activity else { return count }
        return [activity.hours, activity.minutes, activity.calories].contains(where: { $0 != nil }) ? 1 : 0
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
}

struct TodayCards {
    let readings: TodayReadings
    let access: HealthAccess
    let refreshing: Bool
    let report: RecoveryReport
    let state: DailyState?
    let rings: ActivityRings
    let habits: DailyHabits

    init(readings: TodayReadings, day: DashboardDay, access: HealthAccess, refreshing: Bool, counts: CheckIns,
         goals: DailyGoals = DailyGoals()) {
        self.access = access
        self.refreshing = refreshing
        let visible = access == .requested && readings.day == day ? readings : TodayReadings()
        self.readings = visible
        let dashboard = visible.dashboard ?? Dashboard()
        report = dashboard.recovery
        state = dashboard.state(restingRate: visible.today(.restingHeartRate))
        let exercise = visible.today(.appleExerciseTime)
        let activity = dashboard.activity.rings(energy: visible.today(.activeEnergyBurned), exercise: exercise)
        rings = activity
        habits = DailyHabits(sleepSeconds: report.night.seconds, steps: visible.today(.stepCount),
                             daylight: visible.today(.timeInDaylight), exercise: exercise ?? activity.exercise.value,
                             breaths: counts.breaths, goals: goals.habits)
    }

    private var accessMessage: String? {
        switch access {
        case .checking: return "正在检查读取权限…"
        case .needsRequest: return "等待授权"
        case .unavailable: return "健康数据不可用"
        case .failed: return "读取失败，请下拉重试"
        case .requested: return nil
        }
    }

    var dashboardMessage: String? {
        accessMessage ?? (readings.dashboard == nil ? "正在读取…" : nil)
    }

    var baselineMessage: String {
        if let dashboardMessage { return dashboardMessage }
        guard report.baselineDays > 0 else { return "暂无夜间心率变异性记录" }
        return "已有 \(report.baselineDays) 天记录 / \(RecoveryReport.targetDays) 天"
    }

    func showsBaseline(dismissed: Bool) -> Bool {
        !dismissed && report.baselineDays < RecoveryReport.targetDays
    }

    var recoveryMessage: String {
        if let dashboardMessage { return dashboardMessage }
        if let level = report.level { return level.message }
        return report.night.hrv == nil && report.night.heartRate == nil
            ? "昨夜暂无可读的睡眠分期。" : "还需要更多夜间记录来估算恢复分。"
    }

    var hrvCaption: String {
        guard report.night.hrv != nil else { return dashboardMessage ?? "暂无夜间记录" }
        return report.hrvChange == nil ? "基线建立中" : MetricFormatter.change(report.hrvChange, unit: "%")
    }

    var pulseCaption: String {
        guard report.night.heartRate != nil else { return dashboardMessage ?? "暂无睡眠心率" }
        return report.pulseDifference == nil ? "基线建立中" : MetricFormatter.change(report.pulseDifference, unit: "次/分")
    }

    var sleepCaption: String {
        guard let share = report.night.restorativeShare else { return dashboardMessage ?? "暂无睡眠分期" }
        return "深睡和快速眼动 \(MetricFormatter.number(share * 100))%"
    }

    var stateMessage: String {
        if let state { return state.message }
        if let dashboardMessage { return dashboardMessage }
        if report.hrvChange == nil { return "等待夜间心率变异性和个人基线。" }
        if DashboardMath.positive(readings.today(.restingHeartRate)) == nil { return "今天暂无可读的静息心率。" }
        return "静息心率记录不足，暂时无法评估状态。"
    }

    var habitNote: String? {
        if access == .needsRequest { return "授权后可读取前四项，慢呼吸可先打卡。" }
        if let accessMessage { return accessMessage }
        let goals = [habits.sleep, habits.steps, habits.daylight, habits.exercise]
        if goals.allSatisfy({ $0.value == nil }) {
            return refreshing || readings.dashboard == nil ? "正在读取今日习惯…" : "暂无可读的健康记录，慢呼吸可单独打卡。"
        }
        return goals.contains { $0.value == nil } ? "横线表示尚未读到记录。" : nil
    }

    var activityNote: String? {
        if let accessMessage { return accessMessage }
        let values = [rings.energy.value, rings.exercise.value, rings.stand.value]
        if values.allSatisfy({ $0 == nil }) {
            return refreshing || readings.dashboard == nil ? "正在读取今日活动…" : "今天暂无可读的活动记录。"
        }
        return values.contains(nil) ? "部分活动暂无可读记录。" : nil
    }

    func metricPlaceholder(for metric: HealthMetric) -> String {
        if let accessMessage { return accessMessage }
        guard let snapshot = readings.snapshots[metric.id] else { return refreshing ? "正在读取…" : "暂无可读记录" }
        if case .failed = snapshot.latest { return "读取失败，请下拉重试" }
        return "暂无可读记录"
    }
}
