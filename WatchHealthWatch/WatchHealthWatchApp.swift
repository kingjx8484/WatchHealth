#if os(watchOS)
import Foundation
import SwiftUI

@main
@MainActor
struct WatchHealthWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.timeZone) private var timeZone
    @StateObject private var receiver = WatchSnapshotReceiver()

    var body: some Scene {
        WindowGroup {
            let dates = WatchSnapshotDisplay.statusDates(snapshot: receiver.snapshot, water: receiver.water, at: Date())
            TimelineView(.explicit(dates)) { context in
                WatchStatusView(receiver: receiver, date: context.date)
            }
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .onChange(of: scenePhase, initial: true) {
                if scenePhase == .active { receiver.activate() }
            }
            .onChange(of: timeZone) { oldZone, newZone in
                receiver.timeZoneChanged(from: oldZone, to: newZone)
            }
        }
        .backgroundTask(.watchConnectivity) { [receiver] in
            await receiver.receiveBackgroundUpdate()
        }
    }
}
#endif
