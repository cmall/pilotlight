import CoreImage
import Network
import Network
import XCTest
@testable import Pilotlight

@MainActor
final class ModelTests: XCTestCase {
    private func sample(_ t: TimeInterval, cpu: Double = 0.5, netIn: Double = 100) -> Sample {
        Sample(t: Date(timeIntervalSince1970: t), cpuUser: cpu, cpuSystem: 0.1, memApp: 1_000, memWired: 500,
               memCompressed: 250, swapUsed: 0, pressure: 1, netIn: netIn, netOut: 50, load1: 1,
               diskFree: nil, thermal: 0)
    }

    private func canonical(_ message: WireMessage) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(message)
    }

    func testWireRoundTrip() throws {
        let info = HostInfo(protocolVersion: 1, agentID: "A", name: "mini", model: "Mac16,10", chip: "Apple M4",
                            osVersion: "macOS 15.2", cpuCount: 10, memoryTotal: 16 << 30, diskTotal: nil,
                            bootTime: Date(timeIntervalSince1970: 1_700_000_000), appVersion: "1.0")
        for message in [WireMessage.hello(info), .sample(sample(1)), .history(fine: [sample(1)], coarse: []),
                        .events([HostEvent(date: Date(timeIntervalSince1970: 5), kind: .unexpectedRestart, detail: "x")])] {
            let frame = try WireCodec.frame(message)
            let length = frame.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian
            XCTAssertEqual(Int(length), frame.count - 4)
            let decoded = try WireCodec.decode(frame.dropFirst(4))
            XCTAssertEqual(try canonical(decoded), try canonical(message))
        }
    }

    func testHistoryAggregatesMinutesAndSplitsGaps() {
        var history = SampleHistory()
        // Three minutes of 2-second samples, a 10-minute outage, then one more minute.
        for i in stride(from: 0, to: 180, by: 2) { history.append(sample(60_000 + TimeInterval(i))) }
        for i in stride(from: 780, to: 840, by: 2) { history.append(sample(60_000 + TimeInterval(i))) }
        XCTAssertEqual(history.fine.count, 120)
        XCTAssertEqual(history.coarse.count, 3) // the 4th minute's bucket is still open

        let plot = history.plot(range: 3_600, now: Date(timeIntervalSince1970: 60_840))
        XCTAssertFalse(plot.isEmpty)
        XCTAssertEqual(Set(plot.map(\.segment)).count, 2, "outage should split the chart into two segments")
        XCTAssertEqual(plot.first!.sample.cpuUser, 0.5, accuracy: 0.0001)
    }

    func testEndpointParsing() {
        XCTAssertEqual(EndpointKey.parse("mini.local"), .host("mini.local", port: Transport.defaultPort))
        XCTAssertEqual(EndpointKey.parse(" 10.0.0.2:9000 "), .host("10.0.0.2", port: 9000))
        XCTAssertEqual(EndpointKey.parse("[fe80::1]:9000"), .host("fe80::1", port: 9000))
        XCTAssertEqual(EndpointKey.parse("fe80::1"), .host("fe80::1", port: Transport.defaultPort))
        XCTAssertNil(EndpointKey.parse(""))
        XCTAssertNil(EndpointKey.parse("host:notaport"))
    }

    func testFormatting() {
        XCTAssertEqual(Format.duration(45), "45s")
        XCTAssertEqual(Format.duration(3_900), "1h 5m")
        XCTAssertEqual(Format.duration(2 * 86_400 + 4 * 3_600), "2d 4h")
        XCTAssertEqual(Format.rate(1_500_000), "1.5 MB/s")
    }
}

@MainActor
final class SystemTests: XCTestCase {
    func testSamplerProducesSaneValues() async throws {
        let sampler = SystemSampler()
        try await Task.sleep(for: .milliseconds(600))
        let s = sampler.sample()
        XCTAssert((0...1).contains(s.cpuUser) && (0...1).contains(s.cpuSystem))
        XCTAssertGreaterThan(s.memUsed, 0)
        XCTAssertLessThan(s.memUsed, ProcessInfo.processInfo.physicalMemory * 2)
        XCTAssertGreaterThanOrEqual(s.netIn, 0)
        XCTAssertNotNil(SystemSampler.networkTotals(), "NET_RT_IFLIST2 should be readable in the sandbox")
        XCTAssertLessThan(SystemInfo.bootTime(), Date())
        let info = SystemInfo.hostInfo(agentID: "x", name: "y")
        XCTAssertGreaterThan(info.cpuCount, 0)
        print("Sample:", s, "shutdownReason:", SystemInfo.shutdownReason() ?? "nil", "model:", info.model, info.chip)
    }

    func testRestartClassification() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let boot1 = Date(timeIntervalSince1970: 1_000_000)
        let boot2 = Date(timeIntervalSince1970: 2_000_000)
        let boot3 = Date(timeIntervalSince1970: 3_000_000)

        let first = RestartTracker(directory: dir, currentBoot: boot1, bootID: "1", shutdownWasRecorded: { _, _ in false }, shutdownReason: "wdog")
        XCTAssertTrue(first.events.isEmpty)
        first.heartbeat(now: boot1.addingTimeInterval(500))

        // Same boot, app relaunched: no event.
        XCTAssertTrue(RestartTracker(directory: dir, currentBoot: boot1, bootID: "1", shutdownWasRecorded: { _, _ in false }, shutdownReason: nil).events.isEmpty)

