import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case today = "今日"
    case sleep = "睡眠"
    case analysis = "分析"
    case settings = "设置"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .today: return "sun.max.fill"
        case .sleep: return "moon.stars.fill"
        case .analysis: return "chart.bar.fill"
        case .settings: return "gearshape.fill"
        }
    }

    var tint: Color {
        switch self {
        case .today: return HealthStyle.teal
        case .sleep: return HealthStyle.purple
        case .analysis, .settings: return HealthStyle.indigo
        }
    }

    var start: Color {
        switch self {
        case .today: return Color(red: 0.018, green: 0.38, blue: 0.35)
        case .sleep: return Color(red: 0.10, green: 0.08, blue: 0.28)
        case .analysis, .settings: return Color(red: 0.22, green: 0.29, blue: 0.66)
        }
    }

    var end: Color {
        switch self {
        case .today: return Color(red: 0.055, green: 0.445, blue: 0.41)
        case .sleep: return Color(red: 0.29, green: 0.20, blue: 0.54)
        case .analysis, .settings: return Color(red: 0.46, green: 0.35, blue: 0.77)
        }
    }
}

struct HeaderSwitch<Option: Hashable>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var selection: Option
    let options: [Option]
    let tint: Color
    let title: (Option) -> String

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        let shape = RoundedRectangle(cornerRadius: stacked ? 24 : 100, style: .continuous)
        layout {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button { selection = option } label: {
                    Text(title(option)).font(.headline)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(selected ? tint : .white)
                        .background(selected ? Color.white : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4).background(.black.opacity(0.16), in: shape)
        .overlay(shape.stroke(.white.opacity(0.15), lineWidth: 1))
    }
}

struct FloatingTabBar: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var selection: AppTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { tab in
                let active = tab == selection
                Button {
                    selection = tab
                } label: {
                    VStack(spacing: 4) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: tab.symbol).font(.title3.weight(.medium))
                                .frame(minHeight: 21).accessibilityHidden(true)
                        }
                        Text(tab.rawValue).font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(active ? tab.tint : HealthStyle.muted)
                    .background(active ? tab.tint.opacity(0.13) : Color.clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(6)
        .background(HealthStyle.surface, in: Capsule())
        .overlay(Capsule().stroke(HealthStyle.track, lineWidth: 0.7))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 5)
        .frame(maxWidth: 480)
        .padding(.horizontal, typeSize.isAccessibilitySize ? 8 : 22)
        .padding(.vertical, 8)
    }
}

struct DashboardPage<Header: View, Content: View>: View {
    let tab: AppTab
    private let header: Header
    private let content: Content

    init(tab: AppTab, @ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
        self.tab = tab
        self.header = header()
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                    .foregroundStyle(.white)
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.horizontal, HealthDesignTokens.cardInset)
                    .padding(.top, HealthDesignTokens.cardSpacing)
                    .padding(.bottom, 36)
                    .frame(maxWidth: .infinity)
                    .background { HeaderBackdrop(tab: tab).equatable() }
                VStack(alignment: .leading, spacing: HealthDesignTokens.sectionSpacing) { content }
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.horizontal, HealthDesignTokens.cardInset)
                    .padding(.vertical, HealthDesignTokens.sectionSpacing)
                    .frame(maxWidth: .infinity)
                    .background(HealthStyle.canvas, in: UnevenRoundedRectangle(
                        topLeadingRadius: HealthDesignTokens.cardCornerRadius + 8,
                        topTrailingRadius: HealthDesignTokens.cardCornerRadius + 8,
                        style: .continuous
                    ))
                    .padding(.top, -(HealthDesignTokens.cardCornerRadius + 8))
            }
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .background {
            VStack(spacing: 0) {
                tab.start.frame(height: 120)
                HealthStyle.canvas
            }
            .ignoresSafeArea()
        }
        .tint(tab.tint)
    }
}

private struct HeaderBackdrop: View, Equatable {
    let tab: AppTab

    var body: some View {
        ZStack {
            LinearGradient(colors: [tab.start, tab.end], startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                var pattern = Path()
                if tab == .sleep {
                    for index in 1...48 {
                        let horizontal = CGFloat((index * 73) % 101) / 101
                        let vertical = CGFloat((index * index * 13) % 97) / 97
                        let radius: CGFloat = index.isMultiple(of: 6) ? 3 : 1.6
                        let dot = CGRect(x: size.width * horizontal, y: size.height * vertical,
                                         width: radius, height: radius)
                        pattern.addEllipse(in: dot)
                    }
                    context.fill(pattern, with: .color(.white.opacity(0.58)))
                } else {
                    for index in 0..<12 {
                        let shift = CGFloat(index) * 12
                        pattern.move(to: CGPoint(x: -10, y: size.height * 0.7 + shift))
                        pattern.addCurve(to: CGPoint(x: size.width + 10, y: shift - 20),
                                         control1: CGPoint(x: size.width * 0.7, y: size.height + shift),
                                         control2: CGPoint(x: size.width * 0.65, y: shift + 15))
                    }
                    context.stroke(pattern, with: .color(.white.opacity(0.085)), lineWidth: 1)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
