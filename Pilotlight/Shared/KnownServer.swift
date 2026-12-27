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
    /// Its address on our own local network. Only when that's how we last reached
    /// it: at 192.168.1.20 elsewhere, it isn't whatever is at 192.168.1.20 here.
    var directAddress: String? = nil
    /// Its port, if we connected to it.
    var port: UInt16? = nil
    var lastSeen: Date? = nil

    /// Every way we know to reach it: how we found it, plus the addresses it told
    /// us. A machine found by name at home may later be somewhere else entirely.
    var routes: [EndpointKey] {
        var routes = endpoints
        for address in (info?.addresses ?? []) + [directAddress].compactMap({ $0 }) {
            let key = EndpointKey.host(address, port: port ?? Transport.defaultPort)
            if !routes.contains(key) { routes.append(key) }
        }
        return routes
    }
}
