import SwiftUI

@main
enum Main {
    static func main() {
        #if DEBUG
        CloudSelfTest.runIfAsked()
        #endif
        #if !APPSTORE
        if BackgroundService.isRunning { BackgroundService.run() }
        #endif
        PilotlightApp.main()
    }
}

struct PilotlightApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Pilotlight", id: "dashboard") {
            ContentView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 520)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            if model.updater.isAvailable {
                CommandGroup(after: .appInfo) {
                    Button("Check for Updates…") { model.updater.checkForUpdates() }
                }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra {
            MenuBarView()
                .environment(model)
        } label: {
            Image(systemName: model.monitor.downCount > 0 ? "exclamationmark.triangle.fill" : "flame")
                .accessibilityLabel(model.monitor.downCount > 0 ? "Pilotlight: a server is down" : "Pilotlight")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        model.start()
        #if DEBUG
        DebugSnapshot.startIfAsked()
        #endif
        // When running headless on a server, start in the menu bar only.
        if !model.settings.showInDock && !model.needsSetup {
            DispatchQueue.main.async {
                for window in NSApp.windows where window.identifier?.rawValue == "dashboard" {
                    window.close()
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.appWillTerminate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

#if DEBUG
/// `Pilotlight -snapshot <folder>`: pictures of every page, then quits.
enum DebugSnapshot {
    static var page: ((SidebarItem) -> Void)?

    static func startIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "-snapshot"), i + 1 < args.count else { return }
        let folder = URL(filePath: args[i + 1])
        Task {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "dashboard" }) else { return }
            try? await Task.sleep(for: .seconds(20))
            for dark in [true, false] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let servers = AppModel.shared.monitor.sortedServers
                let pages: [(String, SidebarItem)] = [("overview", .overview), ("media", .media), ("internet", .internet)]
                    + servers.map { ($0.name, .server($0.id)) }
                for (name, item) in pages {
                    page?(item)
                    try? await Task.sleep(for: .seconds(2))
                    guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: folder.appending(path: "\(dark ? "dark" : "light")-\(name).png"))
                }
            }
            // The sidebar's glass hides it in the pictures above.
            func table(in view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(table).first }
            if let list = window.contentView.flatMap(table), let rep = list.bitmapImageRepForCachingDisplay(in: list.bounds) {
                list.cacheDisplay(in: list.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "sidebar.png"))
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
