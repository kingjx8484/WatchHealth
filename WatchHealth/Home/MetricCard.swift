import SwiftUI

struct MetricCard: View {
    let metric: HealthMetric
    let snapshot: MetricSnapshot?
    let needsAccess: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: metric.symbol)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(metric.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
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
                    Text("来源：\(sample.sourceName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                case .empty:
                    reading("—", time: "暂无可读记录")
                case .failed:
                    reading("—", time: "读取失败，请下拉重试")
                }
            } else {
                reading("—", time: needsAccess ? "等待授权" : "正在读取…")
            }
            Divider()
            Text(MetricFormatter.summary(snapshot?.today ?? .empty, for: metric))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    private func reading(_ main: String, detail: String = "", time: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(main).font(.title2.bold())
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            Text(time).font(.caption).foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    private var tint: Color {
        switch metric.source {
        case .sleep: return .indigo
        case .electrocardiogram, .quantity(_, .perMinute), .quantity(_, .milliseconds): return .pink
        case .quantity(_, .decibels): return .orange
        default: return .teal
        }
    }
}
