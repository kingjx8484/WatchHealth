import SwiftUI
import UIKit

@main
@MainActor
struct WatchHealthApp: App {
    @UIApplicationDelegateAdaptor(WatchHealthDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(delegate.home)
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
        home.restoreObservers()
        return true
    }
}
