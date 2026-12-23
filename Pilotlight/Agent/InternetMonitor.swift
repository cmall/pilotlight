import Foundation
import Network
import Observation

/// Watches this Mac's internet connection: a reachability/latency check every
/// 30 seconds, an outage log, and periodic speed tests with Apple's
/// `networkQuality` tool.
@Observable
final class InternetMonitor {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    static let checkInterval: TimeInterval = 30
    nonisolated static let probeTargets = ["1.1.1.1", "8.8.8.8", "9.9.9.9"]

    private(set) var health: InternetHealth

    /// Every machine tests its own connection, but not while another one is
    /// testing: on a shared connection both would come out slow.
    @ObservationIgnored var isAnotherTesting: () -> Bool = { false }
    @ObservationIgnored var onNetworkChange: (() -> Void)?
    /// On a phone's hotspot or in Low Data Mode, only test when asked.
    @ObservationIgnored private var isMetered = false
    @ObservationIgnored var speedTestInterval: TimeInterval = 6 * 3600 {
        didSet {
            guard oldValue != speedTestInterval, let next = health.nextSpeedTest else { return }
            health.nextSpeedTest = min(next, Date().addingTimeInterval(speedTestInterval))
        }
    }
    var speedTestsEnabled: Bool {
        get { health.speedTestsEnabled }
        set {
            guard newValue != health.speedTestsEnabled else { return }
            health.speedTestsEnabled = newValue
            health.isSpeedTester = newValue
            onChange?(health)
        }
    }
    @ObservationIgnored var onChange: ((InternetHealth) -> Void)?

    @ObservationIgnored private let store: URL?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var hasPath = true
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var pendingOutageStart: Date?
    @ObservationIgnored private var minuteSamples: [Double?] = []
    @ObservationIgnored private var minuteStart = Date()

