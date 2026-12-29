import HealthKit
import SwiftUI

struct BodyMetricCard: View {
    @ScaledMetric(relativeTo: .footnote) private var chartHeight: CGFloat = 54
    let metric: HealthMetric
    let snapshot: MetricSnapshot?
    let history: MetricHistory?
    let placeholder: String
    let canOpen: Bool
    let historyMessage: String?

    private var identifier: HKQuantityTypeIdentifier { HKQuantityTypeIdentifier(rawValue: metric.id) }

    private var sample: MetricSample? {
        guard let snapshot, case .value(let latest) = snapshot.latest else { return nil }
        return latest
    }

    private var number: Double? {
        guard let sample, case .quantity(let value, let unit) = sample.value else { return nil }
        return unit.displayValue(value)
    }

    private var time: String {
        if let sample { return MetricFormatter.sampleTime(sample.endDate) }
        return placeholder
    }

    private var title: String {
        switch identifier {
        case .heartRateVariabilitySDNN: return "心率变异性"
        case .oxygenSaturation: return "血氧"
        default: return metric.title
        }
    }

    private var tint: Color {
        switch identifier {
        case .heartRateVariabilitySDNN, .bodyMass: return HealthStyle.teal
        case .respiratoryRate, .oxygenSaturation: return HealthStyle.blue
        case .appleSleepingWristTemperature: return HealthStyle.amber
        case .vo2Max, .walkingHeartRateAverage: return HealthStyle.purple
        default: return HealthStyle.rose
        }
    }

    var body: some View {
        HealthCard(inset: 16) {
            VStack(alignment: .leading, spacing: 12) {
                MetricCardHeading(title: title, symbol: metric.symbol, color: tint, canOpen: canOpen)
                let parts = sample.map { MetricFormatter.value($0.value) }
                ReadingLine(value: parts?.main ?? "—", unit: parts?.detail ?? "")
                if identifier == .oxygenSaturation || identifier == .vo2Max {
                    if number != nil { chart.frame(minHeight: chartHeight) }
                    if let historyMessage {
                        Text(historyMessage).font(.footnote).foregroundStyle(HealthStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if identifier == .vo2Max, number != nil {
                        Text("最新值分段").font(.footnote).foregroundStyle(HealthStyle.muted)
                    }
                } else if let historyMessage {
                    Text(historyMessage).font(.footnote).foregroundStyle(HealthStyle.muted)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: chartHeight)
                } else {
                    chart.frame(height: chartHeight)
                    if let summary = history?.weekSummary(for: metric) {
                        Text(summary).font(.footnote).foregroundStyle(HealthStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(time).font(.footnote).foregroundStyle(HealthStyle.muted)
                if let sample {
                    Text(sample.sourceLabel).font(.footnote).foregroundStyle(HealthStyle.muted)
                }
                if let snapshot, canOpen {
                    Text(MetricFormatter.summary(snapshot.today, for: metric))
                        .font(.subheadline).foregroundStyle(HealthStyle.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var chart: some View {
        let values = history?.week ?? []
        switch identifier {
        case .heartRateVariabilitySDNN, .respiratoryRate, .heartRateRecoveryOneMinute:
            Sparkline(values: values, color: tint, style: .bars).equatable()
        case .restingHeartRate:
            Sparkline(values: values, color: tint, baseline: history?.baseline).equatable()
        case .appleSleepingWristTemperature:
            Sparkline(values: values, color: tint, style: .dots, baseline: history?.baseline).equatable()
        case .walkingHeartRateAverage:
            Sparkline(values: values, color: tint, style: .dashed).equatable()
        case .oxygenSaturation:
            let reference = (history?.baseline).map { "常态 \(MetricFormatter.number($0))%" }
            VStack(spacing: 2) {
                RangeLocator(value: number, reference: history?.baseline, range: 85...100, color: tint)
                HStack(spacing: 4) {
                    Text("85%")
                    Spacer(minLength: 0)
                    Text("100%")
                }
                if let reference {
                    Text(reference).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.footnote).foregroundStyle(HealthStyle.muted)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("血氧刻度，85% 至 100%")
            .accessibilityValue(Text(reference ?? ""))
        case .vo2Max:
            UptakeScale(selected: OxygenUptakeBand(value: number))
        default:
            Sparkline(values: values, color: tint).equatable()
        }
    }
}
