import HealthKit

struct HealthReadStatus {
    enum State: String {
        case recorded = "有记录"
        case empty = "暂无记录"
        case pending = "待读取权限"
        case failed = "本次读取失败"
        case partial = "有记录，部分读取失败"
        case reading = "读取中"
        case notNeeded = "已用圆环汇总，未单独读取"
    }

    struct Item: Identifiable {
        let id: String
        let title: String
        let state: State
        let failures: [String]
    }

    enum Category: String {
        case body = "身体指标"
        case sleep = "睡眠"
        case activity = "活动"
        case ecg = "心电"

        var purpose: String {
            switch self {
            case .body: return "心率、呼吸、血氧和腕温用于查看夜间变化与恢复趋势。体重、心肺适能和声音暴露可在指标详情中查看。"
            case .sleep: return "用睡眠时段和分期展示每晚睡了多久、睡眠节律和近期睡眠缺口。"
            case .activity: return "用步数、日光和锻炼记录查看每日目标，用活动圆环、站立与步态记录了解日常活动变化。"
            case .ecg: return "查看已保存的心电图、记录时间和波形，不会启动测量或作出诊断。"
            }
        }
    }

    struct Group: Identifiable {
        let category: Category
        let items: [Item]
        var title: String { category.rawValue }
        var id: String { title }

        var pendingOnly: Group? {
            let waiting = items.filter { $0.state == .pending }
            guard !waiting.isEmpty else { return nil }
            return Group(category: category, items: waiting)
        }
    }

    let message: String
    let groups: [Group]

    init(access: HealthAccess, pending: Set<String>, readings: TodayReadings, isRefreshing: Bool) {
        let updatingDay = access == .requested && readings.day == nil
        switch access {
        case .checking:
            message = "正在检查健康数据读取权限。"
            groups = []
            return
        case .unavailable:
            message = "此设备不支持读取健康数据。"
            groups = []
            return
        case .failed:
            message = "权限检查失败，请解锁设备后下拉重试。"
            groups = []
            return
        case .needsRequest:
            message = "尚未请求读取权限，可分步选择要读取的项目。"
        case .requested:
            if updatingDay {
                message = "正在更新今天的记录…"
            } else {
                message = isRefreshing || readings.dashboard == nil ? "正在读取健康记录…" : "本次前台读取结果"
            }
        }

        func item(id: String, title: String, recorded: Bool, failures: [String], loading: Bool,
                  notNeeded: Bool = false) -> Item {
            if access == .needsRequest || pending.contains(id) {
                return Item(id: id, title: title, state: .pending, failures: [])
            }
            let state: State
            if loading { state = .reading }
            else if !failures.isEmpty { state = recorded ? .partial : .failed }
            else if recorded { state = .recorded }
            else if notNeeded { state = .notNeeded }
            else { state = .empty }
            return Item(id: id, title: title, state: state, failures: failures)
        }

        func metricItem(_ metric: HealthMetric) -> Item {
            let snapshot = readings.snapshots[metric.id]
            var failures: [String] = []
            if snapshot?.latest.didFail == true { failures.append("最新记录") }
            if snapshot?.today.didFail == true { failures.append("今日汇总") }
            if readings.dashboard?.failedHistory.contains(metric.id) == true { failures.append("历史趋势") }
            if readings.dashboard?.failedRecovery.contains(metric.id) == true {
                failures.append(metric.id == HKQuantityTypeIdentifier.restingHeartRate.rawValue ? "夜间个人过往范围" : "夜间恢复")
            }
            return item(id: metric.id, title: metric.title, recorded: snapshot?.hasReadableData == true,
                        failures: failures, loading: isRefreshing && snapshot == nil)
        }

        let activity = readings.dashboard?.activity
        let summary = item(id: HKObjectType.activitySummaryType().identifier, title: "活动圆环汇总",
                           recorded: activity?.hasSummary == true, failures: activity?.summaryFailed == true ? ["今日圆环"] : [],
                           loading: activity == nil)
        let stand = item(id: HKCategoryTypeIdentifier.appleStandHour.rawValue, title: "站立小时记录",
                         recorded: activity?.hasStandSamples == true, failures: activity?.standFailed == true ? ["今日站立"] : [],
                         loading: activity == nil, notNeeded: activity?.hours != nil && activity?.standFromSamples == false)
        let allGroups = [
            Group(category: .body, items: (HealthMetric.bodyMetrics + HealthMetric.hearing).map(metricItem)),
            Group(category: .sleep, items: [metricItem(.sleep)]),
            Group(category: .activity, items: (HealthMetric.activity + HealthMetric.gait).map(metricItem) + [summary, stand]),
            Group(category: .ecg, items: [metricItem(.ecg)])
        ]
        groups = updatingDay ? allGroups.compactMap(\.pendingOnly) : allGroups
    }
}

struct ReadGuide {
    enum Phase: Equatable { case choosing, confirm, skipped, noSteps }

    let steps: [HealthReadStatus.Group]
    private var choices: [Bool] = []

    init(status: HealthReadStatus, resuming previous: ReadGuide? = nil) {
        steps = status.groups.compactMap(\.pendingOnly)
        guard let previous else { return }
        for group in steps {
            guard let position = previous.steps.firstIndex(where: { $0.category == group.category }),
                  position < previous.choices.count else { break }
            let reviewed = Set(previous.steps[position].items.map(\.id))
            guard group.items.allSatisfy({ reviewed.contains($0.id) }) else { break }
            choices.append(previous.choices[position])
        }
    }

    var index: Int { choices.count }
    var current: HealthReadStatus.Group? { index < steps.count ? steps[index] : nil }
    var selected: [HealthReadStatus.Group] {
        steps.indices.compactMap { position in
            position < choices.count && choices[position] ? steps[position] : nil
        }
    }

    var phase: Phase {
        if steps.isEmpty { return .noSteps }
        if current != nil { return .choosing }
        return selected.isEmpty ? .skipped : .confirm
    }

    var requestIDs: Set<String> {
        guard phase == .confirm else { return [] }
        return Set(selected.flatMap { $0.items.map(\.id) })
    }

    func choosing(_ include: Bool) -> Self {
        guard current != nil else { return self }
        var next = self
        next.choices.append(include)
        return next
    }

    func goingBack() -> Self {
        var previous = self
        _ = previous.choices.popLast()
        return previous
    }
}