    init(store: URL? = InternetMonitor.defaultStore()) {
        self.store = store
        var health = InternetHealth(t: Date(), isUp: nil, hasLocalNetwork: true, latencyMs: nil, since: Date(),
                                    outages: [], latency: [], speedTests: [], isSpeedTester: true,
                                    speedTestRunning: false, nextSpeedTest: nil)
        if let store, let data = try? Data(contentsOf: store),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            health.outages = saved.outages
            health.latency = saved.latency.filter { $0.t > Date().addingTimeInterval(-86_400) }
            health.speedTests = saved.speedTests
            // An outage still open when we quit ended at an unknown time; close it at the last sample.
            if let i = health.outages.lastIndex(where: { $0.end == nil }) {
                health.outages[i].end = health.latency.last?.t ?? health.outages[i].start
            }
        }
        self.health = health
    }

    func start() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let metered = path.isExpensive || path.isConstrained
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isMetered = metered
                    self.onNetworkChange?()
                    guard self.hasPath != satisfied else { return }
                    self.hasPath = satisfied
                    self.check()
                }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 2
        // First speed test a little after launch, staggered so restarts don't stampede.
        let last = health.speedTests.last?.t ?? .distantPast
        health.nextSpeedTest = max(Date().addingTimeInterval(.random(in: 300...900)), last.addingTimeInterval(speedTestInterval))
        check()
    }

    /// A sleeping Mac's network comes and goes; that's not an outage.
    func setAsleep(_ asleep: Bool) {
        isAsleep = asleep
        failures = 0
        pendingOutageStart = nil
        guard !asleep else { return }
        // The network needs a moment after waking.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func tick() {
        check()
        if !isAsleep, let next = health.nextSpeedTest, Date() >= next { runSpeedTest(scheduled: true) }
    }

    // MARK: Reachability

    func check() {
        guard !isAsleep else { return }
        let hasPath = self.hasPath
        Task {
            let latency = hasPath ? await Self.probe() : nil
            self.record(latency: latency, hasPath: hasPath)
        }
    }

    private func record(latency: Double?, hasPath: Bool) {
        guard !isAsleep else { return }
        let now = Date()
        health.t = now
        health.hasLocalNetwork = hasPath
        health.latencyMs = latency

        if latency != nil {
            failures = 0
            pendingOutageStart = nil
            if health.isUp != true {
                if let i = health.outages.lastIndex(where: { $0.end == nil }) { health.outages[i].end = now }
                health.isUp = true
                health.since = now
            }
        } else if hasPath {
            // Two failed checks in a row (about a minute) before calling it an outage.
            failures += 1
            if failures == 1 { pendingOutageStart = now }
            if failures >= 2, health.isUp != false {
                health.isUp = false
                health.since = pendingOutageStart ?? now
                health.outages.append(InternetOutage(start: health.since))
                if health.outages.count > 200 { health.outages.removeFirst(health.outages.count - 200) }
            }
        } else if health.isUp != false {
            // This Mac lost its own network (cable, Wi-Fi): not an internet outage.
            health.isUp = false
            health.since = now
        }

        minuteSamples.append(latency)
        if now.timeIntervalSince(minuteStart) >= 59 {
            let ok = minuteSamples.compactMap { $0 }
            health.latency.append(LatencyPoint(t: now, ms: ok.isEmpty ? nil : ok.reduce(0, +) / Double(ok.count)))
            let cutoff = now.addingTimeInterval(-86_400)
            health.latency.removeAll { $0.t < cutoff }
            minuteSamples = []
            minuteStart = now
            save()
        }
        onChange?(health)
    }

    /// Fastest TCP connect time (ms) to a few anycast DNS providers on port 443;
    /// nil if none answer within 3 seconds.
    nonisolated static func probe() async -> Double? {
        await withTaskGroup(of: Double?.self) { group in
            for host in probeTargets {
                group.addTask { await connectTime(host: host, port: 443, timeout: 3) }
            }
            var best: Double?
            for await result in group {
                if let r = result { best = min(best ?? r, r) }
            }
            return best
        }
    }

    nonisolated static func connectTime(host: String, port: UInt16, timeout: TimeInterval) async -> Double? {
        /// Resumes the continuation exactly once, whichever of ready/failed/timeout comes first.
        final class Once: @unchecked Sendable {
            nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

            private let lock = NSLock()
            private var continuation: CheckedContinuation<Double?, Never>?
            let connection: NWConnection
            init(_ c: CheckedContinuation<Double?, Never>, _ connection: NWConnection) {
                continuation = c
                self.connection = connection
            }
            func finish(_ value: Double?) {
                let c = lock.withLock { () -> CheckedContinuation<Double?, Never>? in
                    defer { continuation = nil }
                    return continuation
                }
                guard let c else { return }
                connection.cancel()
                c.resume(returning: value)
            }
        }
        return await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let once = Once(continuation, connection)
            let queue = DispatchQueue(label: "Pilotlight.probe")
            let start = DispatchTime.now().uptimeNanoseconds
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.finish(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                case .failed, .waiting, .cancelled: once.finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { once.finish(nil) }
        }
    }

    // MARK: Speed tests

    func runSpeedTest(scheduled: Bool) {
        health.nextSpeedTest = Date().addingTimeInterval(speedTestInterval)
        health.isSpeedTester = speedTestsEnabled
        if scheduled, speedTestsEnabled, isAnotherTesting() {
            health.nextSpeedTest = Date().addingTimeInterval(.random(in: 90...300))
            return
        }
        guard !health.speedTestRunning, health.isUp == true, !scheduled || (speedTestsEnabled && !isMetered) else {
            onChange?(health)
            return
        }
        #if APPSTORE
        return
        #else
        health.speedTestRunning = true
        onChange?(health)
        Task {
            let result = await Self.networkQuality()
            self.health.speedTestRunning = false
            if let result {
                self.health.speedTests.append(result)
                if self.health.speedTests.count > 500 { self.health.speedTests.removeFirst(self.health.speedTests.count - 500) }
                self.save()
            }
            self.onChange?(self.health)
        }
        #endif
    }

    /// Runs `networkQuality -c -s` (download then upload, JSON output). Takes about 30 seconds.
    nonisolated static func networkQuality() async -> SpeedTestResult? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
                process.arguments = ["-c", "-s", "-M", "40"]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { continuation.resume(returning: nil); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: parseNetworkQuality(data, at: Date()))
            }
        }
    }

    nonisolated static func parseNetworkQuality(_ data: Data, at date: Date) -> SpeedTestResult? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let json = JSON(object)
        guard let down = json["dl_throughput"].double, let up = json["ul_throughput"].double else { return nil }
        let responsiveness = json["responsiveness"].double ?? json["dl_responsiveness"].double
        return SpeedTestResult(t: date, download: down, upload: up, latencyMs: json["base_rtt"].double,
                               responsiveness: responsiveness, interface: json["interface_name"].string)
    }

    // MARK: Persistence

    private struct Saved: Codable {
        var outages: [InternetOutage]
        var latency: [LatencyPoint]
        var speedTests: [SpeedTestResult]
    }

    private func save() {
        guard let store else { return }
        let saved = Saved(outages: health.outages, latency: health.latency, speedTests: health.speedTests)
        try? JSONEncoder().encode(saved).write(to: store, options: .atomic)
    }

    nonisolated static func defaultStore() -> URL? {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true) else { return nil }
        let dir = support.appending(path: "Pilotlight")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "internet.json")
    }
}
