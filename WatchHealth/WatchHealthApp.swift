import Foundation
import SwiftUI
import UIKit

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
final class WatchHealthDelegate: NSObject, UIApplicationDelegate {
    let home = HomeModel()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        home.prepareWatch()
        Task.detached(priority: .utility) { _ = ExportFile.directory }
        Task { await home.retryPendingSyncs() }
        return true
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        Task { await home.retryPendingSyncs() }
    }

    func applicationSignificantTimeChange(_ application: UIApplication) {
        guard application.applicationState == .active else { return }
        Task { await home.refresh() }
    }
}
