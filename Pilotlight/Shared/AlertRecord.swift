import Foundation

nonisolated struct AlertRecord: Codable, Identifiable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case down, recovered, restart, unexpectedRestart, test
        case containerStopped, containerRecovered
        case internetDown, internetRestored

        var isProblem: Bool { [.down, .unexpectedRestart, .containerStopped, .internetDown].contains(self) }
    }

    var id = UUID()
    var date = Date()
    var serverID: String?
    var serverName: String
    var kind: Kind
    var title: String
    var body: String

    /// Several Macs usually report the same incident within moments of each other.
    func isSameIncident(as other: AlertRecord) -> Bool {
        kind == other.kind && title == other.title && abs(date.timeIntervalSince(other.date)) < 300
    }
}

/// Somewhere alerts go when they're raised (notifications, webhooks, iCloud).
protocol AlertSink: AnyObject {
    func deliver(_ alert: AlertRecord)
}
