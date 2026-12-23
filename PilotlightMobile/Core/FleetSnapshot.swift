import Foundation

/// One Mac as last seen by the phone; small enough to store and to render in a widget.
nonisolated struct ServerSnapshot: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var name: String
    var isOnline: Bool
    var updated: Date
    var offlineSince: Date?
    /// The phone itself raised an alert that this Mac is down.
    var alertedDown: Bool = false
    /// A laptop: being unreachable is normal. Missing in what older versions stored.
    var portable: Bool?
    var bootTime: Date?
    var memoryTotal: UInt64 = 0
    var sample: Sample?
    var trend: Trend?
    var media: MediaSnapshot?
    var internet: InternetHealth?
    var runningContainers: Int = 0
    var totalContainers: Int = 0

    var isAway: Bool { !isOnline && portable == true }
    var isDown: Bool { !isOnline && portable != true }

    var cpu: Double { sample?.cpuTotal ?? 0 }
    var memory: Double {
        guard let sample, memoryTotal > 0 else { return 0 }
        return min(1, Double(sample.memUsed) / Double(memoryTotal))
    }
    var network: Double { (sample?.netIn ?? 0) + (sample?.netOut ?? 0) }

    /// Drops what no widget shows.
    mutating func slim() {
        if var m = media {
            m.sessions = Array(m.sessions.prefix(6))
            m.downloads = Array(m.downloads.prefix(8))
            m.history = Array(m.history.prefix(4))
            media = m
        }
        if var i = internet {
            i.latency = Array(i.latency.suffix(60))
            i.outages = Array(i.outages.suffix(40))
            i.speedTests = Array(i.speedTests.suffix(1))
            internet = i
        }
    }
}

nonisolated struct FleetSnapshot: Codable, Sendable, Equatable {
    var date: Date
    var servers: [ServerSnapshot]
    /// False when the phone couldn't reach *any* Mac: it's probably away from
    /// home without a VPN, which says nothing about the Macs.
    var isReachable: Bool

    var down: [ServerSnapshot] { isReachable ? servers.filter(\.isDown) : [] }
    var sessions: [PlaybackSession] { servers.flatMap { $0.media?.sessions ?? [] } }
    var downloads: [DownloadItem] { servers.flatMap { $0.media?.downloads ?? [] } }
    var history: [PlayHistoryItem] {
        servers.flatMap { $0.media?.history ?? [] }.sorted { $0.viewedAt > $1.viewedAt }
    }
    var hasMedia: Bool { servers.contains { !($0.media?.services.isEmpty ?? true) } }

    /// The best available view of the internet: an online Mac's, preferring one with speed tests.
    var internet: InternetHealth? {
        let candidates = servers.filter(\.isOnline) + servers.filter { !$0.isOnline }
        guard var best = candidates.compactMap(\.internet).first else { return nil }
        if best.speedTests.isEmpty, let tested = candidates.compactMap(\.internet).first(where: { !$0.speedTests.isEmpty }) {
            best.speedTests = tested.speedTests
        }
        return best
    }

    /// Folds what was just fetched into what was known before.
    static func merge(previous: FleetSnapshot?, fetched: [ServerSnapshot], known: [(id: String, name: String)], now: Date) -> FleetSnapshot {
        let fresh = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let old = Dictionary((previous?.servers ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let reachable = !fetched.isEmpty
        var names = Dictionary(known.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for server in fetched { names[server.id] = server.name }

        let servers = names.map { id, name -> ServerSnapshot in
            if let server = fresh[id] { return server }
            var server = old[id] ?? ServerSnapshot(id: id, name: name, isOnline: !reachable, updated: .distantPast)
            if reachable, server.isOnline {
                server.isOnline = false
                server.offlineSince = now
            } else if reachable, server.offlineSince == nil {
                server.offlineSince = now
            }
            return server
        }
        return FleetSnapshot(date: reachable ? now : previous?.date ?? now,
                             servers: servers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                             isReachable: reachable)
    }
}
