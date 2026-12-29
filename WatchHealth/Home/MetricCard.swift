import SwiftUI

struct MetricCardHeading: View {
    let title: String
    let symbol: String
    let color: Color
    let canOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                IconBadge(symbol: symbol, color: color, size: 38)
                Spacer(minLength: 0)
                if canOpen {
                    Image(systemName: "chevron.right").font(.footnote.bold())
                        .foregroundStyle(HealthStyle.muted).accessibilityHidden(true)
                }
            }
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MetricCard: View {
    let metric: HealthMetric
    let snapshot: MetricSnapshot?
    let needsAccess: Bool
    var placeholder = "正在读取…"

    var body: some View {
        HealthCard(inset: 16) {
            content.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            MetricCardHeading(title: metric.title, symbol: metric.symbol, color: tint, canOpen: !needsAccess)
            if let snapshot {
                switch snapshot.latest {
                case .value(let sample):
                    let parts = MetricFormatter.value(sample.value)
                    reading(parts.main, detail: parts.detail, time: MetricFormatter.sampleTime(sample.endDate))
                    Text(sample.sourceLabel)
                        .font(.footnote).foregroundStyle(HealthStyle.muted)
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
                    .font(.subheadline)
                    .foregroundStyle(HealthStyle.muted)
                    .monospacedDigit()
            }
        }
    }

    private func reading(_ main: String, detail: String = "", time: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ReadingLine(value: main, unit: detail)
            Text(time).font(.footnote).foregroundStyle(HealthStyle.muted)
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