        // New boot without an orderly shutdown: unexpected.
        let second = RestartTracker(directory: dir, currentBoot: boot2, bootID: "2", shutdownWasRecorded: { _, _ in false }, shutdownReason: "panic")
        XCTAssertEqual(second.events.last?.kind, .unexpectedRestart)
        XCTAssertTrue(second.events.last!.detail.contains("panic"))
        second.markPoweringOff()

        // New boot after power-off notification: clean.
        let third = RestartTracker(directory: dir, currentBoot: boot3, bootID: "3", shutdownWasRecorded: { _, _ in false }, shutdownReason: nil)
        XCTAssertEqual(third.events.map(\.kind), [.unexpectedRestart, .cleanRestart])
    }
}

@MainActor
final class TransportTests: XCTestCase {
    /// Starts a real listener on loopback and connects to it, with matching and mismatched keys.
    func testEncryptedHandshake() async throws {
        let info = HostInfo(protocolVersion: 1, agentID: "agent-1", name: "Test Mini", model: "m", chip: "c",
                            osVersion: "o", cpuCount: 1, memoryTotal: 1, diskTotal: nil, bootTime: Date(), appVersion: "1")
        let server = AgentServer { [.hello(info), .history(fine: [], coarse: []), .events([])] }
        let port = UInt16.random(in: 40_000...60_000)
        server.start(port: port, networkKey: "correct horse battery", bonjourName: nil, agentID: "agent-1")
        defer { server.stop() }

        for _ in 0..<50 where server.state != .ready(port: port) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(server.state, .ready(port: port))

        // Right key: we receive hello.
        let good = PeerLink(key: .host("127.0.0.1", port: port))
        var helloName: String?
        good.onMessage = { _, message in if case .hello(let i) = message { helloName = i.name } }
        good.connect(parameters: Transport.parameters(networkKey: "correct horse battery"))
        for _ in 0..<100 where helloName == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(helloName, "Test Mini")
        XCTAssertEqual(good.state, .connected)
        XCTAssertEqual(server.clientCount, 1)

        // Live broadcast reaches the client.
        var gotSample = false
        good.onMessage = { _, message in if case .sample = message { gotSample = true } }
        server.broadcast(.sample(Sample(t: Date(), cpuUser: 0.1, cpuSystem: 0.1, memApp: 1, memWired: 1,
                                        memCompressed: 1, swapUsed: 0, pressure: 1, netIn: 0, netOut: 0,
                                        load1: 0, diskFree: nil, thermal: 0)))
        for _ in 0..<40 where !gotSample { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(gotSample)
        good.close()

        // Wrong key: the TLS handshake fails and nothing is received.
        let bad = PeerLink(key: .host("127.0.0.1", port: port))
        var badReceived = false
        var badDisconnected = false
        bad.onMessage = { _, _ in badReceived = true }
        bad.onDisconnect = { _ in badDisconnected = true }
        bad.connect(parameters: Transport.parameters(networkKey: "wrong key entirely"))
        for _ in 0..<100 where !badDisconnected { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(badDisconnected)
        XCTAssertFalse(badReceived)
        if case .failed(let reason) = bad.state { print("Wrong-key failure reason:", reason) }
    }
}

final class InsightTests: XCTestCase {
    func testProcessSamplerSeesOwnProcesses() throws {
        let sampler = ProcessSampler()
        Thread.sleep(forTimeInterval: 0.5)
        let snapshot = sampler.sample(systemCPU: 0.5, cpuCount: 10)
        print("processes:", snapshot.processCount, "hidden:", snapshot.hiddenCount,
              "hiddenCPU:", snapshot.hiddenCPU, "visibleMem:", snapshot.visibleMemory)
        for g in snapshot.groups.prefix(8) { print("  ", g.name, g.count, String(format: "%.2f", g.cpu), g.memory >> 20, "MB") }
        XCTAssertGreaterThan(snapshot.processCount, 50)
        XCTAssertFalse(snapshot.groups.isEmpty)
        XCTAssertGreaterThan(snapshot.visibleMemory, 0)
    }

    func testGrouping() {
        XCTAssertEqual(ProcessSampler.classify(path: "/Applications/Google Chrome.app/Contents/Frameworks/x.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", fallback: "x").group, "Google Chrome")
        XCTAssertEqual(ProcessSampler.classify(path: "/usr/local/bin/node", fallback: "x").group, "node")
        XCTAssertEqual(ProcessSampler.classify(path: nil, fallback: "launchd").group, "launchd")
    }

    func testHTTPParsing() throws {
        let plain = Data("HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n\r\n{\"a\":1}".utf8)
        XCTAssertEqual((try DockerMonitor.parse(response: plain, json: true) as? [String: Int])?["a"], 1)
        let chunked = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{\"a\"\r\n3\r\n:2}\r\n0\r\n\r\n".utf8)
        XCTAssertEqual((try DockerMonitor.parse(response: chunked, json: true) as? [String: Int])?["a"], 2)
        XCTAssertThrowsError(try DockerMonitor.parse(response: Data("HTTP/1.0 404 Not Found\r\n\r\n".utf8), json: false))
    }

    func testExitCode() {
        func c(_ status: String) -> ContainerInfo {
            ContainerInfo(id: "1", name: "n", image: "i", state: "exited", status: status, created: Date())
        }
        XCTAssertEqual(c("Exited (137) 5 minutes ago").exitCode, 137)
        XCTAssertEqual(c("Exited (0) 2 hours ago").exitCode, 0)
        XCTAssertNil(c("Up 3 days (healthy)").exitCode)
        XCTAssertEqual(c("Up 3 days (healthy)").health, "healthy")
    }
}

@MainActor
final class DockerLiveTests: XCTestCase {
    /// Talks to the real Docker engine when one is running; skipped otherwise.
    func testReadsLocalDocker() throws {
        guard let socket = DockerMonitor.findSocket() else { throw XCTSkip("Docker not running") }
        print("docker socket:", socket, "engine:", DockerMonitor.engineName(socket: socket) ?? "?")
        let monitor = DockerMonitor()
        var last: DockerSnapshot?
        for _ in 0..<2 {
            let done = expectation(description: "poll")
            monitor.poll { last = $0; done.fulfill() }
            wait(for: [done], timeout: 30)
            Thread.sleep(forTimeInterval: 1)
        }
        let snapshot = try XCTUnwrap(last)
        XCTAssertNil(snapshot.problem)
        for c in snapshot.containers { print("  ", c.name, c.state, c.status, c.cpu ?? -1, c.memory ?? 0) }
    }
}

final class PairingTests: XCTestCase {
    @MainActor func testQRCodeReadsBack() throws {
        let link = PairingLink(networkKey: "AAAAA-BBBBB-CCCCC-DDDDD", hosts: ["studio", "basement", "100.64.0.1", "100.64.0.2"])
        let image = try XCTUnwrap(PairPhoneView.qrCode(link.url.absoluteString))
        let big = CIImage(cgImage: image).transformed(by: .init(scaleX: 8, y: 8))
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)
        let text = (detector?.features(in: big).first as? CIQRCodeFeature)?.messageString
        XCTAssertEqual(text.flatMap(URL.init(string:)).flatMap(PairingLink.init(url:)), link)
    }

    /// Widgets rely on everything they need arriving before the bulky history.
    @MainActor func testGreetingEndsWithHistory() async throws {
        let agent = AgentService(restartTracker: RestartTracker(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        agent.recentAlerts = { [AlertRecord(serverName: "x", kind: .test, title: "t", body: "b")] }
        agent.configure(.init(enabled: true, name: "x", port: 52799, networkKey: "test", agentID: "x"))
        try await Task.sleep(for: .seconds(1))
        var kinds: [String] = []
        let client = FramedConnection(connection: .init(host: "127.0.0.1", port: 52799, using: Transport.parameters(networkKey: "test")))
        client.onMessage = { message in
            switch message {
            case .hello: kinds.append("hello")
            case .alerts: kinds.append("alerts")
            case .trend: kinds.append("trend")
            case .history: kinds.append("history")
            default: break
            }
        }
        client.start()
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(kinds, ["hello", "alerts", "trend", "history"])
        client.cancel()
        agent.configure(.init(enabled: false, name: "x", port: 52799, networkKey: "test", agentID: "x"))
    }
}

final class DockerHTTPTests: XCTestCase {
    /// The reader must not wait for a server that keeps the connection open.
    func testKeepAliveServerOverUnixSocket() throws {
        let path = NSTemporaryDirectory() + "pl-\(UInt32.random(in: 0...UInt32.max)).sock"
        defer { unlink(path) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        XCTAssertEqual(withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }, 0)
        listen(fd, 4)
        let replies = ["HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\n[1,2,3]",
                       "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n[1,2\r\n3\r\n,3]\r\n0\r\n\r\n"]
        Thread.detachNewThread {
            for reply in replies {
                let client = accept(fd, nil, nil)
                var buffer = [UInt8](repeating: 0, count: 1024)
                _ = read(client, &buffer, buffer.count)
                _ = Array(reply.utf8).withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
                // Deliberately left open.
            }
        }
        for _ in replies {
            let started = Date()
            XCTAssertEqual(try DockerMonitor.get("/x", socket: path) as? [Int], [1, 2, 3])
            XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        }
    }
}

final class MediaTests: XCTestCase {
    func testPlexSessionParsing() throws {
        let json = """
        {"MediaContainer":{"Metadata":[{"sessionKey":"7","type":"episode","title":"Fishes","grandparentTitle":"The Bear",
         "parentIndex":2,"index":6,"duration":3600000,"viewOffset":900000,
         "User":{"title":"alex"},"Player":{"title":"Living Room","product":"Plex for Apple TV","state":"paused","local":true},
         "Session":{"bandwidth":12000,"location":"lan"},"Media":[{"videoResolution":"1080"}],
         "TranscodeSession":{"videoDecision":"transcode","audioDecision":"copy"}}]}}
        """
        let body = JSON(try JSONSerialization.jsonObject(with: Data(json.utf8)))
        let s = PlexClient.session(body["MediaContainer"]["Metadata"][0])
        XCTAssertEqual(s.title, "The Bear")
        XCTAssertEqual(s.subtitle, "S2 · E6 · Fishes")
        XCTAssertEqual(s.user, "alex")
        XCTAssertEqual(s.decision, "Transcode")
        XCTAssertEqual(s.quality, "1080p")
        XCTAssertEqual(s.progress, 0.25, accuracy: 0.001)
        XCTAssertEqual(s.bandwidth, 1_500_000)
        XCTAssertEqual(s.state, "paused")
    }

    func testArtworkKeys() throws {
        let json = #"{"type":"episode","title":"x","thumb":"/library/metadata/3/thumb/1","art":"/library/metadata/1/art/1","grandparentThumb":"/library/metadata/1/thumb/9"}"#
        let session = PlexClient.session(JSON(try JSONSerialization.jsonObject(with: Data(json.utf8))))
        XCTAssertEqual(session.poster, "/library/metadata/1/thumb/9")
        XCTAssertEqual(session.still, "wide:/library/metadata/3/thumb/1")

        let plex = ServiceEndpoint(kind: .plex, url: URL(string: "http://127.0.0.1:32400")!, apiKey: "secret", source: "test")
        let sonarr = ServiceEndpoint(kind: .sonarr, url: URL(string: "http://127.0.0.1:8989")!, apiKey: "secret", source: "test")
        let request = try XCTUnwrap(ArtworkCollector.requests(for: session.still!, endpoints: [sonarr, plex]).first)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:32400/library/metadata/3/thumb/1")
        XCTAssertEqual(ArtworkCollector.requests(for: "sonarr/12", endpoints: [sonarr, plex]).first?.url?.path(), "/api/v3/mediacover/12/poster-500.jpg")
        for bad in ["http://evil/x", "@evil/x", "sonarr/../x", "plex"] {
            XCTAssertTrue(ArtworkCollector.requests(for: bad, endpoints: [sonarr, plex]).isEmpty, bad)
        }
        XCTAssertNil(ArtworkCollector.shrink(Data("<html>".utf8), longestSide: 450))
    }

    /// What an older version sent still decodes, without posters.
    func testOldMediaSnapshotDecodes() throws {
        let old = #"{"id":"1","user":"a","title":"t","viewedAt":0}"#
        XCTAssertNil(try JSONDecoder().decode(PlayHistoryItem.self, from: Data(old.utf8)).poster)
    }

    func testArrQueueAndMerge() throws {
        let json = """
        {"id":42,"title":"The.Bear.S02E06.1080p","status":"downloading","trackedDownloadStatus":"ok",
         "trackedDownloadState":"downloading","size":1000,"sizeleft":250,"timeleft":"1.02:03:04",
         "downloadId":"ABCDEF","downloadClient":"Transmission",
         "series":{"title":"The Bear"},"episode":{"seasonNumber":2,"episodeNumber":6,"title":"Fishes"}}
        """
        let entry = ArrClient.entry(from: JSON(try JSONSerialization.jsonObject(with: Data(json.utf8))), kind: .sonarr)
        XCTAssertEqual(entry.item.title, "The Bear · S02E06 · Fishes")
        XCTAssertEqual(entry.item.progress, 0.75, accuracy: 0.001)
        XCTAssertEqual(entry.item.eta, 86_400 + 7_384)
        XCTAssertEqual(entry.downloadID, "abcdef")

        let torrent = DownloadItem(id: "transmission-1", title: "The.Bear.S02E06.1080p", client: .transmission,
                                   state: .downloading, progress: 0.75, size: 1000, remaining: 250, rate: 5000)
        let other = ArrClient.QueueEntry(item: DownloadItem(id: "radarr-1", title: "Dune (2021)", client: .radarr,
                                                            requestedBy: .radarr, state: .importing, progress: 1,
                                                            size: 1, remaining: 0, rate: 0),
                                         downloadID: "zzz", clientName: "SABnzbd")
        let merged = MediaCollector.merge(clientItems: [torrent], arr: [entry, other],
                                          torrents: ["abcdef": "transmission-1"], nzbs: [:])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].title, "The Bear · S02E06 · Fishes")
        XCTAssertEqual(merged[0].requestedBy, .sonarr)
        XCTAssertEqual(merged[0].rate, 5000)
        XCTAssertEqual(merged[1].message, "via SABnzbd")
    }

    func testConfigParsing() {
        XCTAssertEqual(ServiceDiscovery.element("ApiKey", in: "<Config><ApiKey>abc123</ApiKey><UrlBase></UrlBase></Config>"), "abc123")
        XCTAssertNil(ServiceDiscovery.element("UrlBase", in: "<Config><UrlBase></UrlBase></Config>"))
        XCTAssertEqual(ServiceDiscovery.attribute("PlexOnlineToken", in: #"<Preferences X="1" PlexOnlineToken="tok" />"#), "tok")
        XCTAssertEqual(ServiceDiscovery.confValue("ControlPassword", in: "ControlUsername=me\nControlPassword=secret\n"), "secret")
    }

    func testNetworkQualityParsing() {
        let data = Data(#"{"dl_throughput":512000000,"ul_throughput":40000000,"base_rtt":12.5,"responsiveness":1800,"interface_name":"en0"}"#.utf8)
        let r = InternetMonitor.parseNetworkQuality(data, at: Date())
        XCTAssertEqual(r?.download, 512_000_000)
        XCTAssertEqual(r?.upload, 40_000_000)
        XCTAssertEqual(r?.interface, "en0")
        XCTAssertNil(InternetMonitor.parseNetworkQuality(Data("nope".utf8), at: Date()))
    }

    func testUptime() {
        let now = Date()
        let outages = [InternetOutage(start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-3600 + 864))]
        XCTAssertEqual(InternetSummary.uptime(outages, window: 86_400, now: now), "99.00%")
        XCTAssertEqual(InternetSummary.uptime([], window: 86_400, now: now), "100%")
    }

    func testProbeReachesInternet() async {
        let ms = await InternetMonitor.probe()
        print("internet probe:", ms ?? -1)
        XCTAssertNotNil(ms)
    }

    /// Live: PL_TRANSMISSION=host, a Transmission without a password.
    func testLiveTransmission() async throws {
        let host = ProcessInfo.processInfo.environment["PL_TRANSMISSION"] ?? ""
        try XCTSkipIf(host.isEmpty, "Set PL_TRANSMISSION")
        let endpoint = ServiceEndpoint(kind: .transmission, url: URL(string: "http://\(host):9091")!, source: "test")
        do { _ = try await MediaHTTP.session.data(from: endpoint.url) } catch { throw XCTSkip("Not reachable: \(error.localizedDescription)") }
        let result = try await TransmissionClient().fetch(endpoint)
        print("transmission", result.version ?? "?", "down", result.stats.downloadRate, "seeding", result.stats.seeding)
        for item in result.items.prefix(5) { print("  ", item.state, Int(item.progress * 100), item.title) }
    }
}

extension MediaTests {
    /// Live: discovery finds that Transmission when pointed at it.
    func testLiveDiscoveryWithOverride() async throws {
        let host = ProcessInfo.processInfo.environment["PL_TRANSMISSION"] ?? ""
        try XCTSkipIf(host.isEmpty, "Set PL_TRANSMISSION")
        let overrides: [ServiceKind: ServiceOverride] = [.transmission: ServiceOverride(url: "http://\(host):9091")]
        let found = await ServiceDiscovery.discover(overrides: overrides, secrets: [:])
        guard let t = found.first(where: { $0.kind == .transmission }) else { throw XCTSkip("Not reachable") }
        XCTAssertEqual(t.url.host, host)
    }
}

/// Against a running Linux agent: PL_LINUX=host:port,host:port (key "test-key").
final class LinuxAgentLiveTests: XCTestCase {
    @MainActor func testSpeaksTheProtocol() async throws {
        let hosts = ProcessInfo.processInfo.environment["PL_LINUX"] ?? ""
        try XCTSkipIf(hosts.isEmpty, "Set PL_LINUX")
        for host in hosts.split(separator: ",").compactMap({ EndpointKey.parse(String($0)) }) {
            var info: HostInfo?, samples = 0, seen = Set<String>(), summary: [String] = []
            let client = FramedConnection(connection: .init(to: host.endpoint, using: Transport.parameters(networkKey: "test-key")))
            client.onClose = { if let error = $0 { summary.append("closed: \(error)") } }
            client.onMessage = { message in
                switch message {
                case .hello(let i): info = i
                case .sample(let s):
                    samples += 1
                    if samples == 3 { summary.append("cpu \(s.cpuTotal) mem \(s.memUsed) in \(s.netIn) disk \(s.diskFree ?? 0) load \(s.load1)") }
                case .processes(let p): if seen.insert("processes").inserted { summary.append("top \(p.groups.prefix(4).map(\.name)) of \(p.processCount)") }
                case .docker(let d): if seen.insert("docker").inserted { summary.append("docker \(d.engine ?? "-") \(d.problem ?? "-") \(d.containers.map(\.name))") }
                case .tailscale(let t): if seen.insert("tailscale").inserted { summary.append("tailscale \(t.state)") }
                case .events(let e): seen.insert("events"); summary.append("events \(e.map(\.kind))")
                case .trend: seen.insert("trend")
                case .history(let fine, _): seen.insert("history"); summary.append("history \(fine.count)")
                default: break
                }
            }
            client.start()
            try await Task.sleep(for: .seconds(14))
            client.cancel()
            print("LINUX \(host): \(info.map { "\($0)" } ?? "no hello")\n  " + summary.joined(separator: "\n  "))
            XCTAssertEqual(info?.isLinux, true)
            XCTAssertGreaterThan(samples, 4)
            XCTAssertTrue(seen.isSuperset(of: ["processes", "docker", "tailscale", "events", "trend", "history"]))

            var refused = false
            let wrong = FramedConnection(connection: .init(to: host.endpoint, using: Transport.parameters(networkKey: "wrong")))
            wrong.onMessage = { _ in XCTFail("A wrong key got data") }
            wrong.onClose = { _ in refused = true }
            wrong.start()
            try await Task.sleep(for: .seconds(3))
            XCTAssertTrue(refused)
        }
    }
}

final class AwayTests: XCTestCase {
    private func info(_ model: String, portable: Bool? = nil) -> HostInfo {
        HostInfo(protocolVersion: 1, agentID: "A", name: "x", model: model, chip: "", osVersion: "", cpuCount: 1, memoryTotal: 1,
                 bootTime: .now, appVersion: "1", portable: portable)
    }

    @MainActor func testLaptopsAreAwayAndServersAreDown() {
        XCTAssertTrue(info("Mac16,7").isPortable, "recognised from the model, as sent by 1.2")
        XCTAssertFalse(info("Mac16,10").isPortable)
        XCTAssertEqual(info("Raspberry Pi 4 Model B Rev 1.5").hardwareName, "Raspberry Pi 4 Model B")
        XCTAssertTrue(info("LENOVO", portable: true).isPortable)

        let laptop = Server(id: "a", name: "a")
        laptop.info = info("Mac16,7")
        XCTAssertFalse(laptop.watchesOffline)
        laptop.isAway = true
        XCTAssertEqual(laptop.status, .away)
        laptop.alertsWhenOffline = true
        XCTAssertTrue(laptop.watchesOffline)
        let mini = Server(id: "b", name: "b")
        mini.info = info("Mac16,10")
        XCTAssertTrue(mini.watchesOffline)
    }

    /// The whole path: a laptop disconnects, time passes, nobody is alerted; a server does, and somebody is.
    @MainActor func testClosingALaptopDoesNotAlert() async throws {
        final class Sink: AlertSink {
            nonisolated deinit {}
            var alerts: [AlertRecord] = []
            func deliver(_ alert: AlertRecord) { alerts.append(alert) }
        }
        for (portable, port) in [(true, UInt16(52801)), (false, 52802)] {
            let defaults = UserDefaults(suiteName: "test-\(UUID())")!
            let settings = AppSettings(defaults: defaults)
            settings.alertDelay = 10
            let sink = Sink()
            let monitor = MonitorService(settings: settings, alerter: sink, defaults: defaults)
            let server = AgentServer { [.hello(self.info("Mac16,10", portable: portable)), .events([])] }
            server.start(port: port, networkKey: "k", bonjourName: nil, agentID: "A")
            monitor.configure(.init(enabled: true, networkKey: "k", useBonjour: false, manualHosts: ["127.0.0.1:\(port)"]))
            try await Task.sleep(for: .seconds(4))
            XCTAssertEqual(monitor.servers["A"]?.isOnline, true)
            server.broadcast(.asleep)
            try await Task.sleep(for: .seconds(1))
            server.stop()
            try await Task.sleep(for: .seconds(13))
            XCTAssertEqual(monitor.servers["A"]?.status, portable ? .away : .unanswered, "this Mac answers a ping")
            XCTAssertEqual(sink.alerts.map(\.kind), portable ? [] : [.down])
            monitor.configure(.init(enabled: false, networkKey: "k", useBonjour: false, manualHosts: []))
        }
    }

    func testTailscaleStatus() throws {
        let json = #"{"Version":"1.106.4-t88","BackendState":"Running","TailscaleIPs":["100.64.0.9","fd7a::1"],"Health":["x"],"Self":{"DNSName":"mini.tail.ts.net.","Online":true,"KeyExpiry":"2027-03-01T10:00:00Z"}}"#
        let status = try XCTUnwrap(TailscaleStatus.parse(Data(json.utf8)))
        XCTAssertEqual(status.state, .connected)
        XCTAssertEqual(status.address, "100.64.0.9")
        XCTAssertEqual(status.dnsName, "mini.tail.ts.net")
        XCTAssertEqual(status.version, "1.106.4")
        XCTAssertNotNil(status.keyExpiry)
        XCTAssertEqual(TailscaleStatus.parse(Data(#"{"BackendState":"Stopped","Health":["Tailscale is stopped."]}"#.utf8)),
                       TailscaleStatus(state: .stopped))
        XCTAssertEqual(TailscaleStatus.parse(Data(#"{"BackendState":"NeedsLogin"}"#.utf8))?.state, .needsLogin)
    }

    func testTailscaleKeeperIsPatient() {
        var keeper = TailscaleKeeper()
        let t = Date()
        XCTAssertFalse(keeper.shouldRestart(.stopped, now: t))
        XCTAssertTrue(keeper.shouldRestart(.stopped, now: t + 60))
        XCTAssertFalse(keeper.shouldRestart(.stopped, now: t + 120), "one attempt per five minutes")
        XCTAssertTrue(keeper.shouldRestart(.stopped, now: t + 420))
        XCTAssertFalse(keeper.shouldRestart(.connected, now: t + 800))
        XCTAssertFalse(keeper.shouldRestart(.stopped, now: t + 860), "starts counting again")
        for state in [TailscaleStatus.State.needsLogin, .offline, .notInstalled] { XCTAssertFalse(keeper.shouldRestart(state, now: t + 5_000)) }
        let old = #"{"BackendState":"Running","Self":{"Online":true},"ClientVersion":{"LatestVersion":"1.108.0"}}"#
        XCTAssertEqual(TailscaleStatus.parse(Data(old.utf8))?.update, "1.108.0")
    }

    @MainActor func testMacPictures() throws {
        let png = try XCTUnwrap(MacPictures.image(model: "Mac16,10").flatMap { MacPictures.png($0) })
        XCTAssertGreaterThan(png.count, 5_000)
        XCTAssertNil(MacPictures.image(model: "Raspberry Pi 5"))
    }
}

final class ArrangementTests: XCTestCase {
    @MainActor private func monitor() -> MonitorService {
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        func known(_ name: String, _ model: String, platform: String? = nil, boot: TimeInterval) -> KnownServer {
            KnownServer(id: name, name: name, endpoints: [], muted: false,
                        info: HostInfo(protocolVersion: 1, agentID: name, name: name, model: model, chip: "", osVersion: "", cpuCount: 1,
                                       memoryTotal: 100, bootTime: Date(timeIntervalSince1970: boot), appVersion: "1", platform: platform))
        }
        let list = [known("studio", "Mac16,10", boot: 1), known("pi", "Raspberry Pi 4", platform: "linux", boot: 2),
                    known("laptop", "Mac16,7", boot: 3), known("basement", "Mac16,10", boot: 4)]
        defaults.set(try? JSONEncoder().encode(list), forKey: "knownServers")
        return MonitorService(settings: AppSettings(defaults: defaults), alerter: nil, defaults: defaults)
    }

    @MainActor func testSorting() {
        let m = monitor()
        XCTAssertEqual(m.sorted(by: .name).map(\.name), ["basement", "laptop", "pi", "studio"])
        for server in m.servers.values { server.isOnline = server.name != "laptop" }
        XCTAssertEqual(m.sorted(by: .uptime).map(\.name), ["studio", "pi", "basement", "laptop"], "offline last")
        m.servers["studio"]?.isOnline = false
        m.servers["studio"]?.alertedDown = true
        m.servers["laptop"]?.isAway = true
        XCTAssertEqual(m.sorted(by: .status).map(\.name), ["studio", "basement", "pi", "laptop"])
        m.setOrder(["pi", "studio"])
        XCTAssertEqual(m.sorted(by: .manual).map(\.name), ["pi", "studio", "basement", "laptop"], "new machines go last")
    }

    @MainActor func testGrouping() {
        let m = monitor()
        XCTAssertEqual(m.sections(sort: .name, grouping: .kind).map(\.title), ["Mac Desktops", "Mac Laptops", "Raspberry Pis"])
        XCTAssertEqual(m.sections(sort: .name, grouping: .none).map(\.servers.count), [4])
        m.setGroup(" In-laws ", for: m.servers["pi"]!)
        m.setGroup("Home", for: m.servers["studio"]!)
        let sections = m.sections(sort: .name, grouping: .custom)
        XCTAssertEqual(sections.map(\.title), ["Home", "In-laws", "Not in a Group"])
        XCTAssertEqual(sections[2].servers.map(\.name), ["basement", "laptop"])
        m.setGroup(nil, for: m.servers["pi"]!)
        XCTAssertEqual(m.arrangement.groupNames, ["Home"], "an empty group is gone")
    }

    func testMachineKinds() {
        func info(_ model: String, chip: String = "Intel Core i5", form: String? = nil, platform: String? = "linux") -> HostInfo {
            HostInfo(protocolVersion: 1, agentID: "a", name: "a", model: model, chip: chip, osVersion: "", cpuCount: 4, memoryTotal: 1,
                     bootTime: .now, appVersion: "1", platform: platform, form: form)
        }
        XCTAssertEqual(info("Raspberry Pi 5 Model B Rev 1.0").kind, .raspberryPi(.standard))
        XCTAssertEqual(info("Raspberry Pi Zero 2 W Rev 1.0").kind, .raspberryPi(.zero))
        XCTAssertEqual(info("Raspberry Pi 400 Rev 1.0").kind, .raspberryPi(.keyboard))
        XCTAssertEqual(info("Raspberry Pi 5 Model B Rev 1.0", chip: "aarch64").hardwareName, "Raspberry Pi 5 Model B")
        XCTAssertEqual(info("Raspberry Pi 5 Model B Rev 1.0", chip: "aarch64").modelDetail, "", "it's in the line above")
        let mini = info("Micro Computer(HK) Tech Limited NAB6")
        XCTAssertEqual(mini.kind, .mini, "even from an old agent")
        XCTAssertEqual(mini.modelDetail, "Minisforum NAB6 · Mini PC")
        XCTAssertEqual(info("Dell Inc. PowerEdge R740", form: "server").modelDetail, "Dell PowerEdge R740 · Server")
        XCTAssertEqual(info("QEMU Standard PC (Q35 + ICH9, 2009)").kind, .virtual)
        XCTAssertEqual(info("Microsoft Corporation Virtual Machine", form: "desktop", platform: "windows").kind, .virtual)
        XCTAssertEqual(info("Microsoft Corporation Virtual Machine", platform: "windows").modelDetail, "Microsoft Virtual Machine")
        XCTAssertEqual(info("Microsoft Corporation Surface Pro 9", form: "tablet", platform: "windows").kind, .tablet)
        XCTAssertEqual(info("Valve Jupiter", form: "laptop").kind, .handheld)
        XCTAssertEqual(info("Mac16,10", platform: nil).kind, .mac)
        XCTAssertEqual(info("Something new", form: "submarine").kind, .server, "types added later are fine")
    }

    @MainActor func testWindowsPCs() {
        let m = monitor()
        m.servers["studio"]?.info?.platform = "windows"
        m.servers["studio"]?.info?.model = "Dell XPS 8960"
        XCTAssertEqual(m.sections(sort: .name, grouping: .kind).map(\.title), ["Mac Desktops", "Mac Laptops", "Raspberry Pis", "Windows PCs"])
        XCTAssertEqual(m.servers["studio"]?.info?.kind, .desktop)
        m.servers["studio"]?.info?.portable = true
        XCTAssertEqual(m.servers["studio"]?.info?.kind, .laptop)
    }

    @MainActor func testDraggingMachinesAndGroups() {
        let m = monitor()
        m.setGroup("Away", for: m.servers["pi"]!)
        m.setGroup("Home", for: m.servers["studio"]!)
        func sections() -> [ServerSection] { m.sections(sort: .manual, grouping: .custom) }
        func names() -> [[String]] { sections().map { $0.servers.map(\.id) } }
        XCTAssertEqual(names(), [["pi"], ["studio"], ["basement", "laptop"]])

        // Onto a machine in another group: joins it, in that place.
        XCTAssertTrue(m.move(m.servers["laptop"]!, onto: m.servers["studio"], in: sections()[1], of: sections(), grouping: .custom))
        XCTAssertEqual(names(), [["pi"], ["laptop", "studio"], ["basement"]])
        // Within a group, down then up.
        XCTAssertTrue(m.move(m.servers["laptop"]!, onto: m.servers["studio"], in: sections()[1], of: sections(), grouping: .custom))
        XCTAssertEqual(names()[1], ["studio", "laptop"])
        XCTAssertTrue(m.move(m.servers["laptop"]!, onto: m.servers["studio"], in: sections()[1], of: sections(), grouping: .custom))
        XCTAssertEqual(names()[1], ["laptop", "studio"])
        // Onto the leftovers: leaves its group.
        XCTAssertTrue(m.move(m.servers["studio"]!, onto: nil, in: sections()[2], of: sections(), grouping: .custom))
        XCTAssertNil(m.arrangement.groups["studio"])
        XCTAssertFalse(m.move(m.servers["pi"]!, onto: nil, in: sections()[0], of: sections(), grouping: .custom), "already there")

        XCTAssertTrue(m.moveGroup("Home", onto: "Away", among: sections()))
        XCTAssertEqual(sections().map(\.title), ["Home", "Away", "Not in a Group"])
        XCTAssertEqual(m.arrangement.groupNames, ["Home", "Away"])
        XCTAssertFalse(m.moveGroup("Home", onto: "Not in a Group", among: sections()), "the leftovers stay last")

        // A machine can't change what type it is.
        let kinds = m.sections(sort: .manual, grouping: .kind)
        XCTAssertFalse(m.move(m.servers["pi"]!, onto: m.servers["studio"], in: kinds[0], of: kinds, grouping: .kind))
        XCTAssertTrue(m.moveGroup("Raspberry Pis", onto: "Mac Desktops", among: kinds))
        XCTAssertEqual(m.sections(sort: .manual, grouping: .kind).map(\.title), ["Raspberry Pis", "Mac Desktops", "Mac Laptops"])
        XCTAssertEqual(sections().map(\.title), ["Home", "Away", "Not in a Group"], "each way of grouping keeps its order")
    }

    @MainActor func testCollapsedGroups() {
        var c = CollapsedGroups()
        c.set("Home", .custom, true)
        c.set("Linux", .kind, true)
        let saved = CollapsedGroups(rawValue: c.rawValue)!
        XCTAssertEqual(saved, c)
        XCTAssertTrue(saved.contains("Home", .custom))
        XCTAssertFalse(saved.contains("Home", .kind))
        XCTAssertFalse(saved.contains(nil, .none))
        c.set("Home", .custom, false)
        c.set("Linux", .kind, false)
        XCTAssertEqual(CollapsedGroups(rawValue: c.rawValue), CollapsedGroups())
    }

    @MainActor func testGroupSummary() {
        let m = monitor()
        let all = m.sorted(by: .name)
        for server in all { server.isOnline = true }
        XCTAssertEqual(GroupSummary(all).headline, "All 4 up")
        XCTAssertNil(GroupSummary(all).cpu, "nothing measured yet")
        func sample(_ cpu: Double, _ memory: UInt64) -> Sample {
            Sample(t: Date(), cpuUser: cpu, cpuSystem: 0, memApp: memory, memWired: 0, memCompressed: 0, swapUsed: 0, pressure: 1,
                   netIn: 10, netOut: 5, load1: 0, diskFree: 0, thermal: 0)
        }
        m.servers["pi"]?.latest = sample(0.2, 20)
        m.servers["studio"]?.latest = sample(0.6, 60)
        let summary = GroupSummary(all)
        XCTAssertEqual(summary.cpu ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(summary.memory ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(summary.network, 30)
        m.servers["laptop"]?.isOnline = false
        XCTAssertEqual(GroupSummary(all).headline, "3 of 4 up")
        m.servers["studio"]?.isOnline = false
        m.servers["studio"]?.alertedDown = true
        XCTAssertEqual(GroupSummary(all).headline, "studio is down")
        XCTAssertEqual(GroupSummary(all).short, "1 down")
    }

    @MainActor func testRenaming() throws {
        let m = monitor()
        let pi = m.servers["pi"]!
        m.rename(pi, to: "  Attic Pi ")
        XCTAssertEqual(pi.name, "Attic Pi")
        XCTAssertTrue(pi.isRenamed)
        XCTAssertEqual(pi.record.name, "Attic Pi", "widgets and alerts use it too")
        XCTAssertEqual(m.sorted(by: .name).first?.id, "pi")
        m.adopt(Arrangement(updated: m.arrangement.updated.addingTimeInterval(5), names: ["studio": "Movies"]))
        XCTAssertEqual(m.servers["studio"]?.name, "Movies")
        XCTAssertEqual(pi.name, "pi")
        m.rename(m.servers["studio"]!, to: " ")
        XCTAssertEqual(m.servers["studio"]?.name, "studio", "empty goes back to its own name")
        // 1.5 sent no names.
        let old = #"{"updated":1,"groups":{"a":"Home"},"order":[]}"#
        XCTAssertNil(try JSONDecoder().decode(Arrangement.self, from: Data(old.utf8)).names)
    }

    @MainActor func testLatestEditWins() throws {
        let m = monitor()
        m.setGroup("Home", for: m.servers["pi"]!)
        let mine = m.arrangement
        m.adopt(Arrangement(updated: mine.updated.addingTimeInterval(-5), groups: ["pi": "Old"]))
        XCTAssertEqual(m.arrangement, mine)
        let newer = Arrangement(updated: mine.updated.addingTimeInterval(5), groups: ["pi": "Garden"])
        guard case .arrangement(let received) = try WireCodec.decode(WireCodec.encode(.arrangement(newer))) else { return XCTFail() }
        m.adopt(received)
        XCTAssertEqual(m.arrangement.groups["pi"], "Garden")
        m.setGroup("Shed", for: m.servers["pi"]!)
        XCTAssertGreaterThan(m.arrangement.updated, newer.updated, "a later edit wins even against a fast clock")
        m.adopt(Arrangement(updated: Date().addingTimeInterval(1e7), groups: [:]))
        XCTAssertEqual(m.arrangement.groups["pi"], "Shed", "a wildly wrong clock doesn't take over for good")
    }
}
