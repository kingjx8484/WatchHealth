import Foundation

struct TrendReadings {
    enum Placement { case point, dayInterval }

    struct Row: Identifiable {
        let day: Date
        private let point: MetricTrend.Point?
        private let unit: String
        private let goal: Int?
        var value: Double? { point?.value }
        let difference: Double?
        var id: Date { day }

        init(day: Date, point: MetricTrend.Point?, unit: String, median: Double?, goal: Int?) {
            self.day = day
            self.point = point
            self.unit = unit
            self.goal = goal
            if let point, let median {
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

        var valueLabel: String {
            guard let value else { return "无记录" }
            var label = MetricFormatter.trendNumber(value) + " " + unit
            guard let goal, let achieved else { return label }
            if !achieved && MetricFormatter.number(value, digits: 2) == String(goal) {
                label = "不足 \(goal) \(unit)"
            }
            return label + (achieved ? " · 达成" : " · 未达成")
        }

        var detail: String? {
            guard let point else { return nil }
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

    init(days: [Date], points: [MetricTrend.Point], unit: String, exerciseGoal: Int? = nil) {
        var byDay: [Date: MetricTrend.Point] = [:]
        for point in points where point.value.isFinite { byDay[point.day] = point }
        let values = days.compactMap { byDay[$0]?.value }
        let middle = DashboardMath.median(values)
        median = middle
        recorded = values.count
        self.exerciseGoal = exerciseGoal
        rows = days.map { Row(day: $0, point: byDay[$0], unit: unit, median: middle, goal: exerciseGoal) }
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

    var exerciseSummary: String? {
        guard let exerciseGoal, recorded > 0 else { return nil }
        let achieved = rows.filter { $0.achieved == true }.count
        return "近 \(rows.count) 天有 \(recorded) 天记录，\(achieved) 天达成个人目标（每天 \(exerciseGoal) 分钟）。"
    }
}
