import Foundation

/// What a monitor remembers about a server between launches, so it can keep
/// trying (and alert) even if the server is down when the monitor starts.
nonisolated struct KnownServer: Codable, Sendable {
    var id: String
    var name: String
    var endpoints: [EndpointKey]
    var lastBootTime: Date?
    var muted: Bool
    var info: HostInfo?
    /// The user's choice; nil means "unless it's a laptop".
    var alertsWhenOffline: Bool? = nil
}
