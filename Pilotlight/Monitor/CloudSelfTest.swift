#if DEBUG
import CloudKit
import Foundation

/// `Pilotlight -cloud-self-test`: saves, finds and deletes one alert in the
/// Development iCloud database, then exits. The first run also creates the
/// record type and its indexes, ready for Deploy Schema Changes.
nonisolated enum CloudSelfTest {
    static func runIfAsked() {
        guard CommandLine.arguments.contains("-cloud-self-test") else { return }
        Task.detached {
            do { try await run(); print("PASS"); exit(0) } catch { print("FAIL: \(error)"); exit(1) }
        }
        dispatchMain()
    }

    private struct Failure: Error { let reason: String }

    private static func run() async throws {
        guard let id = CloudAlerts.containerID, let database = CloudAlerts.database else {
            throw Failure(reason: "Built without iCloud")
        }
        let status = try await CKContainer(identifier: id).accountStatus()
        print("account available:", status == .available)
        let alert = AlertRecord(serverID: "self-test", serverName: "Self-test", kind: .test,
                                title: "Pilotlight iCloud self-test", body: "Safe to ignore.")
        let saved = try await database.save(CloudAlerts.record(for: alert))
        print("saved")
        let predicates = [NSPredicate(format: "isProblem == 1"),
                          NSPredicate(format: "date > %@", Date(timeIntervalSince1970: 0) as NSDate)]
        var found = false
        for _ in 0..<10 where !found {
            try await Task.sleep(for: .seconds(2))
            let query = CKQuery(recordType: CloudAlerts.recordType, predicate: predicates[1])
            query.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            let (matches, _) = try await database.records(matching: query, resultsLimit: 50)
            found = matches.contains { $0.0 == saved.recordID }
        }
        print("found by query:", found)
        let subscriptions = predicates.enumerated().map { index, predicate in
            let subscription = CKQuerySubscription(recordType: CloudAlerts.recordType, predicate: predicate,
                                                   subscriptionID: "self-test-\(index)", options: .firesOnRecordCreation)
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            return subscription
        }
        let result = try await database.modifySubscriptions(saving: subscriptions, deleting: [])
        for (_, outcome) in result.saveResults { _ = try outcome.get() }
        print("subscriptions accepted")
        _ = try await database.modifySubscriptions(saving: [], deleting: subscriptions.map(\.subscriptionID))
        try await database.deleteRecord(withID: saved.recordID)
        print("cleaned up")
        if !found { throw Failure(reason: "Saved alert never showed up in a query") }
    }
}
#endif
