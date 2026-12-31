import Foundation

struct TrendReadings {
    enum Placement { case point, dayInterval }

    enum ExerciseFilter: String, CaseIterable {
        case all = "全部"
        case achieved = "已达成"
        case belowGoal = "未达成"
        case missing = "无记录"
    }

    struct Row: Identifiable {
        let day: Date
        private let point: MetricTrend.Point?
        private let unit: String
        private let goal: Int?
        private let provisional: Bool
        var value: Double? { point?.value }
        let difference: Double?
        var id: Date { day }

        init(day: Date, point: MetricTrend.Point?, unit: String, median: Double?, goal: Int?, provisional: Bool = false) {
            self.day = day
            self.point = point
            self.unit = unit
            self.goal = goal
            self.provisional = provisional
            if let point, let median, !provisional {
                let delta = point.value - median
                difference = delta.isFinite ? delta : nil
            } else {
                difference = nil
            }
        }

        var achieved: Bool? {
            guard let value, let goal else { return nil }
            return GoalProgress(value, goal: Double(goal)).achieved
        }

        var exerciseDay: Date? {
            guard goal != nil, DashboardMath.positive(value) != nil else { return nil }
            return day
        }

        var reading: (number: String, detail: String)? {
            guard let value else { return nil }
            var number = MetricFormatter.trendNumber(value)
            guard let goal, let achieved else { return (number, unit) }
            if !achieved && MetricFormatter.number(value, digits: 2) == String(goal) {
                number = "不足 \(goal)"
            }
            return (number, unit + (achieved ? " · 达成" : " · 未达成"))
        }

        var valueLabel: String {
            guard let reading else { return "无记录" }
            return "\(reading.number) \(reading.detail)"
        }

        var detail: String? {
            guard let point else { return nil }
            if provisional { return "睡眠仍在记录，时长暂算，暂不比较。" }
            var notes: [String] = []
            if let difference { notes.append(MetricFormatter.medianDifference(difference, unit: unit)) }
            if let minimum = point.minimum, let maximum = point.maximum, minimum.isFinite, maximum.isFinite {
                notes.append("当日范围 \(MetricFormatter.trendNumber(minimum)) 至 \(MetricFormatter.trendNumber(maximum)) \(unit)")
            }
            return notes.isEmpty ? nil : notes.joined(separator: "，")
        }
    }

    let rows: [Row]
    let median: Double?
    let recorded: Int
    let exerciseGoal: Int?

    init(days: [Date], points: [MetricTrend.Point], unit: String, exerciseGoal: Int? = nil,
         provisionalDays: Set<Date> = [], seriesMedian: Double? = nil) {
        var byDay: [Date: MetricTrend.Point] = [:]
        for point in points where point.value.isFinite { byDay[point.day] = point }
        let values = days.compactMap { byDay[$0]?.value }
        let middle = seriesMedian ?? DashboardMath.median(values)
        median = middle
        recorded = values.count
        self.exerciseGoal = exerciseGoal
        rows = days.map {
            Row(day: $0, point: byDay[$0], unit: unit, median: middle, goal: exerciseGoal, provisional: provisionalDays.contains($0))
        }
    }

    func day(at location: Date, placement: Placement) -> Date? {
        guard location.timeIntervalSinceReferenceDate.isFinite else { return nil }
        switch placement {
        case .point:
            return rows.min { abs($0.day.timeIntervalSince(location)) < abs($1.day.timeIntervalSince(location)) }?.day
        case .dayInterval:
            return rows.last(where: { $0.day <= location })?.day
        }
    }

    func selection(_ day: Date?) -> Row? {
        rows.first { $0.day == day } ?? rows.last
    }

    func rows(matching filter: ExerciseFilter) -> [Row] {
        guard exerciseGoal != nil else { return rows }
        switch filter {
        case .all: return rows
        case .achieved: return rows.filter { $0.achieved == true }
        case .belowGoal: return rows.filter { $0.achieved == false }
        case .missing: return rows.filter { $0.value == nil }
        }
    }

    var exerciseSummary: String? {
        guard let exerciseGoal, recorded > 0 else { return nil }
        let achieved = rows.filter { $0.achieved == true }.count
        return "近 \(rows.count) 天有 \(recorded) 天记录，\(achieved) 天达成个人目标（每天 \(exerciseGoal) 分钟）。"
    }
}
