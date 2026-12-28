import Foundation
import SwiftUI

@MainActor
struct BreathingCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isPresented = false
    let log: DailyLog

    var body: some View {
        Button { isPresented = true } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("均衡呼吸", systemImage: "wind").font(.title3.bold())
                    Text("吸气 5 秒，呼气 5 秒").font(.subheadline)
                    Text(log.counts.breathingCaption).font(.caption).foregroundStyle(.white.opacity(0.9))
                    Label("开始 1 分钟", systemImage: "play.fill")
                        .font(.subheadline.bold()).padding(.horizontal, 16).frame(minHeight: 44)
                        .background(.white, in: Capsule()).foregroundStyle(Color(red: 0.14, green: 0.34, blue: 0.68))
                        .padding(.top, 6)
                }
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize {
                    BreathBloom().frame(minWidth: 80, idealWidth: 122, maxWidth: 142)
                }
            }
            .foregroundStyle(.white).padding(22)
            .background(breathGradient, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: HealthStyle.blue.opacity(0.17), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
        .fullScreenCover(isPresented: $isPresented) { BreathingView(log: log) }
    }
}

private var breathGradient: LinearGradient {
    LinearGradient(colors: [Color(red: 0.15, green: 0.32, blue: 0.68), Color(red: 0.18, green: 0.42, blue: 0.74)],
                   startPoint: .topLeading, endPoint: .bottomTrailing)
}

private struct BreathBloom: View {
    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size.width
            ZStack {
                ForEach(0..<8, id: \.self) { index in
                    Circle().fill(.white.opacity(0.095))
                        .overlay(Circle().stroke(.white.opacity(0.34), lineWidth: 1))
                        .frame(width: size * 0.64, height: size * 0.64)
                        .offset(y: -size * 0.18)
                        .rotationEffect(.degrees(Double(index) * 45))
                }
                Circle().fill(.white.opacity(0.13)).frame(width: size * 0.36, height: size * 0.36)
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

@MainActor
private struct BreathingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var session = BreathingSession()
    let log: DailyLog

    var body: some View {
        VStack(spacing: 16) {
            GeometryReader { geometry in
                let diameter = min(320, geometry.size.width, geometry.size.height * 0.52)
                ScrollView {
                    practice(diameter: diameter)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            Button(session.finished ? "完成" : "提前结束") {
                let now = ProcessInfo.processInfo.systemUptime
                session.setActive(false, at: now)
                completeIfReady(at: now)
                dismiss()
            }
            .font(.headline).padding(.horizontal, 24).padding(.vertical, 8).frame(minHeight: 52)
            .background(.white, in: Capsule()).foregroundStyle(AppTab.analysis.start)
            .buttonStyle(.plain)
        }
        .multilineTextAlignment(.center).foregroundStyle(.white).padding(20)
        .background { breathGradient.ignoresSafeArea() }
        .onChange(of: phase, initial: true) { _, newPhase in
            let now = ProcessInfo.processInfo.systemUptime
            session.setActive(newPhase == .active, at: now)
            if newPhase != .active { completeIfReady(at: now) }
        }
    }

    private func practice(diameter: CGFloat) -> some View {
        VStack(spacing: 20) {
            Text("均衡呼吸").font(.title2.bold())
            if session.finished {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 76))
                Text("练习完成").font(.largeTitle.bold())
                Text("已记入今天的慢呼吸习惯。")
            } else {
                TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : 1.0 / 30, paused: phase != .active)) { _ in
                    let cycle = session.cycle(at: ProcessInfo.processInfo.systemUptime)
                    VStack(spacing: 18) {
                        BreathBloom().frame(width: diameter, height: diameter)
                            .scaleEffect(reduceMotion ? 1 : 0.56 + 0.44 * cycle.expansion)
                        Text(cycle.inhaling ? "缓缓吸气" : "慢慢呼气").font(.largeTitle.bold())
                        Text("剩余 \(cycle.remaining) 秒").font(.title3.monospacedDigit())
                    }
                    .onChange(of: cycle.remaining, initial: true) { _, seconds in
                        if seconds == 0 { completeIfReady(at: ProcessInfo.processInfo.systemUptime) }
                    }
                }
            }
        }
    }

    private func completeIfReady(at uptime: TimeInterval) {
        if session.complete(at: uptime) { log.record { $0.finishBreathing() } }
    }
}
