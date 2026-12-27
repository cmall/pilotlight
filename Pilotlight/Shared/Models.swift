import Foundation

/// Static facts about a monitored Mac, sent once when a monitor connects.
nonisolated struct HostInfo: Codable, Sendable, Equatable {
    var protocolVersion: Int
    var agentID: String
    var name: String
    var model: String
    var chip: String
    var osVersion: String
    var cpuCount: Int
    var memoryTotal: UInt64
    var diskTotal: UInt64?
    var bootTime: Date
    var appVersion: String
    /// Tailscale addresses, so a phone that found this Mac at home can also
    /// reach it from elsewhere. Missing from versions before 1.2.
    var addresses: [String]? = nil
    /// Has a battery. Missing from versions before 1.3; use `isPortable`.
    var portable: Bool? = nil
    /// "linux" or "windows" for those agents; missing on Macs.
    var platform: String? = nil
    /// The case it's in, or how it runs: "laptop", "mini", "server", "vm"… Sent
    /// by the agents from 1.7; use `kind`.
    var form: String? = nil
    /// Different after every restart, and unlike `bootTime` it doesn't move when
    /// the clock is set (1.8+).
    var bootID: String? = nil
}

/// One point-in-time reading of a Mac's resource usage.
nonisolated struct Sample: Codable, Sendable, Equatable {
    var t: Date
    /// Fractions of total CPU capacity, 0...1.
    var cpuUser: Double
    var cpuSystem: Double
    /// Bytes.
    var memApp: UInt64
    var memWired: UInt64
    var memCompressed: UInt64
    var swapUsed: UInt64
    /// 1 = normal, 2 = warning, 4 = critical (kern.memorystatus_vm_pressure_level).
    var pressure: Int
    /// Bytes per second across physical (en*) interfaces.
    var netIn: Double
    var netOut: Double
    var load1: Double
    var diskFree: UInt64?
    /// ProcessInfo.ThermalState raw value (0 nominal ... 3 critical).
    var thermal: Int

    var cpuTotal: Double { min(1, cpuUser + cpuSystem) }
    var memUsed: UInt64 { memApp + memWired + memCompressed }

    /// Mean of a non-empty run of samples, stamped with the last sample's time.
    static func average(_ samples: some Collection<Sample>) -> Sample {
        precondition(!samples.isEmpty)
        let n = Double(samples.count)
        func mean(_ key: (Sample) -> Double) -> Double { samples.reduce(0) { $0 + key($1) } / n }
        func meanU(_ key: (Sample) -> UInt64) -> UInt64 { UInt64(mean { Double(key($0)) }) }
        let last = samples[samples.index(samples.endIndex, offsetBy: -1)]
        return Sample(
            t: last.t,
            cpuUser: mean(\.cpuUser),
            cpuSystem: mean(\.cpuSystem),
            memApp: meanU(\.memApp),
            memWired: meanU(\.memWired),
            memCompressed: meanU(\.memCompressed),
            swapUsed: meanU(\.swapUsed),
            pressure: samples.map(\.pressure).max() ?? 1,
            netIn: mean(\.netIn),
            netOut: mean(\.netOut),
            load1: mean(\.load1),
            diskFree: last.diskFree,
            thermal: samples.map(\.thermal).max() ?? 0
        )
    }
}

/// Something notable that happened to a monitored Mac, recorded by the Mac itself.
nonisolated struct HostEvent: Codable, Sendable, Identifiable, Equatable {
    enum Kind: String, Codable, Sendable {
        case cleanRestart
        case unexpectedRestart
        case restartUnknown
    }

    var id: UUID = UUID()
    /// When the Mac came back up (its boot time).
    var date: Date
    /// Last time the Mac was known to be alive before going down.
    var downSince: Date?
    var kind: Kind
    var detail: String
}

/// CPU and memory use of one app (all its helper processes) or one command-line program.
nonisolated struct ProcessGroup: Codable, Sendable, Equatable, Identifiable {
    var name: String
    /// Executable path of the first process seen, for the tooltip.
    var detail: String
    /// Set only when the group is a single process.
    var pid: Int32?
    var count: Int
    /// CPU in cores (1.0 = one core fully busy), like Activity Monitor's % / 100.
    var cpu: Double
    /// Physical footprint in bytes (Activity Monitor's "Memory" column).
    var memory: UInt64

    var id: String { name }
}

