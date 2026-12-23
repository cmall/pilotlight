import CloudKit
import Foundation
import Observation

/// Saves this Mac's alerts to iCloud, retrying while offline.
@Observable
final class CloudAlertSender {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    enum Status: Equatable {
        case unsupported, unknown, ready
        case problem(String)
    }

    private(set) var status: Status = CloudAlerts.isSupported ? .unknown : .unsupported
    @ObservationIgnored private var queue: [AlertRecord] = []
    @ObservationIgnored private var worker: Task<Void, Never>?

    func checkAccount() async {
        guard let id = CloudAlerts.containerID else { return }
        do {
            switch try await CKContainer(identifier: id).accountStatus() {
            case .available: if status == .unknown { status = .ready }
            case .noAccount: status = .problem("This Mac isn't signed in to iCloud")
            case .restricted: status = .problem("iCloud is restricted on this Mac")
            default: status = .problem("iCloud isn't available right now")
            }
        } catch {
            status = .problem(CloudAlerts.describe(error))
        }
    }

    func enqueue(_ alert: AlertRecord) {
        guard CloudAlerts.isSupported else { return }
        queue.append(alert)
        if worker == nil { worker = Task { await drain() } }
    }

    private func drain() async {
        defer { worker = nil }
        while let alert = queue.first {
            // Old news isn't worth a push. (While the internet is down nothing
            // gets out; the "Internet is back" alert tells that story.)
            let limit: TimeInterval = alert.kind == .internetDown ? 600 : 7_200
            if Date().timeIntervalSince(alert.date) > limit {
                queue.removeFirst()
                continue
            }
            do {
                try await save(alert)
                status = .ready
                queue.removeFirst()
            } catch {
                status = .problem(CloudAlerts.describe(error))
                let wait = (error as? CKError)?.retryAfterSeconds ?? 60
                try? await Task.sleep(for: .seconds(max(wait, 15)))
            }
        }
    }

    private func save(_ alert: AlertRecord) async throws {
        guard let database = CloudAlerts.database else { return }
        // Another Mac may have reported this just before a bucket boundary.
        let earlier = CKRecord.ID(recordName: CloudAlerts.recordName(for: alert, bucketOffset: -1))
        if let record = try? await database.record(for: earlier),
           let other = CloudAlerts.alert(from: record), other.isSameIncident(as: alert) { return }
        do {
            _ = try await database.save(CloudAlerts.record(for: alert))
        } catch let error as CKError where error.code == .serverRecordChanged {
            // Another Mac got there first: exactly what the shared name is for.
        }
    }
}
