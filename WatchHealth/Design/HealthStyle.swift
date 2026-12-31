import SwiftUI
import UIKit

enum HealthStyle {
    static let canvas = adaptive(0xF0F6F4, dark: 0x101B1C)
    static let surface = adaptive(0xFFFFFF, dark: 0x1C2A2C)
    static let ink = adaptive(0x173735, dark: 0xEFFAF7)
    static let muted = adaptive(0x536D6A, dark: 0xB4CDCA)
    static let track = adaptive(0xE7EFED, dark: 0x354849)
    static let teal = adaptive(0x006F62, dark: 0x52DCC7)
    static let purple = adaptive(0x7151BD, dark: 0xB99AFB)
    static let indigo = adaptive(0x504EBB, dark: 0xACABFF)
    static let blue = adaptive(0x2463B9, dark: 0x75B7FF)
    static let rose = adaptive(0xB92E50, dark: 0xFF839C)
    static let amber = adaptive(0x9C5108, dark: 0xFFC15D)
    static let green = adaptive(0x2F742E, dark: 0x98D978)
    static let aqua = adaptive(0x077080, dark: 0x59D2E8)
    static let mint = Color(red: 0.77, green: 1, blue: 0.89)

    private static func adaptive(_ light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

enum HealthDesignTokens {
    static let cardInset: CGFloat = 16
    static let cardCornerRadius: CGFloat = 20
    static let cardSpacing: CGFloat = 12
    static let gridSpacing: CGFloat = 14
    static let sectionSpacing: CGFloat = 16
    static let headingSpacing: CGFloat = 8
    static let iconSize: CGFloat = 26
    static let primaryNumberPointSize: CGFloat = 28
    static let compactRingSize: CGFloat = 82
    static let controlHeight: CGFloat = 44
    static let miniChartHeight: CGFloat = 40
    static let cardTitleFont: Font = .headline.weight(.semibold)
    static let bodyFont: Font = .subheadline
    static let footnoteFont: Font = .caption
    static let primaryNumberFont: Font = .system(.title, design: .rounded, weight: .bold)
}

struct DashboardLayout {
    let typeSize: DynamicTypeSize
    var stacked: Bool { typeSize >= .xLarge }
    var metricColumnCount: Int { stacked ? 1 : 2 }
    var waterColumnCount: Int { typeSize.isAccessibilitySize ? 1 : (stacked ? 2 : 3) }
    var metricColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: HealthDesignTokens.gridSpacing, alignment: .topLeading), count: metricColumnCount)
    }
}

struct AdaptivePickerLayout: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder
    func body(content: Content) -> some View {
        if DashboardLayout(typeSize: typeSize).stacked {
            content.pickerStyle(.inline)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

struct CardRow<Leading: View, Trailing: View>: View {
    private let leading: Leading
    private let trailing: Trailing

    init(@ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                leading.fixedSize()
                Spacer(minLength: 0)
                trailing.fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                leading
                trailing
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HealthCard<Content: View>: View {
    let inset: CGFloat
    private let content: Content

    init(inset: CGFloat = HealthDesignTokens.cardInset, @ViewBuilder content: () -> Content) {
        self.inset = inset
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset)
            .background(HealthStyle.surface, in: RoundedRectangle(cornerRadius: HealthDesignTokens.cardCornerRadius, style: .continuous))
            .shadow(color: .black.opacity(0.045), radius: 8, y: 3)
    }
}

struct IconBadge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = HealthDesignTokens.iconSize

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
    }
}

struct CardHeading: View {
    let title: String
    let symbol: String
    let color: Color
    var font: Font = HealthDesignTokens.cardTitleFont

    var body: some View {
        HStack(spacing: HealthDesignTokens.headingSpacing) {
            IconBadge(symbol: symbol, color: color)
            Text(title).font(font).foregroundStyle(HealthStyle.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

struct ReadingLine: View {
    let value: String
    let unit: String
    var font: Font = HealthDesignTokens.primaryNumberFont
    var unitFont: Font = HealthDesignTokens.footnoteFont.weight(.medium)
    var unitColor: Color = HealthStyle.muted

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 4) { labels }.fixedSize()
            VStack(alignment: .leading, spacing: 3) { labels }
        }
        .monospacedDigit().accessibilityElement(children: .combine)
    }

    @ViewBuilder private var labels: some View {
        Text(value).font(font).lineLimit(1).minimumScaleFactor(0.65)
            .fixedSize(horizontal: false, vertical: true)
        if !unit.isEmpty {
            Text(unit).font(unitFont).foregroundStyle(unitColor).lineLimit(1).minimumScaleFactor(0.65)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StatusBadge: View {
    let title: String
    let color: Color
    var font: Font = HealthDesignTokens.bodyFont.bold()

    var body: some View {
        Text(title).font(font).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct ProgressRing: View {
    let fraction: Double?
    let color: Color
    var width: CGFloat = 6
    var track: Color? = nil
    var endColor: Color? = nil

    var body: some View {
        ZStack {
            Circle().stroke(track ?? color.opacity(0.14), lineWidth: width)
            if let fraction, fraction.isFinite, fraction > 0 {
                Circle()
                    .trim(from: 0, to: CGFloat(min(1, fraction)))
                    .stroke(AngularGradient(colors: [color, endColor ?? color], center: .center),
                            style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .padding(width / 2)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct ProgressTrack: View {
    let fraction: Double?
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(HealthStyle.track)
                if let fraction, fraction.isFinite, fraction > 0 {
                    Capsule().fill(color.gradient)
                        .frame(width: geometry.size.width * CGFloat(min(1, fraction)))
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

struct SignalBars: View {
    let filled: Int?
    let color: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(1...5, id: \.self) { index in
                Capsule().fill(index <= (filled ?? 0) ? color : HealthStyle.track)
                    .frame(width: 5, height: CGFloat(5 + index * 4))
            }
        }
        .accessibilityHidden(true)
    }
}