nonisolated struct ProcessSnapshot: Codable, Sendable, Equatable {
    var t: Date
    /// The top groups by CPU and by memory (union), sorted by CPU.
    var groups: [ProcessGroup]
    var processCount: Int
    /// Processes owned by other users (root daemons), which macOS won't let us inspect.
    var hiddenCount: Int
    /// CPU (in cores) used by those hidden processes.
    var hiddenCPU: Double
    /// Sum of footprints of the processes we could read.
    var visibleMemory: UInt64
}

nonisolated struct ContainerInfo: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var image: String
    /// running, exited, restarting, paused, created, dead
    var state: String
    /// Docker's human summary, e.g. "Up 3 days (healthy)".
    var status: String
    var created: Date
    /// Cores in use (only while running).
    var cpu: Double?
    var memory: UInt64?
    var memoryLimit: UInt64?
    /// Bytes per second.
    var netIn: Double?
    var netOut: Double?

    var isRunning: Bool { state == "running" }
    /// From a status like "Exited (137) 5 minutes ago".
    var exitCode: Int? {
        guard status.hasPrefix("Exited ("), let close = status.firstIndex(of: ")") else { return nil }
        return Int(status[status.index(status.startIndex, offsetBy: 8)..<close])
    }
    var health: String? {
        for word in ["unhealthy", "healthy", "health: starting"] where status.contains(word) { return word }
        return nil
    }
}

nonisolated struct DockerSnapshot: Codable, Sendable, Equatable {
    var t: Date
    /// e.g. "Docker Desktop 4.37 · Engine 27.4" or nil when unavailable.
    var engine: String?
    /// Why containers can't be shown, when they can't.
    var problem: String?
    var containers: [ContainerInfo]
}

/// Everything that travels over the wire between a shared Mac and a monitor.
nonisolated enum WireMessage: Codable, Sendable {
    case hello(HostInfo)
    case history(fine: [Sample], coarse: [Sample])
    case sample(Sample)
    case events([HostEvent])
    case processes(ProcessSnapshot)
    case docker(DockerSnapshot)
    case media(MediaSnapshot)
    case internet(InternetHealth)
    /// What this Mac has alerted about, newest first (1.2+).
    case alerts([AlertRecord])
    /// A small summary of the last hour. Sent just before the full history, so
    /// a widget can hang up without downloading a day of samples (1.2+).
    case trend(Trend)
    /// This machine is about to sleep, so silence is expected (1.3+).
    case asleep
    case tailscale(TailscaleStatus)
    case picture(DevicePicture)
    case link(NetworkLink)
    /// A poster the media snapshot refers to (1.4+).
    case artwork(Artwork)
    /// The user's groups and order (1.5+).
    case arrangement(Arrangement)
}

nonisolated enum WireCodec {
    static let protocolVersion = 1
    static let maxFrameSize = 16 * 1024 * 1024

    static func encode(_ message: WireMessage) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(message)
    }

    static func decode(_ data: Data) throws -> WireMessage {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(WireMessage.self, from: data)
    }

    /// Length-prefixed frame: 4-byte big-endian length followed by the JSON body.
    static func frame(_ message: WireMessage) throws -> Data {
        let body = try encode(message)
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        return frame
    }
}

/// Where a monitor can reach a shared Mac.
nonisolated enum EndpointKey: Hashable, Codable, Sendable, CustomStringConvertible {
    case bonjour(name: String)
    case host(String, port: UInt16)

    var description: String {
        switch self {
        case .bonjour(let name): name
        case .host(let host, let port): port == Transport.defaultPort ? host : "\(host):\(port)"
        }
    }

    var isManual: Bool {
        if case .host = self { true } else { false }
    }

    /// Parses "host", "host:port", or "[v6addr]:port".
    static func parse(_ text: String) -> EndpointKey? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            if rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()) { return .host(host, port: port) }
            return rest.isEmpty ? .host(host, port: Transport.defaultPort) : nil
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard let port = UInt16(parts[1]), port > 0, !parts[0].isEmpty else { return nil }
            return .host(String(parts[0]), port: port)
        }
        // Bare IPv6 addresses contain several colons; treat them as host-only.
        if trimmed.contains(" ") { return nil }
        return .host(trimmed, port: Transport.defaultPort)
    }
}
