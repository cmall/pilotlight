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
        /// The machine is on, but Pilotlight there isn't answering.
        case unanswered
    }

    /// What we get from a machine that Pilotlight can't connect to.
    enum Reach { case answersPing, silent }

    let id: String
    /// What to call it: the user's name for it, or its own.
    var name: String
    /// What the machine calls itself.
    var ownName: String
    var info: HostInfo?
    /// Changes every two seconds. A view that reads this redraws that often, so
    /// anything showing many machines reads `current` on a `LiveView` clock instead.
    var latest: Sample? {
        didSet {
            current = latest
            let stressed = latest.map { $0.pressure >= 4 || $0.cpuTotal > 0.95 || $0.thermal >= 2 } ?? false
            if stressed != isStressed { isStressed = stressed }
        }
    }
    /// The same reading, without telling anyone it changed.
    @ObservationIgnored private(set) var current: Sample?
    private(set) var isStressed = false
    /// Not observed: charts redraw on their own clock, not with every sample.
    @ObservationIgnored var history = SampleHistory()
    /// Changes when a whole new history arrives.
    var historyVersion = 0
    var events: [HostEvent] = []
    var processes: ProcessSnapshot? { didSet { currentProcesses = processes } }
    var docker: DockerSnapshot? { didSet { currentDocker = docker } }
    /// Like `current`: for views on a clock of their own.
    @ObservationIgnored private(set) var currentProcesses: ProcessSnapshot?
    @ObservationIgnored private(set) var currentDocker: DockerSnapshot?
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
    /// nil until we've checked.
    var reach: Reach?
    var downtimes: [Downtime] = []
    var muted = false
    /// The user's choice; nil means "unless it's a laptop".
    var alertsWhenOffline: Bool?
    /// It said it was going to sleep.
    var isAsleep = false
    /// Unreachable for a while, but not something to alert about.
    var isAway = false
    var endpoints: [EndpointKey] = []
    var lastBootTime: Date?
    var lastBootID: String?
    var port: UInt16?
    /// See `KnownServer.directAddress`.
    var directAddress: String?
    var isThisMac = false

    @ObservationIgnored weak var activeLink: PeerLink?
    /// Containers we've alerted as stopped, to announce when they're back.
    @ObservationIgnored var stoppedContainers = Set<String>()
    /// Boot time of a restart we noticed on hello, waiting for the agent's events to classify it.
    @ObservationIgnored var pendingRestart: Date?
    /// When it came back from a downtime we haven't explained yet; its history says what happened.
    @ObservationIgnored var pendingReturn: Date?
    /// It said it was going to sleep before we lost it.
    @ObservationIgnored var saidAsleep = false
    /// It was lost along with everything else, which was one alert for all.
    @ObservationIgnored var lostWithOthers = false
    /// We alerted about Pilotlight not answering, not about the machine being down.
    @ObservationIgnored var alertedUnanswered = false
    /// When we noticed it was gone, a little after `offlineSince`.
    @ObservationIgnored var disconnectedAt = Date.distantPast
    @ObservationIgnored var nextProbe = Date.distantPast
    @ObservationIgnored var isProbing = false

    init(id: String, name: String) {
        self.id = id
        self.name = name
        ownName = name
    }

    var status: Status {
        if isOnline {
            return isStressed ? .stressed : .online
        }
        if alertedDown { return reach == .answersPing ? .unanswered : .down }
        return isAway ? .away : .reconnecting
    }

    /// Unlike `status`, doesn't depend on the latest sample.
    var isDown: Bool { !isOnline && alertedDown && reach != .answersPing }

    var watchesOffline: Bool { alertsWhenOffline ?? !(info?.isPortable ?? false) }

    var localAddress: String? {
        link?.address ?? reachedAt.flatMap { LocalAddresses.isTailscale($0) || $0.hasPrefix("127.") ? nil : $0 }
    }

    var tailscaleAddress: String? {
        tailscale?.address ?? info?.addresses?.first ?? reachedAt.flatMap { LocalAddresses.isTailscale($0) ? $0 : nil }
    }

    var memoryFraction: Double? {
        guard let current, let total = info?.memoryTotal, total > 0 else { return nil }
        return min(1, Double(current.memUsed) / Double(total))
    }

    var isRenamed: Bool { name != ownName }

    var record: KnownServer {
        KnownServer(id: id, name: name, endpoints: endpoints, lastBootTime: lastBootTime, muted: muted, info: info,
                    alertsWhenOffline: alertsWhenOffline, directAddress: directAddress, port: port, lastSeen: lastSeen)
    }

    var routes: [EndpointKey] {
        // Our own Mac is always here, whatever the network does.
        isThisMac ? endpoints + [.host("127.0.0.1", port: port ?? Transport.defaultPort)] : record.routes
    }
}
