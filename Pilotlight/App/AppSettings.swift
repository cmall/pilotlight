import Foundation
import Observation
import SystemConfiguration

enum WebhookFormat: String, CaseIterable, Identifiable, Codable {
    case ntfy, slack, discord, json
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ntfy: "ntfy"
        case .slack: "Slack"
        case .discord: "Discord"
        case .json: "Generic JSON"
        }
    }
}

/// User preferences, persisted to UserDefaults. `onChange` fires after any edit.
@Observable
final class AppSettings {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    // Identity
    let agentID: String
    var displayName: String { didSet { save("displayName", displayName) } }

    // Roles
    var networkKey: String { didSet { save("networkKey", networkKey) } }
    var shareThisMac: Bool { didSet { save("shareThisMac", shareThisMac) } }
    var monitorOthers: Bool { didSet { save("monitorOthers", monitorOthers) } }
    var port: Int { didSet { save("port", port) } }
    var useBonjour: Bool { didSet { save("useBonjour", useBonjour) } }
    var manualHosts: [String] { didSet { save("manualHosts", manualHosts) } }

    // Alerts
    var alertDelay: Int { didSet { save("alertDelay", alertDelay) } }
    var notificationsEnabled: Bool { didSet { save("notificationsEnabled", notificationsEnabled) } }
    var alertOnRecovery: Bool { didSet { save("alertOnRecovery", alertOnRecovery) } }
    var alertOnRestart: Bool { didSet { save("alertOnRestart", alertOnRestart) } }
    var alertOnContainers: Bool { didSet { save("alertOnContainers", alertOnContainers) } }
    var cloudAlertsEnabled: Bool { didSet { save("cloudAlertsEnabled", cloudAlertsEnabled) } }
    var webhookURL: String { didSet { save("webhookURL", webhookURL) } }
    var webhookFormat: WebhookFormat { didSet { save("webhookFormat", webhookFormat.rawValue) } }

    // Media & internet (this Mac)
    var watchMedia: Bool { didSet { save("watchMedia", watchMedia) } }
    var serviceOverrides: [ServiceKind: ServiceOverride] {
        didSet { save("serviceOverrides", (try? JSONEncoder().encode(serviceOverrides)) ?? Data()) }
    }
    var speedTestsEnabled: Bool { didSet { save("speedTestsEnabled", speedTestsEnabled) } }
    var speedTestHours: Int { didSet { save("speedTestHours", speedTestHours) } }
    var alertOnInternet: Bool { didSet { save("alertOnInternet", alertOnInternet) } }

    /// Secrets live in the keychain; this just triggers `onChange`.
    func setSecret(_ value: String, for kind: ServiceKind) {
        Keychain.set(value, for: kind.rawValue)
        onChange?()
    }

    func secret(for kind: ServiceKind) -> String { Keychain.get(kind.rawValue) ?? "" }

    var serviceSecrets: [ServiceKind: String] {
        var result: [ServiceKind: String] = [:]
        for kind in ServiceKind.allCases { if let s = Keychain.get(kind.rawValue), !s.isEmpty { result[kind] = s } }
        return result
    }

    // Tailscale (this Mac)
    var keepTailscaleRunning: Bool { didSet { save("keepTailscaleRunning", keepTailscaleRunning) } }

    // Appearance
    var showInDock: Bool { didSet { save("showInDock", showInDock) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let id = defaults.string(forKey: "agentID") {
            agentID = id
        } else {
            agentID = UUID().uuidString
            defaults.set(agentID, forKey: "agentID")
        }
        displayName = defaults.string(forKey: "displayName")
            ?? AppSettings.computerName
        networkKey = defaults.string(forKey: "networkKey") ?? ""
        shareThisMac = defaults.object(forKey: "shareThisMac") as? Bool ?? true
        monitorOthers = defaults.object(forKey: "monitorOthers") as? Bool ?? true
        port = defaults.object(forKey: "port") as? Int ?? Int(Transport.defaultPort)
        useBonjour = defaults.object(forKey: "useBonjour") as? Bool ?? true
        manualHosts = defaults.stringArray(forKey: "manualHosts") ?? []
        alertDelay = defaults.object(forKey: "alertDelay") as? Int ?? 60
        notificationsEnabled = defaults.object(forKey: "notificationsEnabled") as? Bool ?? true
        alertOnRecovery = defaults.object(forKey: "alertOnRecovery") as? Bool ?? true
        alertOnRestart = defaults.object(forKey: "alertOnRestart") as? Bool ?? true
        alertOnContainers = defaults.object(forKey: "alertOnContainers") as? Bool ?? true
        cloudAlertsEnabled = defaults.object(forKey: "cloudAlertsEnabled") as? Bool ?? true
        webhookURL = defaults.string(forKey: "webhookURL") ?? ""
        webhookFormat = WebhookFormat(rawValue: defaults.string(forKey: "webhookFormat") ?? "") ?? .ntfy
        showInDock = defaults.object(forKey: "showInDock") as? Bool ?? true
        keepTailscaleRunning = defaults.object(forKey: "keepTailscaleRunning") as? Bool ?? false
        watchMedia = defaults.object(forKey: "watchMedia") as? Bool ?? true
        serviceOverrides = defaults.data(forKey: "serviceOverrides")
            .flatMap { try? JSONDecoder().decode([ServiceKind: ServiceOverride].self, from: $0) } ?? [:]
        speedTestsEnabled = defaults.object(forKey: "speedTestsEnabled") as? Bool ?? true
        speedTestHours = defaults.object(forKey: "speedTestHours") as? Int ?? 6
        alertOnInternet = defaults.object(forKey: "alertOnInternet") as? Bool ?? true
    }

    var trimmedName: String {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? AppSettings.computerName : String(name.prefix(63))
    }

    var validPort: UInt16 {
        (1...65535).contains(port) ? UInt16(port) : Transport.defaultPort
    }

    /// The name set in System Settings > General > Sharing.
    nonisolated static var computerName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }

    private func save(_ key: String, _ value: Any) {
        defaults.set(value, forKey: key)
        onChange?()
    }
}
