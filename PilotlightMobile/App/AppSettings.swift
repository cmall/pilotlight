import Foundation
import Observation

/// The phone's settings. Same names as the Mac's `AppSettings` where
/// `MonitorService` needs them.
@Observable
final class AppSettings {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    @ObservationIgnored var onChange: (() -> Void)?

    var networkKey: String { didSet { SharedStore.write(.networkKey, networkKey); onChange?() } }
    var manualHosts: [String] { didSet { SharedStore.write(.manualHosts, manualHosts); onChange?() } }
    var notifications: NotificationPreferences { didSet { SharedStore.write(.preferences, notifications) } }

    /// Matches no Mac: the phone doesn't report on itself.
    let agentID = "phone"
    let alertDelay = 15
    let alertOnRecovery = false
    let alertOnRestart = false
    let alertOnContainers = false
    let alertOnInternet = false

    init() {
        networkKey = SharedStore.networkKey
        manualHosts = SharedStore.manualHosts
        notifications = SharedStore.preferences
    }

    /// What alerts call this device.
    var trimmedName: String { "This iPhone" }
}
