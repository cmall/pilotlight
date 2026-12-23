import Darwin
import Foundation

nonisolated enum LocalAddresses {
    /// This device's Tailscale IPv4 addresses (100.64.0.0/10 on a tunnel interface).
    static func tailscale() -> [String] {
        all().filter { $0.interface.hasPrefix("utun") && isTailscale($0.address) }.map(\.address)
    }

    /// IPv4 addresses on Ethernet and Wi-Fi.
    static func physical() -> [(interface: String, address: String)] {
        all().filter { $0.interface.hasPrefix("en") && !$0.address.hasPrefix("169.254.") }
    }

    private static func all() -> [(interface: String, address: String)] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [(interface: String, address: String)] = []
        var next = list
        while let entry = next {
            next = entry.pointee.ifa_next
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &ip, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let text = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if !found.contains(where: { $0.address == text }) { found.append((String(cString: entry.pointee.ifa_name), text)) }
        }
        return found
    }

    static func isTailscale(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { UInt8($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }
}
