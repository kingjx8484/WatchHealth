import SwiftUI

struct Sparkline: View {
    enum Style: Equatable { case bars, line, dashed, dots }

    let values: [Double?]
    let color: Color
    var style: Style = .line
    var baseline: Double? = nil

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
            let valid = values.compactMap { $0 }.filter(\.isFinite)
            let reference = baseline.flatMap { $0.isFinite ? $0 : nil }
            let bounds = valid + [reference].compactMap { $0 }
            let slot = size.width / CGFloat(max(values.count, 1))
            guard !valid.isEmpty, let low = bounds.min(), let high = bounds.max() else {
                var placeholder = Path()
                placeholder.move(to: CGPoint(x: 0, y: size.height / 2))
                placeholder.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(placeholder, with: .color(HealthStyle.track),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [5, 6]))
                return
            }
            func ordinate(_ value: Double) -> CGFloat {
                let ratio = DashboardMath.position(value, in: low...high)
                return min(5, size.height / 2) + max(0, size.height - 12) * CGFloat(1 - ratio)
            }
            if let reference {
                var guide = Path()
                let height = ordinate(reference)
                guide.move(to: CGPoint(x: 0, y: height))
                guide.addLine(to: CGPoint(x: size.width, y: height))
                context.stroke(guide, with: .color(HealthStyle.muted.opacity(0.65)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            var line = Path()
            var connected = false
            for (index, value) in values.enumerated() {
                guard let value, value.isFinite else { connected = false; continue }
                let point = CGPoint(x: (CGFloat(index) + 0.5) * slot, y: ordinate(value))
                if style == .bars {
                    let width = min(slot * 0.6, 13)
                    let rect = CGRect(x: point.x - width / 2, y: point.y, width: width, height: size.height - point.y)
                    context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(color.opacity(0.85)))
                } else {
                    if connected { line.addLine(to: point) } else { line.move(to: point) }
                    connected = true
                    let radius: CGFloat = style == .dots ? 3.8 : 2.4
                    let mark = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: mark), with: .color(color))
                }
            }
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
    let selected: OxygenUptakeBand?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(OxygenUptakeBand.allCases, id: \.rawValue) { band in
                let active = band == selected
                VStack(spacing: 6) {
                    Capsule().fill(active ? HealthStyle.purple : HealthStyle.track).frame(height: 7)
                    Text(band.title).font(.caption2.weight(active ? .bold : .regular))
                        .foregroundStyle(active ? HealthStyle.purple : HealthStyle.muted)
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(selected?.title ?? "暂无分段数据")
    }
}
