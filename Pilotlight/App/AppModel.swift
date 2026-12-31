import AppKit
import Observation
import ServiceManagement

@Observable
final class AppModel {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    static let shared: AppModel = {
        LegacyMigration.runIfNeeded()
        return AppModel()
    }()

    let settings: AppSettings
    let agent: AgentService
    let monitor: MonitorService
    let alerter: Alerter
    let updater = Updater()

    @ObservationIgnored private var applyTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var ownPicture: DevicePicture?
    @ObservationIgnored private var modelPictures: [String: DevicePicture] = [:]

    init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        agent = AgentService()
        alerter = Alerter(settings: settings)
        monitor = MonitorService(settings: settings, alerter: alerter)
        // Phones read the alert log from whichever Mac they can reach.
        agent.recentAlerts = { [weak self] in Array((self?.monitor.alerts ?? []).prefix(50)) }
        agent.pictures = { [weak self] in self?.picturesForPhones() ?? [] }
        agent.arrangement = { [weak self] in
            self.map(\.monitor.arrangement).flatMap { $0.updated > .distantPast ? $0 : nil }
        }
        monitor.onArrangementChanged = { [weak self] in self?.agent.broadcast($0) }
        monitor.onAlertsChanged = { [weak self] in self?.agent.broadcastAlerts() }
        settings.onChange = { [weak self] in self?.scheduleApply() }
        agent.internet.isAnotherTesting = { [weak self] in
            self?.monitor.servers.values.contains { !$0.isThisMac && $0.isOnline && $0.internet?.speedTestRunning == true } ?? false
        }
    }

    /// This Mac, plus the models of the Macs it knows (older versions don't send their own).
    private func picturesForPhones() -> [DevicePicture] {
        let own = Sysctl.string("hw.model") ?? "Mac"
        if ownPicture == nil, let png = MacPictures.thisMac.flatMap({ MacPictures.png($0) }) {
            ownPicture = DevicePicture(model: own, agentID: settings.agentID, png: png)
        }
        for model in Set(monitor.servers.values.compactMap { $0.info?.model }) where model != own && modelPictures[model] == nil {
            modelPictures[model] = MacPictures.image(model: model).flatMap { MacPictures.png($0) }
                .map { DevicePicture(model: model, png: $0) }
        }
        return [ownPicture].compactMap { $0 } + modelPictures.values
    }

    var alertLog: [AlertRecord] { monitor.alerts }

    /// Sends a test alert everywhere; returns an error message, if any.
    func sendTestAlert() async -> String? {
        let alert = AlertRecord(serverID: settings.agentID, serverName: settings.trimmedName, kind: .test,
                                title: "Pilotlight test alert",
                                body: "Alerts from \(settings.trimmedName) are working.")
        monitor.log(alert)
        return await alerter.sendTest(alert)
    }

    /// What the iPhone app needs to connect to these Macs.
    var pairingLink: PairingLink {
        var hosts = LocalAddresses.tailscale() + settings.manualHosts
        for server in monitor.sortedServers where !server.isThisMac {
            hosts += server.info?.addresses ?? []
            hosts += server.endpoints.filter(\.isManual).map(\.description)
        }
        var seen = Set<String>()
        return PairingLink(networkKey: settings.networkKey, hosts: hosts.filter { seen.insert($0).inserted })
    }

    var needsSetup: Bool { settings.networkKey.isEmpty }

    func start() {
        guard !started else { return }
        started = true
        if settings.notificationsEnabled && settings.monitorOthers {
            alerter.requestNotificationPermission()
        }
        Task { await alerter.cloud.checkAccount() }
        apply()
    }

    func appWillTerminate() {
        agent.appWillTerminate()
    }

    /// Debounced so typing in a text field doesn't restart the listener on every keystroke.
    private func scheduleApply() {
        applyTask?.cancel()
        applyTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.apply()
        }
    }

    func apply() {
        guard started else { return }
        agent.keepTailscaleRunning = settings.keepTailscaleRunning
        agent.configure(.init(
            enabled: settings.shareThisMac && !BackgroundService.isInstalled,
            name: settings.trimmedName,
            port: settings.validPort,
            networkKey: settings.networkKey,
            agentID: settings.agentID))
        monitor.configure(.init(
            enabled: settings.monitorOthers,
            networkKey: settings.networkKey,
            useBonjour: settings.useBonjour,
            manualHosts: settings.manualHosts))
        #if APPSTORE
        agent.media.configure(enabled: false, overrides: [:], secrets: [:])
        agent.internet.speedTestsEnabled = false
        #else
        agent.media.configure(enabled: settings.watchMedia, overrides: settings.serviceOverrides,
                              secrets: settings.serviceSecrets)
        agent.internet.speedTestsEnabled = settings.speedTestsEnabled
        #endif
        agent.internet.speedTestInterval = TimeInterval(max(1, settings.speedTestHours)) * 3600
        let policy: NSApplication.ActivationPolicy = settings.showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Pilotlight: launch-at-login change failed: \(error)")
            }
        }
    }
}
