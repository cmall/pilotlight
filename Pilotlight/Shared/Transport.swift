import CommonCrypto
import Foundation
import Network
import Security

/// Network parameters shared by the listener and the monitors: TCP with
/// keep-alives, wrapped in TLS authenticated by a pre-shared key derived from
/// the user's network key. A Mac with a different key can't complete the
/// handshake, and all traffic is encrypted.
nonisolated enum Transport {
    static let serviceType = "_pulsewatch._tcp"
    static let defaultPort: UInt16 = 52741

    private static let pskIdentity = "pulsewatch-v1"
    private static let salt = Data("pulsewatch.network-key.v1".utf8)
    private static let cache = PSKCache()

    static func parameters(networkKey: String) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 10

        let tls = NWProtocolTLS.Options()
        let psk = derivedKey(for: networkKey)
        let pskData = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let identityData = Data(pskIdentity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        let sec = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(sec, pskData as __DispatchData, identityData as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(
            sec, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        // PSK cipher suites are TLS 1.2 only.
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv12)

        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = false
        return params
    }

    /// PBKDF2-SHA256 so a captured handshake is expensive to brute-force.
    static func derivedKey(for networkKey: String) -> Data {
        if let cached = cache.get(networkKey) { return cached }
        let password = Array(networkKey.utf8).map { Int8(bitPattern: $0) }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                password, password.count,
                saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                200_000,
                &derived, derived.count)
        }
        precondition(status == kCCSuccess, "PBKDF2 failed: \(status)")
        let data = Data(derived)
        cache.set(networkKey, data)
        return data
    }

    /// A human-friendly random key like "K7F2Q-9XQMB-3HDTZ-W8RNC".
    static func generateNetworkKey() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var groups: [String] = []
        for _ in 0..<4 {
            groups.append(String((0..<5).map { _ in alphabet.randomElement()! }))
        }
        return groups.joined(separator: "-")
    }

    /// Plain-language description of a connection failure.
    static func describe(_ error: NWError?) -> String {
        guard let error else { return "Disconnected" }
        switch error {
        case .tls:
            return "Couldn't authenticate. Check that both Macs use the same network key."
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: return "Connection refused. Is Pilotlight sharing on that Mac?"
            case .ETIMEDOUT: return "Timed out"
            case .EHOSTUNREACH, .ENETUNREACH: return "Host unreachable"
            case .EADDRINUSE: return "Port already in use"
            case .ECONNRESET: return "Connection reset. The network keys may not match."
            default: return error.localizedDescription
            }
        case .dns:
            return "Couldn't find that host"
        default:
            return error.localizedDescription
        }
    }
}

nonisolated extension EndpointKey {
    var endpoint: NWEndpoint {
        switch self {
        case .bonjour(let name):
            .service(name: name, type: Transport.serviceType, domain: "local.", interface: nil)
        case .host(let host, let port):
            .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
        }
    }
}

private nonisolated final class PSKCache: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func get(_ key: String) -> Data? { lock.withLock { values[key] } }
    func set(_ key: String, _ value: Data) { lock.withLock { values[key] = value } }
}
