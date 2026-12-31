import AppKit
import Foundation
import Observation

/// The "share this Mac" side: samples this Mac every two seconds, keeps a day
/// of history, records restarts, and serves all of it to monitors.
@Observable
final class AgentService {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    struct Config: Equatable {
        var enabled: Bool
        var name: String
        var port: UInt16
        var networkKey: String
        var agentID: String
    }

    static let sampleInterval: TimeInterval = 2

    private(set) var serverState: AgentServer.State = .stopped
    private(set) var monitorCount = 0
    private(set) var latest: Sample?
    private(set) var processes: ProcessSnapshot?
    private(set) var docker: DockerSnapshot?
    private(set) var tailscale: TailscaleStatus?
    private(set) var link: NetworkLink?

    @ObservationIgnored let restartTracker: RestartTracker
    let media = MediaCollector()
    let internet: InternetMonitor
    @ObservationIgnored private let sampler = SystemSampler()
    @ObservationIgnored private let processSampler: ProcessSampler
    @ObservationIgnored private let dockerMonitor = DockerMonitor()
    @ObservationIgnored private var detailTicks = 0
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var keeper = TailscaleKeeper()
    @ObservationIgnored var keepTailscaleRunning = false
    @ObservationIgnored private var history = SampleHistory()
    @ObservationIgnored private var server: AgentServer!
    @ObservationIgnored private var config: Config?
    @ObservationIgnored private var sampleTimer: Timer?
    @ObservationIgnored private var heartbeatTimer: Timer?
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?

    /// Supplies the alert log sent to phones.
    @ObservationIgnored var recentAlerts: () -> [AlertRecord] = { [] }

    /// Pictures for phones, which can't look them up themselves.
    @ObservationIgnored var pictures: () -> [DevicePicture] = { [] }

    @ObservationIgnored var arrangement: () -> Arrangement? = { nil }

    func broadcast(_ arrangement: Arrangement) { server.broadcast(.arrangement(arrangement)) }

    func broadcastAlerts() { server.broadcast(.alerts(recentAlerts())) }

    var events: [HostEvent] { restartTracker.events }
    var isSharing: Bool { config?.enabled == true }

    init(restartTracker: RestartTracker = RestartTracker(), internet: InternetMonitor = InternetMonitor(),
         seesAllUsers: Bool = false) {
        self.restartTracker = restartTracker
        self.internet = internet
        processSampler = ProcessSampler(seesAllUsers: seesAllUsers)
        server = AgentServer { [weak self] in self?.greeting() ?? [] }
        server.onStateChange = { [weak self] state in
            self?.serverState = state
            if case .failed = state { self?.scheduleRetry() }
        }
        server.onClientCountChange = { [weak self] count in self?.monitorCount = count }

        // Sample and heartbeat even when not sharing, so restart tracking and the
        // "This Mac" readout always work.
        sampleTimer = Timer.scheduledTimer(withTimeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.takeSample() }
        }
        sampleTimer?.tolerance = 0.2
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.restartTracker.heartbeat()
                self?.checkConnections()
            }
        }
        heartbeatTimer?.tolerance = 5
        checkConnections()

        media.onChange = { [weak self] snapshot in self?.server.broadcast(.media(snapshot)) }
        media.artwork.onNew = { [weak self] in self?.server.broadcast(.artwork($0)) }
        internet.onNetworkChange = { [weak self] in self?.checkConnections() }
        internet.onChange = { [weak self] health in self?.server.broadcast(.internet(health)) }
        internet.start()

        guard !BackgroundService.isRunning else { return } // It has its own ways to hear about these.
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartTracker.markPoweringOff() }
        }
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAsleep(true) }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAsleep(false) }
        }
    }

    func configure(_ new: Config) {
        guard new != config else { return }
        config = new
        retryTimer?.invalidate()
        if new.enabled && !new.networkKey.isEmpty {
            server.start(port: new.port, networkKey: new.networkKey, bonjourName: new.name, agentID: new.agentID)
            beginActivity()
        } else {
            server.stop()
            endActivity()
        }
    }

    func setAsleep(_ asleep: Bool) {
        isAsleep = asleep
        if asleep { server.broadcast(.asleep) }
        internet.setAsleep(asleep)
        if !asleep { checkConnections() }
    }

    func serviceWillStop() {
        restartTracker.markPoweringOff()
        server.stop()
    }

    func appWillTerminate() {
        restartTracker.markAppQuit()
        server.stop()
    }

    private func checkConnections() {
        Task {
            let status = await TailscaleMonitor.read()
            if keepTailscaleRunning, !isAsleep, keeper.shouldRestart(status.state) {
                NSLog("Pilotlight: Tailscale is off; turning it back on")
                await TailscaleMonitor.restart()
            }
            guard status != tailscale else { return }
            tailscale = status
            server.broadcast(.tailscale(status))
        }
        Task {
            let current = await Task.detached(priority: .utility) { NetworkLinkReader.read() }.value
            guard let current, current != link else { return }
            link = current
            server.broadcast(.link(current))
        }
    }

    private func takeSample() {
        let sample = sampler.sample()
        latest = sample
        history.append(sample)
        // Asleep but briefly awake for maintenance: as far as anyone else cares, still asleep.
        if !isAsleep { server.broadcast(.sample(sample)) }

        // Process and container breakdowns every 6 seconds; they cost more to
        // gather and change less.
        detailTicks += 1
        guard detailTicks % 3 == 1 else { return }
        let cpuCount = ProcessInfo.processInfo.activeProcessorCount
        let snapshot = processSampler.sample(systemCPU: sample.cpuTotal, cpuCount: cpuCount)
        processes = snapshot
        server.broadcast(.processes(snapshot))

        // Without Docker, look for it again only once a minute.
        if docker?.engine != nil || detailTicks % 30 == 1 {
            dockerMonitor.poll { [weak self] snapshot in
                guard let self else { return }
                self.docker = snapshot
                self.server.broadcast(.docker(snapshot))
            }
        }
    }

    private func greeting() -> [WireMessage] {
        guard let config else { return [] }
        // Small messages first, then the history, then posters: widgets hang up after `.trend`.
        let messages: [WireMessage?] = [
            .hello(SystemInfo.hostInfo(agentID: config.agentID, name: config.name)),
            latest.map { .sample($0) },
            .events(restartTracker.events),
            processes.map { .processes($0) },
            docker.map { .docker($0) },
            media.snapshot.map { .media($0) },
            .internet(internet.health),
            tailscale.map { .tailscale($0) },
            link.map { .link($0) },
            isAsleep ? .asleep : nil,
            arrangement().map { .arrangement($0) },
            .alerts(recentAlerts()),
            .trend(Trend(history)),
        ] + pictures().map { .picture($0) } + [
            .history(fine: history.fine, coarse: history.coarse),
        ] + media.artwork.current.map { .artwork($0) }
        return messages.compactMap { $0 }
    }

    private func scheduleRetry() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let config = self.config else { return }
                self.config = nil
                self.configure(config)
            }
        }
    }

    /// Keeps App Nap from throttling the sampler while this Mac is shared.
    private func beginActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Sharing system statistics with Pilotlight monitors")
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}
