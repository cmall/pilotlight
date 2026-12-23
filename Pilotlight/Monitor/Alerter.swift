import Foundation
import UserNotifications

/// Delivers alerts as macOS notifications and/or a webhook (ntfy, Slack,
/// Discord or generic JSON) so they reach your phone too.
final class Alerter: AlertSink {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    /// Pushes alerts to the user's iPhone and iPad through their own iCloud account.
    let cloud = CloudAlertSender()
    private let settings: AppSettings
    private(set) var lastWebhookError: String?

    init(settings: AppSettings) {
        self.settings = settings
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func deliver(_ alert: AlertRecord) {
        if settings.notificationsEnabled { notify(alert) }
        if let url = webhookURL { Task { await post(alert, to: url) } }
        if settings.cloudAlertsEnabled { cloud.enqueue(alert) }
    }

    /// Sends a test alert through every configured channel; returns an error message for the webhook, if any.
    func sendTest(_ alert: AlertRecord) async -> String? {
        if settings.notificationsEnabled { notify(alert) }
        if settings.cloudAlertsEnabled { cloud.enqueue(alert) }
        guard let url = webhookURL else { return nil }
        return await post(alert, to: url)
    }

    private var webhookURL: URL? {
        let text = settings.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    private func notify(_ alert: AlertRecord) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = alert.kind.isProblem ? .defaultCritical : .default
        if alert.kind.isProblem { content.interruptionLevel = .timeSensitive }
        let request = UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    @discardableResult
    private func post(_ alert: AlertRecord, to url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        switch settings.webhookFormat {
        case .ntfy:
            request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue(alert.title, forHTTPHeaderField: "Title")
            request.setValue(alert.kind.isProblem ? "high" : "default", forHTTPHeaderField: "Priority")
            request.setValue(ntfyTag(alert.kind), forHTTPHeaderField: "Tags")
            // Tapping the notification opens Pilotlight on the phone.
            request.setValue("pilotlight://alerts", forHTTPHeaderField: "Click")
            request.httpBody = Data(alert.body.utf8)
        case .slack:
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["text": "*\(alert.title)*\n\(alert.body)"])
        case .discord:
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["content": "**\(alert.title)**\n\(alert.body)"])
        case .json:
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: [
                "title": alert.title,
                "message": alert.body,
                "server": alert.serverName,
                "kind": alert.kind.rawValue,
                "date": ISO8601DateFormatter().string(from: alert.date),
            ])
        }

        let error: String?
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                error = "Webhook returned HTTP \(http.statusCode)"
            } else {
                error = nil
            }
        } catch {
            return record(error.localizedDescription)
        }
        return record(error)
    }

    private func record(_ error: String?) -> String? {
        lastWebhookError = error
        return error
    }

    private func ntfyTag(_ kind: AlertRecord.Kind) -> String {
        switch kind {
        case .down: "rotating_light"
        case .unexpectedRestart: "warning"
        case .recovered: "white_check_mark"
        case .restart: "arrows_counterclockwise"
        case .test: "bell"
        case .containerStopped: "whale,warning"
        case .containerRecovered: "whale,white_check_mark"
        case .internetDown: "globe_with_meridians,x"
        case .internetRestored: "globe_with_meridians,white_check_mark"
        }
    }
}
