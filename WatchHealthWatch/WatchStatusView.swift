import SwiftUI

struct WatchStatusView: View {
    let snapshot: WatchSnapshot

    private var stateColor: Color {
        switch snapshot.state {
        case .great: return .green
        case .steady: return .mint
        case .elevated: return .orange
        case .high: return .pink
        case nil: return .gray
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    recoveryRing
                    VStack(spacing: 4) {
                        Text("今日状态").font(.caption2).foregroundStyle(.secondary)
                        Text(snapshot.stateText).font(.headline).foregroundStyle(stateColor)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
                metric("睡眠", symbol: "bed.double.fill", color: .indigo, value: snapshot.sleepText)
                metric("步数", symbol: "figure.walk", color: .mint, value: snapshot.steps.map { "\($0) 步" } ?? "—")
                Text("更新于 \(snapshot.updatedAt, format: .dateTime.hour().minute())")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            .padding(.horizontal, 4)
        }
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
        .frame(width: 66, height: 66).padding(3)
        .accessibilityElement(children: .combine)
    }

    private func metric(_ title: String, symbol: String, color: Color, value: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 20).accessibilityHidden(true)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text(value).fontWeight(.semibold)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }
}
