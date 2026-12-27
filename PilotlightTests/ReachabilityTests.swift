import XCTest
@testable import Pilotlight

final class ReachabilityTests: XCTestCase {
    private let end = Date(timeIntervalSince1970: 1_790_000_000)

    private func history(_ from: Date, _ to: Date) -> SampleHistory {
        var h = SampleHistory()
        for t in stride(from: from.timeIntervalSince1970, to: to.timeIntervalSince1970, by: 2) {
            h.append(Sample(t: Date(timeIntervalSince1970: t), cpuUser: 0, cpuSystem: 0, memApp: 0, memWired: 0, memCompressed: 0,
                            swapUsed: 0, pressure: 1, netIn: 0, netOut: 0, load1: 0, diskFree: nil, thermal: 0))
        }
        return h
    }

    private func resolved(_ minutes: Double, _ evidence: Downtime.Evidence) -> Downtime {
        var d = Downtime(start: end - minutes * 60)
        d.resolve(end: end, evidence: evidence)
        return d
    }

    func testItsOwnRecordsSettleWhatHappened() {
        // Recorded all along: the network. Whose, its own internet checks say.
        var e = Downtime.Evidence()
        e.history = history(end - 7_200, end)
        var health = InternetHealth(t: end, isUp: true, hasLocalNetwork: true, since: end, outages: [], latency: [], speedTests: [],
                                    isSpeedTester: false, speedTestRunning: false)
        health.latency = (0..<60).map { LatencyPoint(t: end - Double($0) * 60 - 5, ms: 12) }
        e.internet = health
        XCTAssertEqual(resolved(4, e).cause, .network)
        XCTAssertTrue(resolved(4, e).detail.contains("Its internet kept working"), resolved(4, e).detail)
        XCTAssertEqual(resolved(90, e).cause, .network, "also when it's longer than the detailed history")
        XCTAssertEqual(resolved(1.2, e).cause, .network, "also when it's short")
        e.internet?.outages = [InternetOutage(start: end - 230, end: end - 20)]
        XCTAssertTrue(resolved(4, e).detail.contains("internet connection was down"))
        e.internet?.outages = []
        e.internet?.latency[2].ms = nil
        XCTAssertTrue(resolved(4, e).detail.contains("lost its own network"))

        // Pilotlight only started again near the end.
        e = .init(); e.history = history(end - 60, end)
        XCTAssertEqual(resolved(30, e).cause, .appStopped)

        // A hole in the middle.
        var hole = history(end - 7_200, end - 1_700)
        for s in history(end - 30, end).fine { hole.append(s) }
        e = .init(); e.history = hole
        XCTAssertEqual(resolved(30, e).cause, .asleep)
        e = .init(); e.saidAsleep = true
        XCTAssertEqual(resolved(30, e).cause, .asleep)
        XCTAssertEqual(resolved(30, .init()).cause, .stayedOn)
    }

    func testRestarts() {
        let boot = end - 40
        func evidence(_ kind: HostEvent.Kind, down: Date) -> Downtime.Evidence {
            .init(newBoot: boot, event: HostEvent(date: boot, downSince: down, kind: kind, detail: "Why."))
        }
        let crash = resolved(10, evidence(.unexpectedRestart, down: end - 590))
        XCTAssertEqual(crash.cause, .crashed)
        XCTAssertTrue(crash.detail.hasPrefix("It was off for 9m"), crash.detail)
        XCTAssertEqual(resolved(10, evidence(.cleanRestart, down: end - 590)).cause, .shutDown)
        XCTAssertTrue(resolved(60, evidence(.cleanRestart, down: end - 100)).detail.contains("network went first"))
        XCTAssertEqual(resolved(10, .init(newBoot: boot)).cause, .restarted)
        // An old agent on a Pi whose clock wasn't set yet: no made-up times.
        var odd = evidence(.unexpectedRestart, down: end - 590); odd.newBoot = end - 90_000
        XCTAssertEqual(resolved(10, odd).detail, "Why.")
    }

