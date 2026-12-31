#if os(watchOS)
import Foundation
import SwiftUI
import WatchKit

@MainActor
struct WatchRecordsView: View {
    @ObservedObject var receiver: WatchSnapshotReceiver
    let date: Date
    @AppStorage(WaterServing.watchKey) private var stored = WaterServing.standard
    @State private var picking = false
    @State private var breathing = false

    private var amount: Int { WaterServing.watchSelection(stored) }

    var body: some View {
        VStack(spacing: 6) {
            if let water = receiver.water, water.isCurrent(at: date) {
                let ring = ZStack {
                    Circle().stroke(.blue.opacity(0.25), lineWidth: 4)
                    Circle().trim(from: 0, to: CGFloat(water.fraction)).stroke(.cyan, lineWidth: 4)
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "drop.fill").foregroundStyle(.cyan)
                }.frame(width: 42, height: 42).padding(2).accessibilityHidden(true)
                let progress = VStack(spacing: 4) {
                    Text("今日喝水").font(.caption).foregroundStyle(.secondary)
                    Text("\(water.amount) / \(water.goal) 毫升").font(.title3.bold())
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { ring; progress }.fixedSize()
                    VStack(spacing: 6) { ring; progress }.fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("喝水 · 进度待同步").font(.footnote)
            }
            Button { receiver.drink(amount) } label: {
                VStack(spacing: 1) {
                    Text("喝水 +1 杯").font(.headline)
                    Text("\(amount) 毫升").font(.body)
                }
            }.tint(.blue)
            .disabled(receiver.outbox == nil)
            WatchRecordFeedback(receiver: receiver)
            Button("选择杯量") { picking = true }
            Button("开始慢呼吸 · 1 分钟") { breathing = true }.tint(.teal)
                .disabled(receiver.outbox == nil || receiver.pendingBreathing != nil)
            if receiver.outbox == nil {
                Button("重试读取记录") { receiver.activate() }
            } else if receiver.outbox?.pending.isEmpty == false {
                Button("重试同步记录") { receiver.flush(manual: true) }
            }
        }
        .font(.body).lineLimit(nil)
        .sheet(isPresented: $picking) {
            VStack {
                Picker("每杯毫升", selection: Binding(get: { amount }, set: { stored = $0 })) {
                    ForEach(WaterServing.presets, id: \.self) { value in
                        Text("\(value) 毫升").tag(value)
                    }
                }.pickerStyle(.wheel)
                Button("完成") { picking = false }
            }
        }
        .sheet(isPresented: $breathing) {
            WatchBreathingView(receiver: receiver)
        }
    }
}

@MainActor
private struct WatchRecordFeedback: View {
    @ObservedObject var receiver: WatchSnapshotReceiver

    var body: some View {
        if receiver.pendingBreathing != nil {
            Text("练习已完成，尚未确认保存。请在退出应用前重试。")
                .font(.body).fixedSize(horizontal: false, vertical: true)
            Button("重试保存慢呼吸") { receiver.retryBreathingSave() }
        }
        if receiver.outbox == nil {
            Text("待同步记录读取失败，暂时无法添加。").font(.caption)
        } else if let pending = receiver.outbox?.pending, let latest = pending.last {
            Text(latest.message).font(.caption).fixedSize(horizontal: false, vertical: true)
            if pending.count > 1 {
                Text("共 \(pending.count) 笔待确认").font(.caption).foregroundStyle(.secondary)
            }
        }
        if let message = receiver.recordMessage {
            Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let review = receiver.outbox?.reviewMessage {
            Text(review).font(.body).fixedSize(horizontal: false, vertical: true)
            Button("已在手机核对") { receiver.confirmReview() }
        }
    }
}

@MainActor
private struct WatchBreathingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var session = BreathingSession()
    @ObservedObject var receiver: WatchSnapshotReceiver

    var body: some View {
        ScrollView {
            if session.finished {
                Text("练习完成").font(.headline)
                WatchRecordFeedback(receiver: receiver)
            } else {
                TimelineView(.animation(minimumInterval: 0.25, paused: phase != .active)) { _ in
                    let cycle = session.cycle(at: ProcessInfo.processInfo.systemUptime)
                    VStack(spacing: 6) {
                        Text(cycle.inhaling ? "吸气" : "呼气").font(.headline)
                            .frame(minWidth: 74, minHeight: 74)
                            .background {
                                Circle().fill(.teal.opacity(0.4))
                                    .scaleEffect(reduceMotion ? 1 : 0.6 + 0.4 * cycle.expansion)
                            }
                        Text("剩余 \(cycle.remaining) 秒").font(.title3.bold()).monospacedDigit()
                    }
                    .onChange(of: cycle.inhaling, initial: true) { _, inhaling in
                        if phase == .active, cycle.remaining > 0 {
                            WKInterfaceDevice.current().play(inhaling ? .directionUp : .directionDown)
                        }
                    }
                    .onChange(of: cycle.remaining) { _, remaining in
                        if remaining == 0 { completeIfReady() }
                    }
                }
            }
            Button(session.finished ? "完成" : "提前结束") {
                pause()
                dismiss()
            }.font(.footnote)
        }
        .onChange(of: phase, initial: true) { _, newPhase in
            session.setActive(newPhase == .active, at: ProcessInfo.processInfo.systemUptime)
            if newPhase != .active { completeIfReady() }
        }
        .onDisappear { pause() }
    }

    private func pause() {
        session.setActive(false, at: ProcessInfo.processInfo.systemUptime)
        completeIfReady()
    }

    private func completeIfReady() {
        if let event = session.completedCheckIn(at: ProcessInfo.processInfo.systemUptime, now: Date(), timeZone: .current) {
            receiver.record(event)
        }
    }
}
#endif
