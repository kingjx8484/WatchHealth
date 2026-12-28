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

    struct Group: Identifiable {
        let title: String
        let items: [Item]
        var id: String { title }
    }

    let message: String
    let groups: [Group]

    init(access: HealthAccess, pending: Set<String>, readings: TodayReadings, isRefreshing: Bool) {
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
            message = "尚未请求读取权限，请返回设置页选择允许读取的项目。"
        case .requested:
            guard readings.day != nil else {
                message = "正在更新今天的记录…"
                groups = []
                return
            }
            message = isRefreshing || readings.dashboard == nil ? "正在读取健康记录…" : "本次前台读取结果"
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
            if readings.dashboard?.failedRecovery.contains(metric.id) == true { failures.append("夜间恢复") }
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
        groups = [
            Group(title: "身体指标", items: (HealthMetric.bodyMetrics + HealthMetric.hearing).map(metricItem)),
            Group(title: "睡眠", items: [metricItem(.sleep)]),
            Group(title: "活动", items: (HealthMetric.activity + HealthMetric.gait).map(metricItem) + [summary, stand]),
            Group(title: "心电", items: [metricItem(.ecg)])
        ]
    }
}