    @MainActor func testClockChangesAreNotRestarts() {
        var info = HostInfo(protocolVersion: 1, agentID: "A", name: "pi", model: "", chip: "", osVersion: "", cpuCount: 1,
                            memoryTotal: 1, bootTime: end, appVersion: "1", bootID: "one")
        let server = Server(id: "A", name: "pi")
        XCTAssertFalse(MonitorService.hasRestarted(server, info), "never seen before")
        server.lastBootTime = end - 50_000
        server.lastBootID = "one"
        XCTAssertFalse(MonitorService.hasRestarted(server, info), "the clock was set")
        info.bootID = "two"
        XCTAssertTrue(MonitorService.hasRestarted(server, info))
        server.lastBootID = nil
        server.lastSeen = end + 100
        XCTAssertFalse(MonitorService.hasRestarted(server, info), "updated, and up since before we last saw it")
        server.lastSeen = end - 100
        XCTAssertTrue(MonitorService.hasRestarted(server, info))
        info.bootID = nil
        XCTAssertTrue(MonitorService.hasRestarted(server, info), "older agents have only the time")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        _ = RestartTracker(directory: dir, currentBoot: end, bootID: "x", shutdownReason: nil)
        XCTAssertTrue(RestartTracker(directory: dir, currentBoot: end + 500, bootID: "x", shutdownReason: nil).events.isEmpty)
        let noted = RestartTracker(directory: dir, currentBoot: Date() + 5, bootID: "y", shutdownWasRecorded: { _, _ in true }, shutdownReason: nil)
        XCTAssertEqual(noted.events.map(\.kind), [.cleanRestart])
    }

    func testRoutesIncludeWhatTheMachineToldUs() throws {
        // Exactly what 1.7 saved for a Mac found by name at home that then moved away.
        let json = #"{"id":"A","name":"h","muted":false,"endpoints":[{"bonjour":{"name":"h"}}],"info":{"protocolVersion":1,"agentID":"A","name":"h","model":"Mac16,10","chip":"","osVersion":"","cpuCount":1,"memoryTotal":1,"bootTime":1,"appVersion":"1.7","addresses":["100.64.0.7"]}}"#
        var known = try JSONDecoder().decode(KnownServer.self, from: Data(json.utf8))
        XCTAssertEqual(known.routes, [.bonjour(name: "h"), .host("100.64.0.7", port: 52741)])
        known.directAddress = "192.168.1.9"
        known.port = 6000
        XCTAssertEqual(known.routes.dropFirst(), [.host("100.64.0.7", port: 6000), .host("192.168.1.9", port: 6000)])
    }

    func testPing() async {
        XCTAssertTrue(Ping.answers("127.0.0.1"))
        XCTAssertFalse(Ping.answers("192.0.2.1", tries: 1), "an address nobody has")
        let some = await Ping.anyAnswers(["192.0.2.1", "localhost"])
        let none = await Ping.anyAnswers([])
        XCTAssertTrue(some)
        XCTAssertFalse(none)
        XCTAssertEqual(Ping.checksum([0x45, 0x00, 0x00, 0x73, 0x00, 0x00, 0x40, 0x00, 0x40, 0x11, 0, 0, 0xc0, 0xa8, 0, 1, 0xc0, 0xa8, 0, 0xc7]), 0xb861)
    }

    private final class Sink: AlertSink {
        nonisolated deinit {}
        var alerts: [AlertRecord] = []
        func deliver(_ alert: AlertRecord) { alerts.append(alert) }
    }

    /// Real connections on this Mac: machines vanish, with and without answering a ping, and return.
    @MainActor private func run(_ ids: [String], pings: Bool) async throws -> (MonitorService, Sink, [AgentServer], UserDefaults) {
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        let settings = AppSettings(defaults: defaults)
        settings.alertDelay = 10
        let sink = Sink()
        let monitor = MonitorService(settings: settings, alerter: sink, defaults: defaults)
        monitor.ping = { _ in pings }
        var agents: [AgentServer] = [], hosts: [String] = []
        for (i, id) in ids.enumerated() {
            let began = Date()
            let agent = AgentServer { [self] in
                [.hello(HostInfo(protocolVersion: 1, agentID: id, name: id, model: "Mac16,10", chip: "", osVersion: "", cpuCount: 1,
                                 memoryTotal: 1, bootTime: self.end, appVersion: "1", bootID: "b")),
                 .events([]), .history(fine: history(began - 600, Date()).fine, coarse: [])]
            }
            let port = UInt16(58_410 + i)
            agent.start(port: port, networkKey: "k", bonjourName: nil, agentID: id)
            agents.append(agent)
            hosts.append("127.0.0.1:\(port)")
        }
        monitor.configure(.init(enabled: true, networkKey: "k", useBonjour: false, manualHosts: hosts))
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(monitor.servers.values.filter(\.isOnline).count, ids.count)
        return (monitor, sink, agents, defaults)
    }

