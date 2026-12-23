import CloudKit
import CryptoKit
import Foundation

/// How alerts travel from the Macs to the user's phone: each alert is a record
/// in the user's *private* CloudKit database. The phone subscribes to new
/// records and Apple pushes them, so there's no Pilotlight server to run.
nonisolated enum CloudAlerts {
    static let recordType = "Alert"
    static let subscriptionID = "alerts-v1"

    /// nil in builds signed without the iCloud capability; creating a
    /// CKContainer in one of those crashes.
    static let containerID: String? = {
        let id = Bundle.main.object(forInfoDictionaryKey: "PilotlightCloudContainer") as? String ?? ""
        return id.isEmpty ? nil : id
    }()

    static var isSupported: Bool { containerID != nil }

    static var database: CKDatabase? {
        containerID.map { CKContainer(identifier: $0).privateCloudDatabase }
    }

    /// Every Mac that notices the same incident derives the same record name,
    /// so only the first one to save causes a push.
    static func recordName(for alert: AlertRecord, bucketOffset: Int = 0) -> String {
        let bucket = Int(alert.date.timeIntervalSince1970 / 300) + bucketOffset
        let digest = SHA256.hash(data: Data("\(alert.kind.rawValue)|\(alert.title)|\(bucket)".utf8))
        return "alert-" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func record(for alert: AlertRecord) -> CKRecord {
        let record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: recordName(for: alert)))
        record["alertID"] = alert.id.uuidString
        record["date"] = alert.date
        record["title"] = alert.title
        record["body"] = alert.body
        record["kind"] = alert.kind.rawValue
        record["serverID"] = alert.serverID
        record["serverName"] = alert.serverName
        record["isProblem"] = alert.kind.isProblem || alert.kind == .test ? 1 : 0
        return record
    }

    static func alert(from record: CKRecord) -> AlertRecord? {
        guard let kind = (record["kind"] as? String).flatMap(AlertRecord.Kind.init(rawValue:)),
              let title = record["title"] as? String, let date = record["date"] as? Date else { return nil }
        return AlertRecord(id: (record["alertID"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID(),
                           date: date, serverID: record["serverID"] as? String,
                           serverName: record["serverName"] as? String ?? "", kind: kind,
                           title: title, body: record["body"] as? String ?? "")
    }

    static func describe(_ error: Error) -> String {
        guard let error = error as? CKError else { return error.localizedDescription }
        switch error.code {
        case .notAuthenticated: return "Not signed in to iCloud"
        case .networkUnavailable, .networkFailure: return "No internet connection"
        case .quotaExceeded: return "iCloud storage is full"
        default: return error.localizedDescription
        }
    }
}
