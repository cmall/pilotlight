import Foundation
import IOKit.pwr_mgt

/// Shares this Mac without anyone logged in. `mac-service.sh` keeps a copy of
/// the app in `folder` and has launchd run it as `Pilotlight -service <config>`:
/// no windows, no menu bar icon, no monitoring of other machines.
nonisolated enum BackgroundService {
    static let folder = URL(filePath: "/Library/Application Support/Pilotlight")
    static let launchdFile = "/Library/LaunchDaemons/com.rosserlabs.pilotlight.service.plist"

    /// This process is the service.
    static let isRunning = CommandLine.arguments.dropFirst().first == "-service"

    /// The service shares this Mac, so the app doesn't have to.
    static var isInstalled: Bool {
        #if APPSTORE
        false
        #else
        FileManager.default.fileExists(atPath: launchdFile)
        #endif
    }

    /// Written by `mac-service.sh`; anything missing gets the app's own default.
    struct Config: Decodable, Equatable {
        var networkKey: String
        var agentID: String
        var name: String?
        var port: UInt16?
        var keepTailscaleRunning: Bool?
        var watchMedia: Bool?
        var speedTestsEnabled: Bool?
        var speedTestHours: Int?
        /// Where restarts and internet outages are kept.
        var data: String?
    }

    static func readConfig(_ url: URL) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
    }
}

#if !APPSTORE
extension BackgroundService {
    @MainActor private static var agent: AgentService?
    @MainActor private static var power: PowerWatcher?
    @MainActor private static var stop: DispatchSourceSignal?

    @MainActor static func run() -> Never {
        let config: Config
        do {
            guard CommandLine.arguments.count > 2 else { throw CocoaError(.fileNoSuchFile) }
            config = try readConfig(URL(filePath: CommandLine.arguments[2]))
        } catch {
            FileHandle.standardError.write(Data("Pilotlight: can't read the service's settings: \(error)\n".utf8))
            exit(1)
        }
        let data = config.data.map { URL(filePath: $0) } ?? RestartTracker.defaultDirectory
        let agent = AgentService(restartTracker: RestartTracker(directory: data),
                                 internet: InternetMonitor(store: data.appending(path: "internet.json")),
                                 seesAllUsers: true)
        self.agent = agent
        agent.keepTailscaleRunning = config.keepTailscaleRunning ?? false
        agent.media.configure(enabled: config.watchMedia ?? true, overrides: [:], secrets: [:])
        agent.internet.speedTestsEnabled = config.speedTestsEnabled ?? true
        agent.internet.speedTestInterval = TimeInterval(max(1, config.speedTestHours ?? 6)) * 3600
        agent.configure(.init(enabled: true, name: config.name ?? AppSettings.computerName,
                              port: config.port ?? Transport.defaultPort,
                              networkKey: config.networkKey, agentID: config.agentID))
        power = PowerWatcher { agent.setAsleep($0) }

        // launchd asks it to stop when the Mac shuts down, and when it's updated.
        // After an update it's back within seconds and this note is replaced.
        signal(SIGTERM, SIG_IGN)
        stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        stop?.setEventHandler {
            MainActor.assumeIsolated { agent.serviceWillStop() }
            exit(0)
        }
        stop?.resume()
        RunLoop.main.run()
        exit(0)
    }
}

/// Sleep and wake for a process outside any login session, where
/// NSWorkspace doesn't announce them.
final class PowerWatcher {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    private let onChange: (Bool) -> Void
    private var root: io_connect_t = 0
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0

    /// Lives as long as the service; it never unregisters.
    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        root = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { context, _, message, argument in
            guard let context else { return }
            let watcher = Unmanaged<PowerWatcher>.fromOpaque(context).takeUnretainedValue()
            let id = Int(bitPattern: argument)
            MainActor.assumeIsolated { watcher.handle(message, id: id) }
        }, &notifier)
        if let port { IONotificationPortSetDispatchQueue(port, .main) }
    }

    // IOMessage.h defines these with a macro Swift can't import.
    private static let canSleep: UInt32 = 0xE000_0270
    private static let willSleep: UInt32 = 0xE000_0280
    private static let hasPoweredOn: UInt32 = 0xE000_0300

    private func handle(_ message: UInt32, id: Int) {
        switch message {
        case Self.canSleep:
            IOAllowPowerChange(root, id)
        case Self.willSleep:
            onChange(true)
            // Time for the goodbye to reach the monitors; macOS waits up to 30 s.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [root] in IOAllowPowerChange(root, id) }
        case Self.hasPoweredOn:
            onChange(false)
        default:
            break
        }
    }
}
#endif
