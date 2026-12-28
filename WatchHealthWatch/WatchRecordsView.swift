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
                HStack(spacing: 8) {
                    ZStack {
                        Circle().stroke(.blue.opacity(0.25), lineWidth: 4)
                        Circle().trim(from: 0, to: CGFloat(water.fraction)).stroke(.cyan, lineWidth: 4)
                            .rotationEffect(.degrees(-90))
                        Image(systemName: "drop.fill").foregroundStyle(.cyan)
                    }.frame(width: 34, height: 34).padding(2).accessibilityHidden(true)
                    VStack(spacing: 1) {
                        Text("今日喝水").font(.caption2).foregroundStyle(.secondary)
                        Text("\(water.amount) / \(water.goal) 毫升").font(.footnote.bold())
                    }
                }.accessibilityElement(children: .combine)
            } else {
                Text("喝水 · 进度待同步").font(.footnote)
            }
            Button { receiver.drink(amount) } label: {
                VStack(spacing: 1) {
                    Text("喝水 +1 杯").bold()
                    Text("\(amount) 毫升").font(.caption2)
                }
            }.tint(.blue)
            .disabled(receiver.outbox == nil)
            WatchRecordFeedback(receiver: receiver)
            Button("选择杯量") { picking = true }
            Button("开始慢呼吸 · 1 分钟") { breathing = true }.tint(.teal)
                .disabled(receiver.outbox == nil)
            if receiver.outbox == nil {
                Button("重试读取记录") { receiver.activate() }.font(.caption2)
            } else if receiver.outbox?.pending.isEmpty == false {
                Button("重试同步记录") { receiver.flush(manual: true) }.font(.caption2)
            }
        }
        .font(.footnote)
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
        if receiver.outbox == nil {
            Text("待同步记录读取失败，暂时无法添加。").font(.caption2)
        } else if let pending = receiver.outbox?.pending, let latest = pending.last {
            Text(latest.message).font(.caption2).fixedSize(horizontal: false, vertical: true)
            if pending.count > 1 {
                Text("共 \(pending.count) 笔待确认").font(.caption2).foregroundStyle(.secondary)
            }
        }
        if let message = receiver.recordMessage {
            Text(message).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                        ZStack {
                            Circle().fill(.teal.opacity(0.4))
                                .scaleEffect(reduceMotion ? 1 : 0.6 + 0.4 * cycle.expansion)
                            Text(cycle.inhaling ? "吸气" : "呼气").font(.headline)
                        }.frame(width: 74, height: 74)
                        Text("剩余 \(cycle.remaining) 秒").font(.footnote).monospacedDigit()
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
