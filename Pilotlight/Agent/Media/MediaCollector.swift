import Foundation
import Observation

/// Polls the media apps on this Mac (Plex, Sonarr, Radarr, Transmission,
/// NZBGet) and combines them into one snapshot for monitors.
@Observable
final class MediaCollector {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    static let pollInterval: TimeInterval = 10
    static let historyInterval: TimeInterval = 120
    static let discoveryInterval: TimeInterval = 300

    private(set) var snapshot: MediaSnapshot?
    private(set) var endpoints: [ServiceEndpoint] = []
    private(set) var isDiscovering = false

    @ObservationIgnored let artwork = ArtworkCollector()
    @ObservationIgnored var onChange: ((MediaSnapshot) -> Void)?
    @ObservationIgnored private var overrides: [ServiceKind: ServiceOverride] = [:]
    @ObservationIgnored private var secrets: [ServiceKind: String] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastDiscovery = Date.distantPast
    @ObservationIgnored private var lastHistory = Date.distantPast
    @ObservationIgnored private var history: [PlayHistoryItem] = []
    @ObservationIgnored private var versions: [ServiceKind: String] = [:]
    @ObservationIgnored private let transmission = TransmissionClient()

    var isRunning: Bool { loop != nil }

    func configure(enabled: Bool, overrides: [ServiceKind: ServiceOverride], secrets: [ServiceKind: String]) {
        let changed = overrides != self.overrides || secrets != self.secrets
        self.overrides = overrides
        self.secrets = secrets
        if changed { lastDiscovery = .distantPast; lastHistory = .distantPast }
        if enabled, loop == nil {
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.poll()
                    try? await Task.sleep(for: .seconds(Self.pollInterval))
                }
            }
        } else if !enabled {
            loop?.cancel()
            loop = nil
            snapshot = nil
            endpoints = []
        } else if changed {
            refreshNow()
        }
    }

    func refreshNow() {
        lastDiscovery = .distantPast
        lastHistory = .distantPast
        Task { await poll() }
    }

    private func poll() async {
        let now = Date()
        if now.timeIntervalSince(lastDiscovery) > Self.discoveryInterval {
            lastDiscovery = now
            isDiscovering = true
            endpoints = await ServiceDiscovery.discover(overrides: overrides, secrets: secrets)
            isDiscovering = false
        }

        var services: [ServiceStatus] = []
        var sessions: [PlaybackSession] = []
        var clientItems: [DownloadItem] = []
        var clients: [DownloadClientStats] = []
        var arrEntries: [ArrClient.QueueEntry] = []
        var torrentIDs: [String: String] = [:]
        var nzbIDs: [String: String] = [:]
        var anyFailed = false

        for endpoint in endpoints {
            var status = ServiceStatus(kind: endpoint.kind, url: endpoint.url.absoluteString,
                                       version: versions[endpoint.kind], state: .ok)
            do {
                switch endpoint.kind {
                case .plex:
                    sessions = try await PlexClient.sessions(endpoint)
                    if versions[.plex] == nil { versions[.plex] = await PlexClient.version(endpoint) }
                    if now.timeIntervalSince(lastHistory) > Self.historyInterval {
                        lastHistory = now
                        if let h = try? await PlexClient.history(endpoint) { history = h }
                    }
                case .sonarr, .radarr:
                    arrEntries += try await ArrClient.queue(endpoint)
                    let (version, warnings) = try await ArrClient.status(endpoint)
                    versions[endpoint.kind] = version
                    status.warnings = warnings
                case .transmission:
                    let result = try await transmission.fetch(endpoint)
                    clientItems += result.items
                    clients.append(result.stats)
                    torrentIDs = result.hashes
                    if let v = result.version { versions[.transmission] = v }
                case .nzbget:
                    let result = try await NZBGetClient.fetch(endpoint)
                    clientItems += result.items
                    clients.append(result.stats)
                    nzbIDs = result.ids
                    if let v = result.version { versions[.nzbget] = v }
                }
                status.version = versions[endpoint.kind]
            } catch {
                anyFailed = true
                (status.state, status.message) = MediaHTTP.describe(error)
                if status.state == .needsCredentials {
                    status.message = endpoint.source == "Settings"
                        ? "The credentials in Settings were rejected"
                        : "Add its \(endpoint.kind.credential == .password ? "password" : "API key") in Settings › Media"
                }
            }
            services.append(status)
        }
        // Try discovery again soon if something broke (moved port, new key).
        if anyFailed, now.timeIntervalSince(lastDiscovery) > 60 { lastDiscovery = now.addingTimeInterval(-Self.discoveryInterval + 60) }

        let downloads = Self.merge(clientItems: clientItems, arr: arrEntries, torrents: torrentIDs, nzbs: nzbIDs)
        let new = MediaSnapshot(t: now, services: services, sessions: sessions, history: history,
                                downloads: downloads, clients: clients)
        snapshot = new
        onChange?(new)
        artwork.update(new, endpoints: endpoints)
    }

    /// Download-client entries carry live speeds; Sonarr/Radarr know what the
    /// download actually is. Join them on torrent hash / NZB ID, and keep
    /// Sonarr/Radarr entries that no monitored client reports (importing,
    /// failed, or a client Pilotlight doesn't read).
    nonisolated static func merge(clientItems: [DownloadItem], arr: [ArrClient.QueueEntry],
                                  torrents: [String: String], nzbs: [String: String]) -> [DownloadItem] {
        var items = clientItems
        var index = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
        for entry in arr {
            let match = entry.downloadID.flatMap { torrents[$0] ?? nzbs[$0] ?? nzbs[$0.uppercased()] }
            if let match, let i = index[match] {
                items[i].title = entry.item.title
                items[i].requestedBy = entry.item.requestedBy
                if [.warning, .failed, .importing].contains(entry.item.state), items[i].state != .downloading {
                    items[i].state = entry.item.state
                }
                if items[i].message == nil { items[i].message = entry.item.message }
                items[i].poster = entry.item.poster
            } else {
                var item = entry.item
                if item.message == nil, let client = entry.clientName { item.message = "via \(client)" }
                index[item.id] = items.count
                items.append(item)
            }
        }
        let order: [DownloadItem.State: Int] = [.failed: 0, .warning: 1, .stalled: 2, .downloading: 3, .importing: 4, .queued: 5, .paused: 6]
        return items.sorted { (order[$0.state] ?? 9, -$0.rate) < (order[$1.state] ?? 9, -$1.rate) }
    }
}