    @MainActor func testComesBackWithTheReason() async throws {
        let (monitor, sink, agents, defaults) = try await run(["A"], pings: true)
        agents[0].stop()
        try await Task.sleep(for: .seconds(14))
        XCTAssertEqual(monitor.servers["A"]?.status, .unanswered)
        XCTAssertEqual(sink.alerts.map(\.title), ["Pilotlight isn't answering on A"])
        XCTAssertEqual(monitor.servers["A"]?.downtimes.map(\.cause), [.ongoing])

        // Quitting in the middle of it doesn't lose it.
        let again = MonitorService(settings: AppSettings(defaults: defaults), alerter: sink, defaults: defaults)
        XCTAssertEqual(again.servers["A"]?.alertedDown, true)
        XCTAssertNotNil(again.servers["A"]?.lastSeen)

        agents[0].start(port: 58_410, networkKey: "k", bonjourName: nil, agentID: "A")
        monitor.retryAll()
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(monitor.servers["A"]?.downtimes.map(\.cause), [.network], monitor.servers["A"]?.downtimes.last?.detail ?? "")
        XCTAssertEqual(sink.alerts.map(\.kind), [.down, .recovered])
        XCTAssertTrue(sink.alerts.last!.body.hasPrefix("Network problem"), sink.alerts.last!.body)
        monitor.configure(.init(enabled: false, networkKey: "k", useBonjour: false, manualHosts: []))
        agents[0].stop()
    }

    /// Accepts and then says nothing, like a half-dead route.
    private func stall(_ port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, 4)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        XCTAssertEqual(bound, 0, String(cString: strerror(errno)))
        listen(fd, 50)
        return fd
    }

    @MainActor func testEverythingGoneAtOnceIsOneAlert() async throws {
        let (monitor, sink, agents, _) = try await run(["A", "B", "C"], pings: false)
        agents.forEach { $0.stop() }
        let stalls = try (0..<3).map { try stall(UInt16(58_410 + $0)) }
        try await Task.sleep(for: .seconds(20))
        XCTAssertEqual(sink.alerts.count, 1, "\(sink.alerts.map(\.title))")
        XCTAssertTrue(sink.alerts.first?.title.contains("can't reach any machine") == true)
        XCTAssertEqual(monitor.downCount, 3)
        stalls.forEach { close($0) }
        for (i, agent) in agents.enumerated() { agent.start(port: UInt16(58_410 + i), networkKey: "k", bonjourName: nil, agentID: "ABC".map(String.init)[i]) }
        try await Task.sleep(for: .seconds(12))
        XCTAssertEqual(monitor.servers.values.flatMap(\.downtimes).map(\.cause), [.network, .network, .network])
        XCTAssertEqual(sink.alerts.map(\.kind), [.down, .recovered], "\(sink.alerts.map(\.title))")
        monitor.configure(.init(enabled: false, networkKey: "k", useBonjour: false, manualHosts: []))
        agents.forEach { $0.stop() }
    }

    /// One of two machines really gone: that one, by name.
    @MainActor func testOneGone() async throws {
        let (monitor, sink, agents, _) = try await run(["A", "B"], pings: false)
        agents[0].stop()
        let fd = try stall(58_410)
        defer { close(fd) }
        try await Task.sleep(for: .seconds(18))
        XCTAssertEqual(sink.alerts.map(\.title), ["A is down"])
        XCTAssertEqual(monitor.servers["A"]?.status, .down)
        monitor.configure(.init(enabled: false, networkKey: "k", useBonjour: false, manualHosts: []))
        agents.forEach { $0.stop() }
    }

    @MainActor func testStalledConnectionIsRetried() async throws {
        let fd = try stall(58_430)
        defer { close(fd) }
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        let monitor = MonitorService(settings: AppSettings(defaults: defaults), alerter: nil, defaults: defaults)
        monitor.configure(.init(enabled: true, networkKey: "k", useBonjour: false, manualHosts: ["127.0.0.1:58430"]))
        let link = try XCTUnwrap(monitor.links.values.first)
        let began = link.startedAt
        try await Task.sleep(for: .seconds(26))
        XCTAssertGreaterThan(link.startedAt, began.addingTimeInterval(15))
        monitor.configure(.init(enabled: false, networkKey: "k", useBonjour: false, manualHosts: []))
    }
}
