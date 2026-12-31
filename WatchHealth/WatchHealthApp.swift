import Foundation
import SwiftUI
import UIKit
import UserNotifications

@main
@MainActor
struct WatchHealthApp: App {
    @UIApplicationDelegateAdaptor(WatchHealthDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            TabShell()
                .environment(delegate.home)
                .environment(\.locale, Locale(identifier: "zh_CN"))
        }
    }
}

@MainActor
final class WatchHealthDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let home = HomeModel()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        home.prepareWatch()
        Task.detached(priority: .utility) { _ = ExportFile.directory }
        Task { await home.retryPendingSyncs() }
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let identifier = notification.request.identifier
        guard identifier.hasPrefix(WaterReminderPlan.prefix) else { return [.banner, .sound] }
        return await MainActor.run {
            self.home.waterReminders.shouldPresent(identifier) ? [.banner, .sound] : []
        }
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        Task { await home.retryPendingSyncs() }
    }

    func applicationSignificantTimeChange(_ application: UIApplication) {
        guard application.applicationState == .active else { return }
        Task { await home.refresh() }
    }
}
