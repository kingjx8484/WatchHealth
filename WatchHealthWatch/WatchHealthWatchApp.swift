import Foundation
import SwiftUI

@main
@MainActor
struct WatchHealthWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var receiver = WatchSnapshotReceiver()

    var body: some Scene {
        WindowGroup {
            TimelineView(.everyMinute) { context in
                let snapshot = receiver.snapshot
                let display = WatchSnapshotDisplay(date: context.date, snapshot: snapshot)
                VStack(spacing: 6) {
                    if receiver.activationFailed {
                        Button("同步失败，点此重试") { receiver.activate() }
                            .font(.footnote)
                    }
                    if let notice = display.notice, !receiver.activationFailed {
                        ScrollView {
                            VStack(spacing: 8) {
                                Image(systemName: "iphone").font(.title).foregroundStyle(.mint)
                                Text(notice.rawValue).font(.headline)
                                Text(notice.hint).font(.footnote).foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.center)
                        }
                    } else if display.notice == nil, let snapshot {
                        WatchStatusView(snapshot: snapshot)
                            .privacySensitive()
                    }
                }
            }
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .onChange(of: scenePhase, initial: true) {
                if scenePhase == .active { receiver.activate() }
            }
        }
        .backgroundTask(.watchConnectivity) { [receiver] in
            await receiver.receiveBackgroundUpdate()
        }
    }
}
