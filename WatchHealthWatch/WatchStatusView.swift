#if os(watchOS)
import SwiftUI

struct WatchStatusView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let snapshot: WatchSnapshot
    let scoreText: String

    private var stateColor: Color {
        switch snapshot.state {
        case .great: return .green
        case .steady: return .mint
        case .elevated: return .orange
        case .high: return .pink
        case nil: return .secondary
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            if typeSize >= .xLarge {
                stackedSummary
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        recoveryRing
                        stateLabel
                    }.fixedSize()
                    stackedSummary
                }
            }
            metric("睡眠", symbol: "bed.double.fill", color: .cyan, value: snapshot.sleepText)
            metric("步数", symbol: "figure.walk", color: .mint, value: snapshot.stepsText)
            Text("更新于 \(snapshot.updatedAt, format: .dateTime.hour().minute())")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
    }

    private var stateLabel: some View {
        VStack(spacing: 4) {
            Text("今日状态").font(.caption2).foregroundStyle(.secondary)
            Text(snapshot.stateText).font(.headline).foregroundStyle(stateColor)
        }.accessibilityElement(children: .combine)
    }

    private var stackedSummary: some View {
        VStack(spacing: 8) {
            Text(scoreText).font(.headline).foregroundStyle(.mint)
            stateLabel
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var recoveryRing: some View {
        ZStack {
            Circle().stroke(.mint.opacity(0.2), lineWidth: 5)
            if let score = snapshot.recoveryScore {
                Circle().trim(from: 0, to: CGFloat(score) / 100)
                    .stroke(.mint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                Text("恢复分").font(.caption2)
                Text(snapshot.recoveryScore.map { String($0) } ?? "暂无")
                    .font(.system(.title2, design: .rounded, weight: .bold))
            }
        }
        .frame(width: 66, height: 66).padding(3).lineLimit(1).minimumScaleFactor(0.65)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(scoreText))
    }

    private func metric(_ title: String, symbol: String, color: Color, value: String) -> some View {
        let stacked = VStack(spacing: 3) {
            Text(title).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold)
        }.fixedSize(horizontal: false, vertical: true)
        return Group {
            if typeSize >= .xLarge {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        Image(systemName: symbol).foregroundStyle(color).frame(width: 20)
                        Text(title).foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        Text(value).fontWeight(.semibold)
                    }.fixedSize(horizontal: true, vertical: false)
                    stacked
                }
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value))
    }
}
#endif
