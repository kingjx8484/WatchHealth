import SwiftUI

enum MetricCardCopy {
    static func reading(for snapshot: MetricSnapshot?) -> (main: String, detail: String)? {
        guard let snapshot else { return nil }
        if case .value(let sample) = snapshot.latest { return MetricFormatter.value(sample.value) }
        if case .value(let value) = snapshot.today { return MetricFormatter.value(value) }
        return nil
    }

    static func status(for snapshot: MetricSnapshot?, placeholder: String) -> String? {
        guard let snapshot else { return compactPlaceholder(placeholder) }
        switch snapshot.latest {
        case .value: return nil
        case .empty: return snapshot.today.hasValue ? "今日汇总" : "暂无记录"
        case .failed: return snapshot.today.hasValue ? "今日汇总" : "读取失败 · 下拉重试"
        }
    }

    static func compactPlaceholder(_ placeholder: String) -> String {
        if placeholder.contains("授权") { return "等待授权" }
        if placeholder.contains("失败") { return "读取失败 · 下拉重试" }
        if placeholder.contains("正在读取") { return "读取中" }
        if placeholder.contains("暂无") { return "暂无记录" }
        return placeholder
    }
}

struct MetricCardHeading: View {
    let title: String
    let symbol: String
    let color: Color
    let canOpen: Bool

    var body: some View {
        HStack(spacing: HealthDesignTokens.headingSpacing) {
            IconBadge(symbol: symbol, color: color)
            Text(title).font(HealthDesignTokens.cardTitleFont).foregroundStyle(HealthStyle.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            if canOpen {
                Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    .foregroundStyle(HealthStyle.muted).accessibilityHidden(true)
            }
        }
    }
}

struct MetricCard: View {
    let metric: HealthMetric
    let snapshot: MetricSnapshot?
    let needsAccess: Bool
    var placeholder = "正在读取…"

    var body: some View {
        HealthCard {
            content.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: HealthDesignTokens.headingSpacing) {
            MetricCardHeading(title: metric.title, symbol: metric.symbol, color: tint, canOpen: !needsAccess)
            if let parts = MetricCardCopy.reading(for: snapshot) {
                ReadingLine(value: parts.main, unit: parts.detail)
            } else {
                ReadingLine(value: "—", unit: "")
            }
            if let status = MetricCardCopy.status(for: snapshot, placeholder: placeholder) {
                Text(status).font(HealthDesignTokens.footnoteFont).foregroundStyle(HealthStyle.muted)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
    }

    private var tint: Color {
        switch metric.source {
        case .sleep: return HealthStyle.purple
        case .electrocardiogram, .quantity(_, .perMinute), .quantity(_, .milliseconds): return HealthStyle.rose
        case .quantity(_, .decibels): return HealthStyle.amber
        default: return HealthStyle.teal
        }
    }
}
