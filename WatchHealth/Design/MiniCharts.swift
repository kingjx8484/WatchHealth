import SwiftUI

struct SparklineScale {
    let domain: ClosedRange<Double>
    let reference: Double?

    init?(values: [Double?], baseline: Double?) {
        var low = Double.infinity
        var high = -Double.infinity
        for case let value? in values where value.isFinite {
            low = min(low, value)
            high = max(high, value)
        }
        guard low <= high else { return nil }
        if let baseline, baseline.isFinite {
            reference = baseline
            domain = min(low, baseline)...max(high, baseline)
        } else {
            reference = nil
            domain = low...high
        }
    }
}

struct Sparkline: View, Equatable {
    enum Style: Equatable { case bars, line, dashed, dots }

    let values: [Double?]
    let color: Color
    var style: Style = .line
    var baseline: Double? = nil

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
            guard let scale = SparklineScale(values: values, baseline: baseline) else {
                var placeholder = Path()
                placeholder.move(to: CGPoint(x: 0, y: size.height / 2))
                placeholder.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(placeholder, with: .color(HealthStyle.track),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [5, 6]))
                return
            }
            let slot = size.width / CGFloat(values.count)
            func ordinate(_ value: Double) -> CGFloat {
                let ratio = DashboardMath.position(value, in: scale.domain)
                return min(5, size.height / 2) + max(0, size.height - 12) * CGFloat(1 - ratio)
            }
            if let reference = scale.reference {
                var guide = Path()
                let height = ordinate(reference)
                guide.move(to: CGPoint(x: 0, y: height))
                guide.addLine(to: CGPoint(x: size.width, y: height))
                context.stroke(guide, with: .color(HealthStyle.muted.opacity(0.65)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            var marks = Path()
            var line = Path()
            var connected = false
            for (index, value) in values.enumerated() {
                guard let value, value.isFinite else { connected = false; continue }
                let point = CGPoint(x: (CGFloat(index) + 0.5) * slot, y: ordinate(value))
                if style == .bars {
                    let width = min(slot * 0.6, 13)
                    let rect = CGRect(x: point.x - width / 2, y: point.y, width: width, height: size.height - point.y)
                    marks.addRoundedRect(in: rect, cornerSize: CGSize(width: width / 2, height: width / 2))
                } else {
                    if style != .dots {
                        if connected { line.addLine(to: point) } else { line.move(to: point) }
                        connected = true
                    }
                    let radius: CGFloat = style == .dots ? 3.8 : 2.4
                    let mark = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
                    marks.addEllipse(in: mark)
                }
            }
            context.fill(marks, with: .color(style == .bars ? color.opacity(0.85) : color))
            if style == .line || style == .dashed {
                context.stroke(line, with: .color(color), style: StrokeStyle(
                    lineWidth: 2.4, lineCap: .round, lineJoin: .round, dash: style == .dashed ? [4, 4] : []
                ))
            }
        }
        .accessibilityHidden(true)
    }
}

struct RangeLocator: View {
    let value: Double?
    let reference: Double?
    let range: ClosedRange<Double>
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let span = max(0, geometry.size.width - 14)
            ZStack(alignment: .leading) {
                Capsule().fill(HealthStyle.track).frame(height: 7)
                if let value, value.isFinite {
                    Capsule().fill(color.opacity(0.23)).frame(height: 7)
                    if let reference, reference.isFinite {
                        Capsule().fill(HealthStyle.muted).frame(width: 2, height: 17)
                            .offset(x: 6 + span * position(reference))
                    }
                    Circle().fill(color).frame(width: 14, height: 14)
                        .overlay(Circle().stroke(HealthStyle.surface, lineWidth: 2))
                        .offset(x: span * position(value))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }

    private func position(_ number: Double) -> CGFloat {
        CGFloat(DashboardMath.position(number, in: range))
    }
}

struct UptakeScale: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let selected: OxygenUptakeBand?

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            ForEach(OxygenUptakeBand.allCases, id: \.rawValue) { band in
                let active = band == selected
                VStack(spacing: 6) {
                    Capsule().fill(active ? HealthStyle.purple : HealthStyle.track).frame(height: 7)
                    Text(band.title).font(.footnote.weight(active ? .bold : .regular))
                        .foregroundStyle(active ? HealthStyle.purple : HealthStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(selected?.title ?? "暂无分段数据")
    }
}
