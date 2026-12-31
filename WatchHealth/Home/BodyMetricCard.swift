import HealthKit
import SwiftUI

struct BodyMetricCard: View {
    private let chartHeight = HealthDesignTokens.miniChartHeight
    let metric: HealthMetric
    let snapshot: MetricSnapshot?
    let history: MetricHistory?
    let placeholder: String
    let canOpen: Bool

    private var identifier: HKQuantityTypeIdentifier { HKQuantityTypeIdentifier(rawValue: metric.id) }

    private var sample: MetricSample? {
        guard let snapshot, case .value(let latest) = snapshot.latest else { return nil }
        return latest
    }

    private var number: Double? {
        let value: MetricValue?
        if let sample {
            value = sample.value
        } else if let snapshot, case .value(let today) = snapshot.today {
            value = today
        } else {
            value = nil
        }
        guard case .quantity(let value, let unit) = value else { return nil }
        return unit.displayValue(value)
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
        HealthCard {
            VStack(alignment: .leading, spacing: HealthDesignTokens.headingSpacing) {
                MetricCardHeading(title: title, symbol: metric.symbol, color: tint, canOpen: canOpen)
                if let parts = MetricCardCopy.reading(for: snapshot) {
                    ReadingLine(value: parts.main, unit: parts.detail)
                    if showsMiniElement { chart.frame(height: chartHeight) }
                } else {
                    ReadingLine(value: "—", unit: "")
                }
                if let status = MetricCardCopy.status(for: snapshot, placeholder: placeholder) {
                    Text(status).font(HealthDesignTokens.footnoteFont).foregroundStyle(HealthStyle.muted)
                        .lineLimit(1).minimumScaleFactor(0.75)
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
                    Text("85%").lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    Text("100%").lineLimit(1).minimumScaleFactor(0.75)
                }
            }
            .font(HealthDesignTokens.footnoteFont).foregroundStyle(HealthStyle.muted)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("血氧刻度，85% 至 100%")
            .accessibilityValue(Text(reference ?? ""))
        case .vo2Max:
            UptakeScale(selected: OxygenUptakeBand(value: number))
        default:
            Sparkline(values: values, color: tint).equatable()
        }
    }

    private var showsMiniElement: Bool {
        identifier == .oxygenSaturation || identifier == .vo2Max || history?.hasWeekData == true
    }
}
