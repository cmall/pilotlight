import Foundation
import UserNotifications

/// The phone's copy of alerts from all the Macs, and the notifications made
/// from them. Shared by the app, background refresh and the widgets.
nonisolated enum AlertInbox {
    static let limit = 60

    struct State: Codable, Sendable {
        var alerts: [AlertRecord] = []
        /// Already shown as a notification (by us or by an iCloud push).
        var notified: Set<UUID> = []
    }

    static var alerts: [AlertRecord] { (SharedStore.read(.inbox, as: State.self) ?? State()).alerts }

    /// Adds alerts, folding together the same incident reported by several Macs.
    /// `delivered` marks them as already shown to the user (an iCloud push).
    /// Returns the ones that deserve a notification now.
    @discardableResult
    static func merge(_ incoming: [AlertRecord], delivered: Bool = false, now: Date = Date()) -> [AlertRecord] {
        var state = SharedStore.read(.inbox, as: State.self) ?? State()
        let fresh = merge(incoming, delivered: delivered, into: &state, preferences: SharedStore.preferences, now: now)
        SharedStore.write(.inbox, state)
        return fresh
    }

    static func merge(_ incoming: [AlertRecord], delivered: Bool, into state: inout State,
                      preferences: NotificationPreferences, now: Date) -> [AlertRecord] {
        var fresh: [AlertRecord] = []
        for alert in incoming.sorted(by: { $0.date < $1.date }) {
            if let known = state.alerts.first(where: { $0.id == alert.id || $0.isSameIncident(as: alert) }) {
                if delivered { state.notified.insert(known.id) }
                continue
            }
            state.alerts.append(alert)
            if delivered {
                state.notified.insert(alert.id)
            } else if alert.date > preferences.since, now.timeIntervalSince(alert.date) < 86_400, preferences.wants(alert) {
                fresh.append(alert)
                state.notified.insert(alert.id)
            }
        }
        state.alerts.sort { $0.date > $1.date }
        state.alerts = Array(state.alerts.prefix(limit))
        state.notified.formIntersection(state.alerts.map(\.id))
        return fresh
    }

    static func clear() { SharedStore.write(.inbox, State()) }

    static func notify(_ alerts: [AlertRecord]) async {
        let center = UNUserNotificationCenter.current()
        for alert in alerts.suffix(5) {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = Date().timeIntervalSince(alert.date) > 600
                ? "\(Format.time(alert.date)): \(alert.body)" : alert.body
            content.sound = .default
            if alert.kind.isProblem { content.interruptionLevel = .timeSensitive }
            content.threadIdentifier = alert.serverID ?? "pilotlight"
            try? await center.add(UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil))
        }
    }
}
