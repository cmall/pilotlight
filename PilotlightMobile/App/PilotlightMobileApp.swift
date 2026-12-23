import SwiftUI
import UserNotifications

@main
struct PilotlightMobileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.open($0) }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.enteredBackground()
            default: break
            }
        }
        .backgroundTask(.appRefresh(AppModel.refreshTask)) {
            await AppModel.shared.scheduleRefresh()
            await AppModel.shared.backgroundRefresh()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        #if DEBUG
        DebugLaunch.apply(to: AppModel.shared)
        #endif
        return true
    }

    /// An iCloud push: refresh the widgets and the alert log while we're awake.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await AppModel.shared.backgroundRefresh()
        return .newData
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        await MainActor.run { AppModel.shared.tab = .alerts }
    }
}

#if DEBUG
/// Launch arguments for screenshots: -pair <link> -tab <name> -server <name> -widgets
enum DebugLaunch {
    static var showsWidgets: Bool { CommandLine.arguments.contains("-widgets") }
    static var server: String? { value("-server") }

    static func value(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func apply(to model: AppModel) {
        if let text = value("-pair"), let link = URL(string: text).flatMap(PairingLink.init(url:)) { model.pair(link) }
        if let tab = value("-tab").flatMap(AppTab.init(rawValue:)) { model.tab = tab }
    }
}
#endif
