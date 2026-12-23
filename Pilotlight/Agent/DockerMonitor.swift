import Darwin
import Foundation

/// Reads containers and their live CPU/memory/network use from the local Docker
/// Engine API (Docker Desktop, OrbStack, Colima or Rancher Desktop).
///
/// The engine is only reachable through a Unix socket in the user's home folder,
/// which the App Sandbox blocks, so the App Store edition reports Docker as
/// unavailable.
nonisolated final class DockerMonitor: @unchecked Sendable {
    private struct Previous {
        var cpuNanos: UInt64
        var rx: UInt64
        var tx: UInt64
        var at: Date
    }

    private let queue = DispatchQueue(label: "Pilotlight.docker", qos: .utility)
    // Only touched on `queue`.
    private var previous: [String: Previous] = [:]
    private var socketPath: String?
    private var engine: String?
    private var busy = false

    /// Polls in the background and calls back on the main queue. Overlapping
    /// polls (a slow engine) are skipped.
    func poll(_ completion: @escaping @MainActor @Sendable (DockerSnapshot) -> Void) {
        queue.async {
            guard !self.busy else { return }
            self.busy = true
            let snapshot = self.readSnapshot()
            self.busy = false
            DispatchQueue.main.async { completion(snapshot) }
        }
    }

    private func readSnapshot() -> DockerSnapshot {
        let now = Date()
        #if APPSTORE
        return DockerSnapshot(t: now, engine: nil,
                              problem: "Docker monitoring isn't available in the App Store edition.",
                              containers: [])
        #else
        if socketPath == nil || engine == nil {
            socketPath = Self.findSocket()
            guard let path = socketPath else {
                return DockerSnapshot(t: now, engine: nil, problem: Self.socketProblem() ?? "Docker isn't installed or isn't running.", containers: [])
            }
            engine = Self.engineName(socket: path)
        }
        guard let path = socketPath, let list = try? Self.get("/containers/json?all=1", socket: path) as? [[String: Any]] else {
            socketPath = nil
            engine = nil
            previous = [:]
            return DockerSnapshot(t: now, engine: nil, problem: "Docker isn't running.", containers: [])
        }

        var containers: [ContainerInfo] = []
        var seen = Set<String>()
        for item in list {
            guard let id = item["Id"] as? String else { continue }
            let names = (item["Names"] as? [String]) ?? []
            var container = ContainerInfo(
                id: String(id.prefix(12)),
                name: names.first.map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 } ?? String(id.prefix(12)),
                image: item["Image"] as? String ?? "",
                state: item["State"] as? String ?? "unknown",
                status: item["Status"] as? String ?? "",
                created: Date(timeIntervalSince1970: (item["Created"] as? Double) ?? 0))
            if container.isRunning,
               let stats = try? Self.get("/containers/\(id)/stats?stream=false&one-shot=true", socket: path) as? [String: Any] {
                seen.insert(id)
                apply(stats: stats, id: id, at: now, to: &container)
            }
            containers.append(container)
        }
        previous = previous.filter { seen.contains($0.key) }
        containers.sort { ($0.isRunning ? 0 : 1, $0.name.lowercased()) < ($1.isRunning ? 0 : 1, $1.name.lowercased()) }
        return DockerSnapshot(t: now, engine: engine, problem: nil, containers: containers)
        #endif
    }

    private func apply(stats: [String: Any], id: String, at now: Date, to container: inout ContainerInfo) {
        let cpuStats = stats["cpu_stats"] as? [String: Any]
        let cpuNanos = ((cpuStats?["cpu_usage"] as? [String: Any])?["total_usage"] as? NSNumber)?.uint64Value ?? 0

        if let memory = stats["memory_stats"] as? [String: Any], let usage = (memory["usage"] as? NSNumber)?.uint64Value {
            let detail = memory["stats"] as? [String: Any]
            // Matches `docker stats`: page cache that can be dropped isn't counted.
            let inactive = ((detail?["inactive_file"] ?? detail?["total_inactive_file"]) as? NSNumber)?.uint64Value ?? 0
            container.memory = usage > inactive ? usage - inactive : usage
            container.memoryLimit = (memory["limit"] as? NSNumber)?.uint64Value
        }

        var rx: UInt64 = 0, tx: UInt64 = 0
        for case let net as [String: Any] in ((stats["networks"] as? [String: Any]) ?? [:]).values {
            rx &+= (net["rx_bytes"] as? NSNumber)?.uint64Value ?? 0
            tx &+= (net["tx_bytes"] as? NSNumber)?.uint64Value ?? 0
        }

        if let p = previous[id] {
            let dt = now.timeIntervalSince(p.at)
            if dt > 0.5 {
                container.cpu = cpuNanos >= p.cpuNanos ? Double(cpuNanos - p.cpuNanos) / (dt * 1e9) : 0
                container.netIn = rx >= p.rx ? Double(rx - p.rx) / dt : 0
                container.netOut = tx >= p.tx ? Double(tx - p.tx) / dt : 0
            }
        }
        previous[id] = Previous(cpuNanos: cpuNanos, rx: rx, tx: tx, at: now)
    }

    // MARK: Engine discovery

    static func findSocket() -> String? {
        socketCandidates().first { (try? get("/_ping", socket: $0, json: false)) != nil }
    }

    /// When a socket is there but doesn't answer, says which one and why.
    static func socketProblem() -> String? {
        for path in socketCandidates() where FileManager.default.fileExists(atPath: path) {
            do { _ = try get("/_ping", socket: path, json: false) } catch {
                let reason = switch error {
                case HTTPError.connect(let code): String(cString: strerror(code))
                case HTTPError.io(let code): "no answer (\(String(cString: strerror(code))))"
                case HTTPError.status(let code): "HTTP \(code)"
                default: "unexpected answer"
                }
                return "Docker is installed but didn't answer at \(path): \(reason)."
            }
        }
        return nil
    }

    private static func socketCandidates() -> [String] {
        let home = realHome()
        var candidates = [
            "\(home)/.docker/run/docker.sock",      // Docker Desktop
            "\(home)/.orbstack/run/docker.sock",    // OrbStack
            "\(home)/.colima/default/docker.sock",  // Colima
            "\(home)/.colima/docker.sock",
            "\(home)/.rd/docker.sock",              // Rancher Desktop
            "/var/run/docker.sock",
        ]
        if let host = ProcessInfo.processInfo.environment["DOCKER_HOST"], host.hasPrefix("unix://") {
            candidates.insert(String(host.dropFirst(7)), at: 0)
        }
        return candidates
    }

    static func engineName(socket: String) -> String? {
        guard let version = try? get("/version", socket: socket) as? [String: Any] else { return nil }
        let platform = (version["Platform"] as? [String: Any])?["Name"] as? String
        let engine = (version["Version"] as? String).map { "Engine \($0)" }
        return [platform, engine].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func realHome() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    // MARK: HTTP over a Unix socket

    enum HTTPError: Error {
        case connect(Int32)
        case io(Int32)
        case status(Int)
        case malformed
    }

    static func get(_ path: String, socket socketPath: String, json: Bool = true, timeout: Int = 5) throws -> Any {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HTTPError.connect(errno) }
        defer { close(fd) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw HTTPError.connect(ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw HTTPError.connect(errno) }

        // 1.1, because proxies in front of the engine (OrbStack) may not speak 1.0.
        let request = Array("GET \(path) HTTP/1.1\r\nHost: docker\r\nConnection: close\r\nUser-Agent: Pilotlight\r\n\r\n".utf8)
        let written = request.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == request.count else { throw HTTPError.io(errno) }

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                response.append(buffer, count: n)
                // Don't depend on the other end hanging up.
                if isComplete(response) { break }
            } else if n == 0 { break } else if errno == EINTR { continue } else { throw HTTPError.io(errno) }
            if response.count > 32 * 1024 * 1024 { throw HTTPError.malformed }
        }
        return try parse(response: response, json: json)
    }

    /// Whether a response with a known end has arrived in full.
    static func isComplete(_ response: Data) -> Bool {
        guard let split = response.firstRange(of: Data("\r\n\r\n".utf8)),
              let head = String(data: response[..<split.lowerBound], encoding: .utf8)?.lowercased() else { return false }
        if head.contains("transfer-encoding: chunked") { return response.suffix(5) == Data("0\r\n\r\n".utf8) }
        for line in head.components(separatedBy: "\r\n") where line.hasPrefix("content-length:") {
            guard let length = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) else { return false }
            return response.count - split.upperBound >= length
        }
        return false
    }

    static func parse(response: Data, json: Bool) throws -> Any {
        guard let split = response.firstRange(of: Data("\r\n\r\n".utf8)),
              let head = String(data: response[..<split.lowerBound], encoding: .utf8) else { throw HTTPError.malformed }
        let statusLine = head.split(separator: "\r\n").first ?? ""
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let code = Int(parts[1]) else { throw HTTPError.malformed }
        guard (200..<300).contains(code) else { throw HTTPError.status(code) }
        var body = Data(response[split.upperBound...])
        if head.lowercased().contains("transfer-encoding: chunked") { body = try dechunk(body) }
        return json ? try JSONSerialization.jsonObject(with: body) : body
    }

    static func dechunk(_ data: Data) throws -> Data {
        var out = Data()
        var index = data.startIndex
        while index < data.endIndex {
            guard let lineEnd = data[index...].firstRange(of: Data("\r\n".utf8)),
                  let sizeText = String(data: data[index..<lineEnd.lowerBound], encoding: .ascii),
                  let size = Int(sizeText.split(separator: ";").first ?? "", radix: 16) else { throw HTTPError.malformed }
            if size == 0 { break }
            let start = lineEnd.upperBound
            guard data.distance(from: start, to: data.endIndex) >= size else { throw HTTPError.malformed }
            let end = data.index(start, offsetBy: size)
            out.append(data[start..<end])
            index = data.index(end, offsetBy: 2, limitedBy: data.endIndex) ?? data.endIndex
        }
        return out
    }
}
