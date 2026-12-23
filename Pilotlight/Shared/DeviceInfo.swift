import Foundation
import UniformTypeIdentifiers

nonisolated extension HostInfo {
    var isLinux: Bool { platform == "linux" }
    var isWindows: Bool { platform == "windows" }
    var isMac: Bool { platform == nil }

    /// Laptops come and go, so being unreachable isn't a fault. Versions before
    /// 1.3 don't say, but their model does.
    var isPortable: Bool { portable ?? Self.isLaptop(model: model) }

    static func isLaptop(model: String) -> Bool {
        if model.hasPrefix("MacBook") { return true }
        // Newer Macs are all "Mac16,7"; the system knows which are laptops.
        guard model.hasPrefix("Mac"),
              let type = UTType(tag: model, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
              let laptop = UTType("com.apple.mac.laptop") else { return false }
        return type.conforms(to: laptop)
    }

    /// The processor, or on boards that only report an architecture, the board:
    /// "Raspberry Pi 4 Model B" says more than "aarch64".
    var hardwareName: String {
        guard ["", "aarch64", "arm64", "armv7l", "armv6l", "x86_64"].contains(chip) else { return chip }
        return model.range(of: " Rev ").map { String(model[..<$0.lowerBound]) } ?? model
    }

    /// For when there's no picture.
    var symbol: String {
        if isPortable { return "laptopcomputer" }
        if isLinux { return "server.rack" }
        if isWindows { return "pc" }
        let kind = UTType(tag: model, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)?.identifier ?? model.lowercased()
        if kind.contains("macstudio") { return "macstudio" }
        if kind.contains("imac") { return "desktopcomputer" }
        if kind.contains("macpro") { return "macpro.gen3" }
        return "macmini"
    }
}

/// Whether Tailscale is up on one machine, as that machine sees it.
nonisolated struct TailscaleStatus: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable {
        case connected
        /// Running, but it can't reach Tailscale's servers.
        case offline
        case stopped, needsLogin, notInstalled
    }

    var state: State
    var address: String?
    var dnsName: String?
    var version: String?
    /// A newer version, when Tailscale says there is one.
    var update: String?
    /// When this machine has to sign in again; nil if never.
    var keyExpiry: Date?
    /// Tailscale's own health messages.
    var warnings: [String] = []

    var label: String {
        switch state {
        case .connected: "Connected"
        case .offline: "Offline"
        case .stopped: "Off"
        case .needsLogin: "Signed out"
        case .notInstalled: "Not installed"
        }
    }

    func expiresSoon(now: Date = Date()) -> Bool {
        keyExpiry.map { $0.timeIntervalSince(now) < 14 * 86_400 } ?? false
    }

    /// Reads `tailscale status --json`.
    static func parse(_ data: Data) -> TailscaleStatus? {
        struct Output: Decodable {
            struct Node: Decodable { var DNSName: String?; var Online: Bool?; var KeyExpiry: String? }
            var BackendState: String?
            var Version: String?
            var TailscaleIPs: [String]?
            var Health: [String]?
            struct Client: Decodable { var RunningLatest: Bool?; var LatestVersion: String? }
            var ClientVersion: Client?
            var `Self`: Node?
        }
        guard let output = try? JSONDecoder().decode(Output.self, from: data), let backend = output.BackendState else { return nil }
        let node = output.`Self`
        let state: State = switch backend {
        case "Running": node?.Online == false ? .offline : .connected
        case "NeedsLogin", "NeedsMachineAuth": .needsLogin
        case "Starting": .offline
        default: .stopped
        }
        let expiry = node?.KeyExpiry.flatMap { try? Date($0, strategy: .iso8601) }
        return TailscaleStatus(
            state: state, address: output.TailscaleIPs?.first,
            dnsName: node?.DNSName.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 },
            version: output.Version?.split(separator: "-").first.map(String.init),
            update: output.ClientVersion?.RunningLatest == true ? nil : output.ClientVersion?.LatestVersion,
            keyExpiry: expiry.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil },
            // When it's off, the only "warning" is that it's off.
            warnings: state == .connected || state == .offline ? Array((output.Health ?? []).prefix(3)) : [])
    }
}

/// Decides when to turn Tailscale back on, for people who asked for that.
nonisolated struct TailscaleKeeper {
    private var stoppedChecks = 0
    private var lastAttempt = Date.distantPast

    /// Two checks in a row, so an update restarting it isn't mistaken for a
    /// stop, and at most one attempt every five minutes.
    mutating func shouldRestart(_ state: TailscaleStatus.State, now: Date = Date()) -> Bool {
        stoppedChecks = state == .stopped ? stoppedChecks + 1 : 0
        guard stoppedChecks >= 2, now.timeIntervalSince(lastAttempt) >= 300 else { return false }
        lastAttempt = now
        return true
    }
}

/// How a machine is connected to its local network.
nonisolated struct NetworkLink: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case wifi, ethernet, other }

    var kind: Kind
    var interface: String
    var address: String?
    /// The link's own speed, not the internet's.
    var speedMbps: Double?

    var label: String {
        switch kind {
        case .wifi: "Wi-Fi"
        case .ethernet: "Ethernet"
        case .other: interface
        }
    }

    var symbol: String {
        switch kind {
        case .wifi: "wifi"
        case .ethernet: "cable.connector"
        case .other: "network"
        }
    }

    var detail: String {
        guard let speedMbps else { return label }
        return label + (speedMbps >= 1_000 ? String(format: " · %g Gbps link", (speedMbps / 100).rounded() / 10) : " · \(Int(speedMbps)) Mbps link")
    }
}

/// macOS's own picture of a Mac model, sent to phones (which don't have them).
nonisolated struct DevicePicture: Codable, Sendable, Equatable {
    var model: String
    /// Set when it's the sender itself, whose colour we know.
    var agentID: String?
    var png: Data
}
