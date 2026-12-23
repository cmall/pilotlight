import BackgroundTasks
import Observation
import SwiftUI
import UserNotifications
import WidgetKit

enum AppTab: String {
    case servers, media, internet, alerts, settings
}

@Observable
final class AppModel {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    static let shared = AppModel()
    static let refreshTask = "com.rosserlabs.pilotlight.refresh"

    let settings: AppSettings
    let monitor: MonitorService
    let cloud = CloudAlertReceiver()

    var tab: AppTab = .servers
    var serverPath: [String] = []
    /// A scanned or opened pairing link waiting for the user's OK.
    var pendingPairing: PairingLink?
    private(set) var alertLog: [AlertRecord] = AlertInbox.alerts
    private(set) var notificationsDenied = false

    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var saver: Task<Void, Never>?

    private init() {
        let settings = AppSettings()
        self.settings = settings
        monitor = MonitorService(settings: settings, alerter: nil)
        settings.onChange = { [weak self] in self?.apply() }
        monitor.onKnownServersSaved = { SharedStore.write(.servers, $0) }
        monitor.onRemoteAlerts = { [weak self] alerts in self?.received(alerts) }
    }

    var needsSetup: Bool { settings.networkKey.isEmpty }

    // MARK: Lifecycle

    func becameActive() {
        isActive = true
        alertLog = AlertInbox.alerts
        apply()
        Task {
            await updateNotificationStatus()
            await syncCloud()
        }
        saver?.cancel()
        saver = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled { self?.saveFleet() }
            }
        }
    }

    func enteredBackground() {
        isActive = false
        saver?.cancel()
        saveFleet()
        WidgetCenter.shared.reloadAllTimelines()
        monitor.configure(.init(enabled: false, networkKey: settings.networkKey, useBonjour: true, manualHosts: settings.manualHosts))
        scheduleRefresh()
    }

    private func apply() {
        guard isActive else { return }
        monitor.configure(.init(enabled: !needsSetup, networkKey: settings.networkKey,
                                useBonjour: true, manualHosts: settings.manualHosts))
    }

    func scheduleRefresh() {
        guard !needsSetup else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Runs when iOS grants background time, or when an iCloud push arrives.
    func backgroundRefresh() async {
        await syncCloud()
        _ = await StatusRefresher.refresh(maxAge: 30, canNotify: true)
        alertLog = AlertInbox.alerts
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Hands the widgets what the app knows right now.
    func saveFleet() {
        let online = monitor.servers.values.filter { $0.isOnline && $0.latest != nil }
        guard !online.isEmpty else { return }
        let previous = SharedStore.fleet
        let snapshots = online.map { server in
            var s = ServerSnapshot(
                id: server.id, name: server.name, isOnline: true, updated: server.latest?.t ?? Date(),
                portable: !server.watchesOffline,
                bootTime: server.info?.bootTime, memoryTotal: server.info?.memoryTotal ?? 0,
                sample: server.latest, trend: Trend(server.history), media: server.media, internet: server.internet,
                runningContainers: server.docker?.containers.filter(\.isRunning).count ?? 0,
                totalContainers: server.docker?.containers.count ?? 0)
            s.slim()
            return s
        }
        SharedStore.write(.fleet, FleetSnapshot.merge(
            previous: previous, fetched: snapshots,
            known: monitor.servers.values.map { ($0.id, $0.name) }, now: Date()))
    }

    // MARK: Pairing

    func open(_ url: URL) {
        if let link = PairingLink(url: url) {
            pendingPairing = link
            return
        }
        guard url.scheme == "pilotlight", let target = url.host() else { return }
        if target == "server" {
            tab = .servers
            let id = url.lastPathComponent
            if monitor.servers[id] != nil { serverPath = [id] }
        } else if let tab = AppTab(rawValue: target) {
            self.tab = tab
        }
    }

    func pair(_ link: PairingLink) {
        settings.notifications.since = Date()
        settings.manualHosts = link.hosts
        settings.networkKey = link.networkKey
        Task { await requestNotifications() }
    }

    func unpair() {
        for server in monitor.servers.values { monitor.forget(server) }
        settings.networkKey = ""
        settings.manualHosts = []
        SharedStore.removeAll()
        settings.notifications = NotificationPreferences()
        alertLog = []
        Task { await cloud.unsubscribe() }
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Alerts

    private func received(_ alerts: [AlertRecord]) {
        let laptops = Set(monitor.servers.values.filter { !$0.watchesOffline }.map(\.id))
        let fresh = AlertInbox.merge(alerts.filter { !StatusRefresher.isLaptopNoise($0, laptops) })
        alertLog = AlertInbox.alerts
        guard !fresh.isEmpty else { return }
        Task {
            // iCloud may already be delivering these; give it first refusal.
            if settings.notifications.cloudActive, await cloud.wasDelivered(fresh) { return }
            await AlertInbox.notify(fresh)
        }
    }

    func clearAlerts() {
        settings.notifications.since = Date()
        AlertInbox.clear()
        alertLog = []
    }

    func requestNotifications() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await updateNotificationStatus()
        await syncCloud()
    }

    func updateNotificationStatus() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsDenied = status == .denied
    }

    /// Keeps the iCloud subscription in step with the settings and collects
    /// alerts that were pushed while the app wasn't running.
    func syncCloud() async {
        guard CloudAlerts.isSupported, !needsSetup else { return }
        let active = await cloud.sync(settings.notifications)
        if settings.notifications.cloudActive != active { settings.notifications.cloudActive = active }
        if active {
            AlertInbox.merge(await cloud.recentAlerts(), delivered: true)
            alertLog = AlertInbox.alerts
        }
    }
}
