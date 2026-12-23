import Foundation

/// The media apps Pilotlight knows how to read.
nonisolated enum ServiceKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case plex, sonarr, radarr, transmission, nzbget

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .plex: "Plex"
        case .sonarr: "Sonarr"
        case .radarr: "Radarr"
        case .transmission: "Transmission"
        case .nzbget: "NZBGet"
        }
    }

    var defaultPort: Int {
        switch self {
        case .plex: 32400
        case .sonarr: 8989
        case .radarr: 7878
        case .transmission: 9091
        case .nzbget: 6789
        }
    }

    /// What the user has to supply when Pilotlight can't find it by itself.
    var credential: CredentialKind {
        switch self {
        case .plex: .token
        case .sonarr, .radarr: .apiKey
        case .transmission, .nzbget: .password
        }
    }

    enum CredentialKind { case token, apiKey, password }
}

/// One media app running on a Mac, and whether Pilotlight can read it.
nonisolated struct ServiceStatus: Codable, Sendable, Equatable, Identifiable {
    var kind: ServiceKind
    /// Where the app answers, as seen from its own Mac (usually localhost).
    var url: String
    var version: String?
    var state: State
    /// Why it isn't `.ok`, or the app's own health warnings.
    var message: String?
    var warnings: [String] = []

    enum State: String, Codable, Sendable {
        case ok, needsCredentials, unreachable, error
    }

    var id: ServiceKind { kind }
}

/// Something being watched on Plex right now.
nonisolated struct PlaybackSession: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var user: String
    /// "The Bear" for an episode, the film's name for a movie.
    var title: String
    /// "S2 · E4 · Fishes" or "2023".
    var subtitle: String?
    var mediaType: String
    var player: String
    /// playing, paused, buffering
    var state: String
    var progress: Double
    var duration: TimeInterval
    /// "Direct Play", "Direct Stream" or "Transcode"
    var decision: String
    /// Bytes per second Plex is sending this player.
    var bandwidth: Double
    var isLocal: Bool
    var quality: String?
    /// Keys of `Artwork`, 1.4+: the show's or film's poster, and a wide still or backdrop.
    var poster: String? = nil
    var still: String? = nil
}

/// Something that played recently.
nonisolated struct PlayHistoryItem: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var user: String
    var title: String
    var subtitle: String?
    var viewedAt: Date
    var poster: String? = nil
}

nonisolated struct DownloadItem: Codable, Sendable, Equatable, Identifiable {
    var id: String
    /// "Show S01E02 · Episode name" from Sonarr/Radarr when they know it,
    /// otherwise the release name.
    var title: String
    var releaseName: String? = nil
    /// Transmission or NZBGet; Sonarr/Radarr when the client isn't monitored.
    var client: ServiceKind
    /// Sonarr or Radarr, when one of them asked for it.
    var requestedBy: ServiceKind? = nil
    var state: State
    var progress: Double
    var size: UInt64
    var remaining: UInt64
    /// Bytes per second.
    var rate: Double
    var eta: TimeInterval? = nil
    var message: String? = nil
    var poster: String? = nil

    enum State: String, Codable, Sendable {
        case downloading, queued, paused, stalled, importing, warning, failed
    }
}

nonisolated struct DownloadClientStats: Codable, Sendable, Equatable {
    var kind: ServiceKind
    var downloadRate: Double
    var uploadRate: Double
    var seeding: Int = 0
}

/// Everything media-related on one Mac.
nonisolated struct MediaSnapshot: Codable, Sendable, Equatable {
    var t: Date
    var services: [ServiceStatus]
    var sessions: [PlaybackSession]
    var history: [PlayHistoryItem]
    var downloads: [DownloadItem]
    var clients: [DownloadClientStats]

    /// Every picture this snapshot refers to, most visible first.
    var artworkKeys: [String] {
        var seen = Set<String>()
        return (sessions.flatMap { [$0.still, $0.poster] } + history.map(\.poster) + downloads.prefix(40).map(\.poster))
            .compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    var streamingRate: Double { sessions.reduce(0) { $0 + $1.bandwidth } }
    var downloadRate: Double { clients.reduce(0) { $0 + $1.downloadRate } }
    var uploadRate: Double { clients.reduce(0) { $0 + $1.uploadRate } }
}

/// A small JPEG, sent once per connection. The key means nothing outside the
/// Mac that sent it.
nonisolated struct Artwork: Codable, Sendable, Equatable {
    static let widePrefix = "wide:"

    var key: String
    var jpeg: Data
}

// MARK: - Internet

nonisolated struct InternetOutage: Codable, Sendable, Equatable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date?

    var duration: TimeInterval { (end ?? Date()).timeIntervalSince(start) }
}

nonisolated struct LatencyPoint: Codable, Sendable, Equatable {
    var t: Date
    /// nil when no probe got through.
    var ms: Double?
}

nonisolated struct SpeedTestResult: Codable, Sendable, Equatable, Identifiable {
    var id = UUID()
    var t: Date
    /// Bits per second.
    var download: Double
    var upload: Double
    var latencyMs: Double?
    /// Round trips per minute under load (Apple's responsiveness score).
    var responsiveness: Double?
    var interface: String?
}

/// This Mac's view of the internet connection.
nonisolated struct InternetHealth: Codable, Sendable, Equatable {
    var t: Date
    /// nil until the first check.
    var isUp: Bool?
    /// False when this Mac itself has no network (so an outage isn't the ISP's fault).
    var hasLocalNetwork: Bool
    var latencyMs: Double?
    var since: Date
    var outages: [InternetOutage]
    /// One point per minute for the last 24 hours.
    var latency: [LatencyPoint]
    var speedTests: [SpeedTestResult]
    /// This Mac volunteers to run speed tests…
    var speedTestsEnabled: Bool = true
    /// …and was picked to (lowest ID among volunteers that are online).
    var isSpeedTester: Bool
    var speedTestRunning: Bool
    var nextSpeedTest: Date?
}
