#if os(watchOS)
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
                ScrollView {
                    VStack(spacing: 8) {
                        if receiver.activationFailed {
                            Text("同步失败").font(.footnote)
                            Button("重试同步") { receiver.activate() }.font(.footnote)
                        }
                        if let notice = display.notice {
                            VStack(spacing: 8) {
                                Image(systemName: "iphone").font(.title).foregroundStyle(.mint)
                                    .accessibilityHidden(true)
                                Text(notice.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
                                Text(notice.hint).font(.footnote).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        } else if let snapshot {
                            WatchStatusView(snapshot: snapshot, scoreText: display.scoreText)
                                .privacySensitive()
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 4)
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
#endif
