import CloudKit
import Observation
import UIKit
import UserNotifications

/// The phone's end of `CloudAlerts`: subscribes to new alert records, which
/// Apple then pushes even when Pilotlight isn't running.
@Observable
final class CloudAlertReceiver {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    enum Status: Equatable {
        case unsupported, unknown, active, off
        case problem(String)
    }

    private(set) var status: Status = CloudAlerts.isSupported ? .unknown : .unsupported
    @ObservationIgnored private var subscribed: NotificationPreferences?

    /// Returns whether pushes are set up.
    func sync(_ preferences: NotificationPreferences) async -> Bool {
        guard let database = CloudAlerts.database else { return false }
        if let subscribed, subscribed.enabled == preferences.enabled,
           subscribed.problemsOnly == preferences.problemsOnly, status == .active { return true }
        guard preferences.enabled else {
            await unsubscribe()
            return false
        }
        UIApplication.shared.registerForRemoteNotifications()
        do {
            let predicate = preferences.problemsOnly
                ? NSPredicate(format: "isProblem == 1")
                : NSPredicate(format: "date > %@", Date(timeIntervalSince1970: 0) as NSDate)
            // Each filter has its own ID, because a subscription can't be edited.
            let id = CloudAlerts.subscriptionID + (preferences.problemsOnly ? "-problems" : "-all")
            let other = CloudAlerts.subscriptionID + (preferences.problemsOnly ? "-all" : "-problems")
            let subscription = CKQuerySubscription(recordType: CloudAlerts.recordType, predicate: predicate,
                                                   subscriptionID: id, options: .firesOnRecordCreation)
            let info = CKSubscription.NotificationInfo()
            info.titleLocalizationKey = "%1$@"
            info.titleLocalizationArgs = ["title"]
            info.alertLocalizationKey = "%1$@"
            info.alertLocalizationArgs = ["body"]
            info.soundName = "default"
            info.shouldSendContentAvailable = true // Also refreshes the widgets.
            subscription.notificationInfo = info
            _ = try await database.modifySubscriptions(saving: [subscription], deleting: [other])
            subscribed = preferences
            status = .active
            return true
        } catch {
            status = .problem(CloudAlerts.describe(error))
            return false
        }
    }

    func unsubscribe() async {
        guard let database = CloudAlerts.database else { return }
        let ids = ["-all", "-problems"].map { CloudAlerts.subscriptionID + $0 }
        _ = try? await database.modifySubscriptions(saving: [], deleting: ids)
        subscribed = nil
        status = .off
    }

    func recentAlerts() async -> [AlertRecord] {
        guard let database = CloudAlerts.database else { return [] }
        let query = CKQuery(recordType: CloudAlerts.recordType,
                            predicate: NSPredicate(format: "date > %@", Date().addingTimeInterval(-86_400) as NSDate))
        query.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        guard let (matches, _) = try? await database.records(matching: query, resultsLimit: 50) else { return [] }
        return matches.compactMap { try? CloudAlerts.alert(from: $0.1.get()) }
    }

    /// Whether iCloud has all of these (and so has pushed them).
    func wasDelivered(_ alerts: [AlertRecord]) async -> Bool {
        try? await Task.sleep(for: .seconds(3))
        let recent = await recentAlerts()
        return alerts.allSatisfy { alert in recent.contains { $0.id == alert.id || $0.isSameIncident(as: alert) } }
    }
}
