#if os(macOS)
import AppKit
#endif
import Foundation
import Network
import Observation

/// The "monitor other Macs" side: finds shared Macs via Bonjour or manual
/// addresses, keeps a connection to each, and raises alerts when one goes
/// down, comes back, or restarts.
@Observable
final class MonitorService {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    struct Config: Equatable {
        var enabled: Bool
        var networkKey: String
        var useBonjour: Bool
        var manualHosts: [String]
    }

    static let silenceTimeout: TimeInterval = 15
    /// From starting to connect until hello. A stalled attempt would otherwise never be repeated.
    static let connectTimeout: TimeInterval = 20
    static let maxDowntimes = 50
    static let maxAlerts = 300

    private(set) var servers: [String: Server] = [:]
    private(set) var alerts: [AlertRecord] = []
    private(set) var arrangement = Arrangement()
    private(set) var links: [EndpointKey: PeerLink] = [:]
    private(set) var isRunning = false
    private(set) var browserIssue: String?

    @ObservationIgnored private let settings: AppSettings
    /// nil on the phone: the Macs do the alerting, the phone just shows it.
    @ObservationIgnored private let alerter: AlertSink?
    /// This monitor's alert log changed.
    @ObservationIgnored var onAlertsChanged: (() -> Void)?
    /// Alerts logged by another Mac arrived.
    @ObservationIgnored var onRemoteAlerts: (([AlertRecord]) -> Void)?
    @ObservationIgnored var onArrangementChanged: ((Arrangement) -> Void)?
    @ObservationIgnored var onKnownServersSaved: (([KnownServer]) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var config: Config?
    @ObservationIgnored private var parameters: NWParameters?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var bonjourKeys: Set<EndpointKey> = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var graceUntil = Date.distantPast
    /// Silence before this says nothing: we were asleep, or not running.
    @ObservationIgnored private var watchingSince = Date()
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var hasNetwork = true
    @ObservationIgnored private var networkSignature = ""
    /// We alerted that every machine vanished at once.
    @ObservationIgnored private var lostAllSince: Date?
    @ObservationIgnored private var nextSave = Date.distantPast
    /// Replaced in tests.
    @ObservationIgnored var ping: @Sendable ([String]) async -> Bool = { await Ping.anyAnswers($0) }

    init(settings: AppSettings, alerter: AlertSink?, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.alerter = alerter
        self.defaults = defaults
        loadKnownServers()
        loadDowntimes()
        loadAlerts()
        if let data = defaults.data(forKey: "arrangement"), let saved = try? JSONDecoder().decode(Arrangement.self, from: data) {
            arrangement = saved
            applyNames()
        }

        #if os(macOS)
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.graceUntil = .distantFuture }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        }
        #endif
    }

    // MARK: - Derived state

    var sortedServers: [Server] {
        servers.values.sorted {
            if $0.isThisMac != $1.isThisMac { return $0.isThisMac }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var downCount: Int { servers.values.filter { $0.isDown && !$0.muted }.count }

    /// Manually added hosts that haven't identified themselves yet.
    var pendingManualLinks: [PeerLink] {
        links.values.filter { $0.agentID == nil && $0.key.isManual }
            .sorted { $0.key.description < $1.key.description }
    }

    // MARK: - Configuration

    func configure(_ new: Config) {
        guard new != config else { return }
        let keyChanged = new.networkKey != config?.networkKey
        config = new

        guard new.enabled, !new.networkKey.isEmpty else {
            stop()
            return
        }

        if keyChanged || parameters == nil {
            parameters = Transport.parameters(networkKey: new.networkKey)
            for link in links.values {
                link.close(retryAfter: 0)
                link.isStandby = false
            }
        }

        if !isRunning {
            isRunning = true
            graceUntil = Date().addingTimeInterval(5)
            watchingSince = Date()
            // One that was already down when we quit still is, until it answers.
            for server in servers.values where !server.isOnline && !server.alertedDown {
                server.offlineSince = Date()
            }
            startPathMonitor()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer?.tolerance = 0.2
        }

        if new.useBonjour { startBrowser() } else { stopBrowser() }
        syncLinks()
        tick()
    }

    private func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        stopBrowser()
        pathMonitor?.cancel()
        pathMonitor = nil
        for link in links.values { link.close() }
        links.removeAll()
        for server in servers.values {
            server.isOnline = false
            server.activeLink = nil
        }
    }

    // MARK: - User actions

    /// Returns an error message if the text isn't a usable address.
    func addManualHost(_ text: String) -> String? {
        guard let key = EndpointKey.parse(text) else { return "Enter a hostname or IP address, optionally followed by :port." }
        let normalized = key.description
        if settings.manualHosts.contains(where: { EndpointKey.parse($0) == key }) { return "That address is already in the list." }
        settings.manualHosts.append(normalized)
        return nil
    }

    func removeManualHost(_ text: String) {
        guard let key = EndpointKey.parse(text) else { return }
        settings.manualHosts.removeAll { EndpointKey.parse($0) == key }
        for server in servers.values { server.endpoints.removeAll { $0 == key } }
        saveKnownServers()
    }

    func forget(_ server: Server) {
        servers[server.id] = nil
        saveDowntimes()
        for (key, link) in links where link.agentID == server.id {
            link.close()
            links[key] = nil
        }
        saveKnownServers()
        syncLinks()
    }

    func setMuted(_ server: Server, _ muted: Bool) {
        server.muted = muted
        saveKnownServers()
    }

    /// Whether this device treats the server being unreachable as a problem.
    func setAlertsWhenOffline(_ server: Server, _ on: Bool) {
        server.alertsWhenOffline = on
        server.alertedDown = false
        if !on, server.downtimes.last?.cause == .ongoing {
            server.downtimes.removeLast()
            saveDowntimes()
        }
        server.isAway = !on && !server.isOnline
        saveKnownServers()
    }

    func retryAll() {
        for link in links.values { link.isStandby = false; link.retryNow() }
        tick()
    }

    func clearAlerts() {
        alerts.removeAll()
        saveAlerts()
    }

    /// Logs an alert without delivering it (the caller already has).
    func log(_ alert: AlertRecord) { raise(alert, deliver: false) }

    var knownServers: [KnownServer] { servers.values.map(\.record) }

    // MARK: - Groups and order

    func setGroup(_ name: String?, for server: Server) {
        edit { $0.groups[server.id] = name.flatMap(Arrangement.cleanName) }
    }

    func setOrder(_ ids: [String]) { edit { $0.order = ids } }

    /// The given groups in this order; any others keep theirs, after them.
    func setGroupOrder(_ titles: [String]) {
        edit { $0.groupOrder = titles + ($0.groupOrder ?? []).filter { !titles.contains($0) } }
    }

    /// Both at once, so other Macs see one change. `group` is nil to leave it where it is.
    func place(_ server: Server, inGroup group: String??, order: [String]?) {
        edit {
            if let group { $0.groups[server.id] = group }
            if let order { $0.order = order }
        }
    }

    /// An empty name goes back to the machine's own.
    func rename(_ server: Server, to text: String) {
        let name = Arrangement.cleanName(text).flatMap { $0 == server.ownName ? nil : $0 }
        edit { $0.names = ($0.names ?? [:]).merging([server.id: name ?? ""]) { $1 }.filter { !$0.value.isEmpty } }
    }

    private func applyNames() {
        for server in servers.values {
            let name = arrangement.names?[server.id] ?? server.ownName
            if server.name != name { server.name = name }
        }
        saveKnownServers()
    }

    private func edit(_ change: (inout Arrangement) -> Void) {
        var new = arrangement
        change(&new)
        guard new != arrangement else { return }
        // Always later than what it replaces, even if that Mac's clock is ahead.
        new.updated = max(Date(), arrangement.updated.addingTimeInterval(1))
        save(new)
    }

    /// From another Mac. The latest edit wins.
    func adopt(_ other: Arrangement) {
        guard other.updated > arrangement.updated, other.updated < Date().addingTimeInterval(86_400) else { return }
        save(other)
    }

    private func save(_ new: Arrangement) {
        arrangement = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: "arrangement") }
        applyNames()
        onArrangementChanged?(new)
    }

    // MARK: - Links

    private func syncLinks() {
        guard isRunning, let config else { return }
        var wanted = Set(config.manualHosts.compactMap(EndpointKey.parse))
        if config.useBonjour { wanted.formUnion(bonjourKeys) }
        var owners: [EndpointKey: Server] = [:]
        for server in servers.values {
            for key in server.routes { wanted.insert(key); owners[key] = server }
        }

        for key in wanted where links[key] == nil {
            let link = PeerLink(key: key)
            // Who we expect there, so it waits its turn when another route works.
            link.agentID = owners[key]?.id
            link.isStandby = owners[key]?.isOnline == true
            // At home the local network is the shorter way: let it go first.
            if case .host(let host, _) = key, LocalAddresses.isTailscale(host), (owners[key]?.endpoints.count ?? 0) > 0,
               owners[key]?.endpoints.contains(key) == false {
                link.close(retryAfter: 3)
            }
            link.onMessage = { [weak self] link, message in self?.handle(message, from: link) }
            link.onDisconnect = { [weak self] link in self?.linkDisconnected(link) }
            links[key] = link
        }
        for (key, link) in links where !wanted.contains(key) {
            link.close()
            links[key] = nil
            linkDisconnected(link)
        }
    }

    private func tick() {
        guard isRunning, let parameters else { return }
        let now = Date()

        for link in links.values {
            if link.state == .connected, now.timeIntervalSince(link.lastMessage) > Self.silenceTimeout {
                link.drop(reason: "No data for \(Int(Self.silenceTimeout)) seconds")
                continue
            }
            if link.state == .connecting, now.timeIntervalSince(link.startedAt) > Self.connectTimeout {
                link.drop(reason: "Timed out")
                continue
            }
            guard !link.isActive, now >= link.nextAttempt else { continue }
            if let id = link.agentID, servers[id]?.isOnline == true {
                link.close(retryAfter: 60)
                continue
            }
            link.isStandby = false
            link.connect(parameters: parameters)
        }

        for server in servers.values where !server.isOnline { probe(server, now: now) }
        checkLostAll(now: now)
        for server in servers.values { checkDown(server, now: now) }
        if now >= nextSave {
            nextSave = now.addingTimeInterval(60)
            saveKnownServers() // Remembers when each was last seen.
        }
    }

    // MARK: - Is it on?

    /// Pilotlight can't connect to it. Is the machine itself there?
    private func probe(_ server: Server, now: Date) {
        guard !server.isThisMac, !server.isProbing, now >= server.nextProbe, let since = server.offlineSince,
              now.timeIntervalSince(since) >= 5 else { return }
        let hosts = pingTargets(server)
        // "Connection refused" comes from the machine itself.
        let refused = links.values.contains {
            guard $0.agentID == server.id, $0.wasRefused, case .host(let host, _) = $0.key else { return false }
            return hosts.contains(host)
        }
        server.isProbing = true
        // Eager at first, then once a minute.
        server.nextProbe = now.addingTimeInterval(now.timeIntervalSince(since) < 600 ? 15 : 60)
        let ping = ping
        Task { [weak self] in
            var answers = refused
            if !answers { answers = await ping(hosts) }
            guard self != nil else { return }
            server.isProbing = false
            guard !server.isOnline else { return }
            let reach: Server.Reach = answers ? .answersPing : .silent
            if server.reach != reach { server.reach = reach }
        }
    }

    /// Addresses that can only be this machine. Its address at home may belong to
    /// something else on another network, so that one counts only when we're on
    /// the same network range.
    private func pingTargets(_ server: Server) -> [String] {
        let manual = Set((config?.manualHosts ?? []).compactMap(EndpointKey.parse))
        var hosts = server.info?.addresses ?? []
        for key in server.endpoints where manual.contains(key) {
            if case .host(let host, _) = key { hosts.append(host) }
        }
        if let local = server.directAddress {
            let range = local.split(separator: ".").dropLast()
            if LocalAddresses.physical().contains(where: { $0.address.split(separator: ".").dropLast() == range }) { hosts.append(local) }
        }
        return hosts
    }

    private func startPathMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let signature = path.availableInterfaces.map(\.name).joined(separator: ",") + "\(path.gateways)"
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.networkChanged(satisfied, signature) } }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
    }

    /// Another Wi-Fi, a cable, Tailscale turned on: try every route again at once.
    private func networkChanged(_ satisfied: Bool, _ signature: String) {
        let first = networkSignature.isEmpty
        guard satisfied != hasNetwork || signature != networkSignature else { return }
        hasNetwork = satisfied
        networkSignature = signature
        guard !first, satisfied else { return }
        graceUntil = max(graceUntil, Date().addingTimeInterval(20))
        for server in servers.values where !server.isOnline { server.nextProbe = .distantPast }
        for link in links.values where !link.isStandby { link.retryNow() }
    }

    private func linkDisconnected(_ link: PeerLink) {
        guard let id = link.agentID, let server = servers[id], server.activeLink === link else { return }
        server.activeLink = nil
        server.isOnline = false
        // From when it went quiet, not from when we noticed.
        server.offlineSince = max(server.lastSeen ?? Date(), watchingSince)
        server.disconnectedAt = Date()
        server.reach = nil
        server.nextProbe = .distantPast
        server.saidAsleep = server.isAsleep
        if case .failed(let reason) = link.state { server.lastError = reason }
        // Give any alternate route to the same Mac a chance right away.
        for other in links.values where other.agentID == id && other !== link {
            other.isStandby = false
            other.retryNow()
        }
    }

    private func handle(_ message: WireMessage, from link: PeerLink) {
        switch message {
        case .hello(let info):
            adopt(link, info: info)
        case .history(let fine, let coarse):
            guard let server = server(for: link) else { return }
            server.history.replace(fine: fine, coarse: coarse)
            server.historyVersion += 1
            if let last = fine.last { server.latest = last }
            explainReturn(of: server, history: server.history)
        case .sample(let sample):
            guard let server = server(for: link) else { return }
            server.history.append(sample)
            server.latest = sample
            server.lastSeen = Date()
            if server.isAsleep { server.isAsleep = false }
            if server.isAway { server.isAway = false }
        case .events(let events):
            guard let server = server(for: link) else { return }
            server.events = events
            resolvePendingAlerts(for: server)
        case .processes(let snapshot):
            server(for: link)?.processes = snapshot
        case .docker(let snapshot):
            guard let server = server(for: link) else { return }
            let previous = server.docker
            server.docker = snapshot
            if let previous { checkContainers(server, before: previous, after: snapshot) }
        case .media(let snapshot):
            server(for: link)?.media = snapshot
        case .internet(let health):
            guard let server = server(for: link) else { return }
            let previous = server.internet
            server.internet = health
            if server.isThisMac { checkInternet(server, before: previous, after: health) }
        case .alerts(let alerts):
            guard server(for: link) != nil else { return }
            onRemoteAlerts?(alerts)
        case .trend:
            break // The full history follows.
        case .asleep:
            guard let server = server(for: link) else { return }
            server.isAsleep = true
            if !server.watchesOffline { server.isAway = true }
        case .tailscale(let status):
            guard let server = server(for: link) else { return }
            server.tailscale = status
            // Tailscale may have come up after it said hello.
            if let address = status.address, server.info?.addresses?.contains(address) != true {
                server.info?.addresses = (server.info?.addresses ?? []).filter { !LocalAddresses.isTailscale($0) } + [address]
                saveKnownServers()
                syncLinks()
            }
        case .link(let network):
            guard let server = server(for: link) else { return }
            server.link = network
            let direct = Self.directAddress(of: server, via: link)
            if server.directAddress != direct {
                server.directAddress = direct
                saveKnownServers()
                syncLinks()
            }
        case .arrangement(let other):
            if server(for: link)?.isThisMac == false { adopt(other) }
        case .artwork(let artwork):
            guard let server = server(for: link) else { return }
            ArtworkStore.shared.store(artwork, from: server.id)
        case .picture(let picture):
            DevicePictures.shared.store(picture)
        }
    }

    private func server(for link: PeerLink) -> Server? {
        guard let id = link.agentID, let server = servers[id], server.activeLink === link else { return nil }
        return server
    }

    private func adopt(_ link: PeerLink, info: HostInfo) {
        link.agentID = info.agentID
        let server: Server
        if let existing = servers[info.agentID] {
            server = existing
        } else {
            server = Server(id: info.agentID, name: info.name)
            servers[info.agentID] = server
        }
        server.isThisMac = info.agentID == settings.agentID

        if let active = server.activeLink, active !== link, active.state == .connected {
            // Already connected to this Mac by another route.
            link.isStandby = true
            link.close(retryAfter: 60)
            return
        }

        let now = Date()
        server.activeLink = link
        // Addresses it told us about are remembered with `info`, and may change hands.
        let isOurs = { if case .bonjour = link.key { true } else { self.config?.manualHosts.contains { EndpointKey.parse($0) == link.key } == true } }()
        if isOurs, !server.endpoints.contains(link.key) { server.endpoints.append(link.key) }
        let restarted = Self.hasRestarted(server, info)
        if restarted { server.pendingRestart = info.bootTime }
        if server.alertedDown || server.downtimes.last?.cause == .ongoing { server.pendingReturn = now }
        server.info = info
        server.reachedAt = link.remoteAddress
        server.port = link.remotePort ?? server.port
        server.directAddress = Self.directAddress(of: server, via: link)
        server.ownName = info.name
        server.name = arrangement.names?[server.id] ?? info.name
        server.isOnline = true
        server.lastSeen = now
        server.offlineSince = nil
        server.alertedDown = false
        server.reach = nil
        server.isAsleep = false
        server.isAway = false
        server.lastError = nil
        server.lastBootTime = info.bootTime
        server.lastBootID = info.bootID
        saveKnownServers()
        syncLinks()
    }

    /// Bonjour only finds what's on our own network; otherwise the address we reached tells.
    private static func directAddress(of server: Server, via link: PeerLink) -> String? {
        if let reached = link.remoteAddress, LocalAddresses.isTailscale(reached) { return nil }
        if case .bonjour = link.key { return link.remoteAddress ?? server.link?.address }
        return link.remoteAddress.flatMap { $0.hasPrefix("127.") ? nil : $0 }
    }

    /// Boot times move when a clock is corrected, by a lot on a Raspberry Pi; the
    /// boot ID doesn't.
    static func hasRestarted(_ server: Server, _ info: HostInfo) -> Bool {
        if let before = server.lastBootID, let now = info.bootID { return before != now }
        guard let before = server.lastBootTime else { return false }
        if info.bootID != nil {
            // Just updated to a version whose boot time can be trusted: up since before we last saw it?
            guard let seen = server.lastSeen, info.bootTime > seen.addingTimeInterval(-60) else { return false }
        }
        return abs(before.timeIntervalSince(info.bootTime)) > 30
    }

    // MARK: - Alerts

    /// Every machine gone at the same time is one event, and more likely about us.
    private func checkLostAll(now: Date) {
        let others = servers.values.filter { !$0.isThisMac }
        let fresh = others.filter { $0.watchesOffline && !$0.alertedDown }
        guard fresh.count >= 2, now >= graceUntil, others.allSatisfy({ !$0.isOnline }),
              fresh.contains(where: { isOverdue($0, now) }),
              fresh.allSatisfy({ $0.reach == .silent || !hasNetwork }) else { return }
        for server in fresh {
            markDown(server)
            server.lostWithOthers = true
        }
        lostAllSince = now
        let us = settings.trimmedName
        let mine = servers[settings.agentID]?.internet
        let body = !hasNetwork || mine?.hasLocalNetwork == false
            ? "\(us) has no network connection, so this says nothing about the machines."
            : mine?.isUp == false
                ? "\(us) can't reach the internet either, so it's most likely your network, not the machines."
                : "They all went quiet at once: a network or power problem is more likely than each of them failing."
        raise(AlertRecord(serverID: nil, serverName: us, kind: .down,
                          title: "\(us) can't reach any machine", body: body), deliver: true)
    }

    private func isOverdue(_ server: Server, _ now: Date) -> Bool {
        // Always some time to reconnect: a stalled connection can be noticed late.
        guard !server.isOnline, let since = server.offlineSince, now.timeIntervalSince(server.disconnectedAt) >= 10 else { return false }
        return now.timeIntervalSince(since) >= TimeInterval(max(settings.alertDelay, 10))
    }

    private func markDown(_ server: Server) {
        server.alertedDown = true
        guard !server.isThisMac, server.downtimes.last?.cause != .ongoing else { return }
        server.downtimes.append(Downtime(start: server.offlineSince ?? Date()))
        if server.downtimes.count > Self.maxDowntimes { server.downtimes.removeFirst(server.downtimes.count - Self.maxDowntimes) }
        saveDowntimes()
    }

    private func checkDown(_ server: Server, now: Date) {
        // It was on when we alerted, and has gone silent since.
        let worse = server.alertedDown && server.alertedUnanswered && server.reach == .silent
        guard !server.alertedDown || worse, now >= graceUntil, isOverdue(server, now), let since = server.offlineSince else { return }
        guard server.watchesOffline else {
            // A closed laptop isn't an outage.
            if !server.isAway { server.isAway = true }
            return
        }
        // Without a network of our own we know nothing.
        guard hasNetwork || server.isThisMac else { return }
        // Give the first check a moment to finish.
        if server.reach == nil, !server.isThisMac, now.timeIntervalSince(since) < TimeInterval(max(settings.alertDelay, 10) + 15) { return }

        markDown(server)
        server.alertedUnanswered = server.reach == .answersPing && !server.isAsleep
        let quiet = "No response for \(Format.duration(now.timeIntervalSince(since)))"
            + (server.lastSeen.map { ", last data \(Format.time($0))." } ?? ".")
        let title: String, body: String
        if server.isAsleep {
            title = "\(server.name) went to sleep"
            body = quiet
        } else if server.alertedUnanswered {
            title = "Pilotlight isn't answering on \(server.name)"
            body = "The machine itself is on: it answers a ping. Pilotlight may have quit there. \(quiet)"
        } else {
            title = "\(server.name) is down"
            let together = servers.values.filter {
                $0.id != server.id && !$0.isThisMac && !$0.isOnline && $0.watchesOffline
                    && abs(($0.offlineSince ?? .distantPast).timeIntervalSince(since)) < 60
            }.map(\.name).sorted()
            body = quiet + " It doesn't answer a ping either, so it's off or its network is down. You'll hear which when it's back."
                + (together.isEmpty ? "" : " \(together.joined(separator: ", ")) went quiet at the same time.")
        }
        raise(AlertRecord(serverID: server.id, serverName: server.name, kind: .down, title: title, body: body),
              deliver: !server.muted)
    }

    /// Alerts when a running container stops, crashes or starts restart-looping,
    /// and when one we alerted about is running again. Containers that disappear
    /// (removed, or Docker itself quit) don't alert.
    private func checkContainers(_ server: Server, before: DockerSnapshot, after: DockerSnapshot) {
        guard after.problem == nil else { return }
        let old = Dictionary(before.containers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for container in after.containers {
            guard let was = old[container.id], was.state != container.state else { continue }
            if was.isRunning && !container.isRunning {
                server.stoppedContainers.insert(container.id)
                let crashed = container.state == "restarting" || container.state == "dead"
                    || !(container.exitCode.map { [0, 143].contains($0) } ?? true)
                raise(AlertRecord(serverID: server.id, serverName: server.name, kind: .containerStopped,
                                  title: crashed ? "\(container.name) crashed on \(server.name)"
                                                 : "\(container.name) stopped on \(server.name)",
                                  body: "Docker container \(container.name) (\(container.image)): \(container.status)."),
                      deliver: settings.alertOnContainers && !server.muted)
            } else if container.isRunning, server.stoppedContainers.remove(container.id) != nil {
                raise(AlertRecord(serverID: server.id, serverName: server.name, kind: .containerRecovered,
                                  title: "\(container.name) is running again on \(server.name)",
                                  body: "Docker container \(container.name): \(container.status)."),
                      deliver: settings.alertOnContainers && settings.alertOnRecovery && !server.muted)
            }
        }
    }

    /// Each Mac alerts about its own view of the internet (and webhooks only
    /// get through once it's back, so the recovery alert carries the details).
    private func checkInternet(_ server: Server, before: InternetHealth?, after: InternetHealth) {
        guard let before, before.isUp != nil, before.isUp != after.isUp, after.hasLocalNetwork, before.hasLocalNetwork else { return }
        let deliver = settings.alertOnInternet
        if after.isUp == false {
            raise(AlertRecord(serverID: server.id, serverName: server.name, kind: .internetDown,
                              title: "Internet is down",
                              body: "\(server.name) can't reach the internet since \(Format.time(after.since)). Your local network is still up."),
                  deliver: deliver)
        } else if after.isUp == true, let outage = after.outages.last, let end = outage.end {
            raise(AlertRecord(serverID: server.id, serverName: server.name, kind: .internetRestored,
                              title: "Internet is back",
                              body: "The internet was down for \(Format.duration(end.timeIntervalSince(outage.start))), from \(Format.time(outage.start)) to \(Format.time(end))."),
                  deliver: deliver)
        }
    }

    /// Its events are in. A plain restart can be reported now; what happened during
    /// a downtime also needs its history, which comes last.
    private func resolvePendingAlerts(for server: Server) {
        guard let back = server.pendingReturn else {
            if let boot = server.pendingRestart { announceRestart(of: server, boot: boot, downtime: nil) }
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            // Some never send one. Without it there's less to go on, but there's still news.
            if server.pendingReturn == back { self?.explainReturn(of: server) }
        }
    }

    private func restartEvent(_ server: Server, _ boot: Date) -> HostEvent? {
        server.events.last { abs($0.date.timeIntervalSince(boot)) < 300 }
    }

    /// It's back: find out what really happened, and say so.
    private func explainReturn(of server: Server, history: SampleHistory = SampleHistory()) {
        guard let back = server.pendingReturn else { return }
        server.pendingReturn = nil
        let boot = server.pendingRestart
        let withOthers = server.lostWithOthers
        server.lostWithOthers = false
        server.alertedUnanswered = false

        var downtime = server.downtimes.last.flatMap { $0.cause == .ongoing ? $0 : nil } ?? Downtime(start: back)
        downtime.resolve(end: back, evidence: .init(
            newBoot: boot, event: boot.flatMap { restartEvent(server, $0) }, saidAsleep: server.saidAsleep,
            history: history, internet: server.internet))
        if server.downtimes.last?.id == downtime.id {
            server.downtimes[server.downtimes.count - 1] = downtime
            saveDowntimes()
        }

        if withOthers, let since = lostAllSince {
            lostAllSince = nil
            raise(AlertRecord(serverID: nil, serverName: settings.trimmedName, kind: .recovered,
                              title: "\(settings.trimmedName) can reach your machines again",
                              body: "It couldn't for \(Format.duration(back.timeIntervalSince(since)))."),
                  deliver: settings.alertOnRecovery)
        }
        if let boot {
            announceRestart(of: server, boot: boot, downtime: downtime)
        } else {
            raise(AlertRecord(serverID: server.id, serverName: server.name, kind: .recovered,
                              title: "\(server.name) is back online",
                              body: "\(downtime.title), \(Format.duration(downtime.duration)). \(downtime.detail)"),
                  deliver: settings.alertOnRecovery && !server.muted && !withOthers)
        }
    }

    private func announceRestart(of server: Server, boot: Date, downtime: Downtime?) {
        server.pendingRestart = nil
        let event = restartEvent(server, boot)
        let unexpected = event?.kind == .unexpectedRestart
        var body = downtime?.detail ?? ""
        if downtime == nil {
            body = "Back up since \(Format.time(boot))."
            if let downSince = event?.downSince, downSince <= boot { body += " Last seen alive \(Format.time(downSince))." }
            if let detail = event?.detail { body += " \(detail)" }
        }
        raise(AlertRecord(serverID: server.id, serverName: server.name,
                          kind: unexpected ? .unexpectedRestart : .restart,
                          title: unexpected ? "\(server.name) restarted unexpectedly" : "\(server.name) restarted",
                          body: body),
              deliver: (settings.alertOnRestart || (downtime != nil && settings.alertOnRecovery)) && !server.muted)
    }

    private func raise(_ alert: AlertRecord, deliver: Bool) {
        guard let alerter else { return }
        alerts.insert(alert, at: 0)
        if alerts.count > Self.maxAlerts { alerts.removeLast(alerts.count - Self.maxAlerts) }
        saveAlerts()
        onAlertsChanged?()
        if deliver { alerter.deliver(alert) }
    }

    private func systemDidWake() {
        // Connections died while we slept; don't blame the servers for it.
        let now = Date()
        graceUntil = now.addingTimeInterval(30)
        watchingSince = now
        for server in servers.values where !server.isOnline && !server.alertedDown { server.offlineSince = now }
        retryAll()
    }

    // MARK: - Bonjour

    private func startBrowser() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Transport.serviceType, domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.bonjourKeys = Set(results.compactMap { result in
                    if case .service(let name, _, _, _) = result.endpoint { return EndpointKey.bonjour(name: name) }
                    return nil
                })
                self.syncLinks()
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    self.browserIssue = nil
                case .waiting(let error), .failed(let error):
                    if case .dns(let code) = error, code == -65570 {
                        self.browserIssue = "Local Network access is turned off for Pilotlight. Turn it on in System Settings > Privacy & Security > Local Network."
                    } else {
                        self.browserIssue = "Bonjour discovery isn't working: \(error.localizedDescription)"
                    }
                    if case .failed = state {
                        self.stopBrowser()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                            MainActor.assumeIsolated {
                                if self?.config?.useBonjour == true, self?.isRunning == true { self?.startBrowser() }
                            }
                        }
                    }
                default:
                    break
                }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    private func stopBrowser() {
        browser?.cancel()
        browser = nil
        bonjourKeys = []
        browserIssue = nil
    }

    // MARK: - Persistence

    private func loadKnownServers() {
        guard let data = defaults.data(forKey: "knownServers"),
              let records = try? JSONDecoder().decode([KnownServer].self, from: data) else { return }
        for record in records {
            let server = Server(id: record.id, name: record.name)
            server.endpoints = record.endpoints
            server.lastBootTime = record.lastBootTime
            server.muted = record.muted
            server.alertsWhenOffline = record.alertsWhenOffline
            server.info = record.info
            server.lastBootID = record.info?.bootID
            server.directAddress = record.directAddress
            server.port = record.port
            server.lastSeen = record.lastSeen
            server.ownName = record.info?.name ?? record.name
            server.isThisMac = record.id == settings.agentID
            servers[record.id] = server
        }
    }

    private func saveKnownServers() {
        let records = servers.values.map(\.record)
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: "knownServers") }
        onKnownServersSaved?(records)
    }

    private func loadDowntimes() {
        guard let data = defaults.data(forKey: "downtimes"),
              let saved = try? JSONDecoder().decode([String: [Downtime]].self, from: data) else { return }
        for (id, downtimes) in saved {
            guard let server = servers[id] else { continue }
            server.downtimes = downtimes
            if let last = downtimes.last, last.cause == .ongoing {
                server.alertedDown = true
                server.offlineSince = last.start
            }
        }
    }

    private func saveDowntimes() {
        let all = servers.compactMapValues { $0.downtimes.isEmpty ? nil : $0.downtimes }
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: "downtimes") }
    }

    private func loadAlerts() {
        guard let data = defaults.data(forKey: "alertLog"),
              let records = try? JSONDecoder().decode([AlertRecord].self, from: data) else { return }
        alerts = records
    }

    private func saveAlerts() {
        if let data = try? JSONEncoder().encode(alerts) { defaults.set(data, forKey: "alertLog") }
    }
}
