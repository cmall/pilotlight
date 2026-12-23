import Foundation
import Observation

/// A monitored Mac as seen by this monitor.
@Observable
final class Server: Identifiable {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    enum Status {
        case online, stressed, reconnecting, down
        /// Asleep or out of reach, and that's fine (a laptop).
        case away
    }

    let id: String
    /// What to call it: the user's name for it, or its own.
    var name: String
    /// What the machine calls itself.
    var ownName: String
    var info: HostInfo?
    var latest: Sample?
    /// Not observed: charts redraw on their own clock, not with every sample.
    @ObservationIgnored var history = SampleHistory()
    /// Changes when a whole new history arrives.
    var historyVersion = 0
    var events: [HostEvent] = []
    var processes: ProcessSnapshot?
    var docker: DockerSnapshot?
    var media: MediaSnapshot?
    var internet: InternetHealth?
    var tailscale: TailscaleStatus?
    var link: NetworkLink?
    var isOnline = false
    var offlineSince: Date?
    var lastSeen: Date?
    var lastError: String?
    /// Where we reached it; stands in for what versions before 1.3 don't send.
    var reachedAt: String?
    var alertedDown = false
    var muted = false
    /// The user's choice; nil means "unless it's a laptop".
    var alertsWhenOffline: Bool?
    /// It said it was going to sleep.
    var isAsleep = false
    /// Unreachable for a while, but not something to alert about.
    var isAway = false
    var endpoints: [EndpointKey] = []
    var lastBootTime: Date?
    var isThisMac = false

    @ObservationIgnored weak var activeLink: PeerLink?
    /// Containers we've alerted as stopped, to announce when they're back.
    @ObservationIgnored var stoppedContainers = Set<String>()
    /// Boot time of a restart we noticed on hello, waiting for the agent's events to classify it.
    @ObservationIgnored var pendingRestart: Date?
    /// How long the server was down, if we alerted that it was down.
    @ObservationIgnored var pendingRecovery: TimeInterval?

    init(id: String, name: String) {
        self.id = id
        self.name = name
        ownName = name
    }

    var status: Status {
        if isOnline {
            if let s = latest, s.pressure >= 4 || s.cpuTotal > 0.95 || s.thermal >= 2 { return .stressed }
            return .online
        }
        if alertedDown { return .down }
        return isAway ? .away : .reconnecting
    }

    /// Unlike `status`, doesn't depend on the latest sample.
    var isDown: Bool { !isOnline && alertedDown }

    var watchesOffline: Bool { alertsWhenOffline ?? !(info?.isPortable ?? false) }

    var localAddress: String? {
        link?.address ?? reachedAt.flatMap { LocalAddresses.isTailscale($0) || $0.hasPrefix("127.") ? nil : $0 }
    }

    var tailscaleAddress: String? {
        tailscale?.address ?? info?.addresses?.first ?? reachedAt.flatMap { LocalAddresses.isTailscale($0) ? $0 : nil }
    }

    var memoryFraction: Double? {
        guard let latest, let total = info?.memoryTotal, total > 0 else { return nil }
        return min(1, Double(latest.memUsed) / Double(total))
    }

    var isRenamed: Bool { name != ownName }

    var record: KnownServer {
        KnownServer(id: id, name: name, endpoints: endpoints, lastBootTime: lastBootTime, muted: muted, info: info,
                    alertsWhenOffline: alertsWhenOffline)
    }
}
