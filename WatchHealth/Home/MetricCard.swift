import SwiftUI

struct MetricCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let metric: HealthMetric
    let snapshot: MetricSnapshot?
    let needsAccess: Bool
    var placeholder = "正在读取…"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                IconBadge(symbol: metric.symbol, color: tint, size: 30)
                Text(metric.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .minimumScaleFactor(0.8)
                if !needsAccess {
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            if let snapshot {
                switch snapshot.latest {
                case .value(let sample):
                    let parts = MetricFormatter.value(sample.value)
                    reading(parts.main, detail: parts.detail, time: MetricFormatter.sampleTime(sample.endDate))
                    Text(sample.sourceLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize || sample.seriesCount != nil ? nil : 1)
                        .truncationMode(.middle)
                case .empty:
                    reading("—", time: "暂无可读记录")
                case .failed:
                    reading("—", time: "读取失败，请下拉重试")
                }
            } else {
                reading("—", time: placeholder)
            }
            if let snapshot {
                Divider()
                Text(MetricFormatter.summary(snapshot.today, for: metric))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(HealthStyle.surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 10, y: 4)
        .accessibilityElement(children: .combine)
    }

    private func reading(_ main: String, detail: String = "", time: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ReadingLine(value: main, unit: detail, font: .title2.bold())
            Text(time).font(.caption).foregroundStyle(.secondary)
        }
        .monospacedDigit()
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
