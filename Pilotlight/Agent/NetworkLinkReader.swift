import CoreWLAN
import Foundation
import SystemConfiguration

/// Which interface this Mac is really using, whatever VPN is on top.
nonisolated enum NetworkLinkReader {
    static func read() -> NetworkLink? {
        let addresses = LocalAddresses.physical()
        let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primary = global?["PrimaryInterface"] as? String
        // With a VPN as the main route, fall back to macOS's own service order.
        guard let used = addresses.first(where: { $0.interface == primary }) ?? addresses.first else { return nil }
        let kind = kind(of: used.interface)
        let wifiRate = kind == .wifi ? CWWiFiClient.shared().interface(withName: used.interface)?.transmitRate() : nil
        let speed = wifiRate ?? (kind == .ethernet ? linkSpeed(used.interface) : nil)
        return NetworkLink(kind: kind, interface: used.interface, address: used.address,
                           // Wi-Fi's rate wobbles constantly; a rough figure doesn't cause constant updates.
                           speedMbps: speed.flatMap { $0 > 0 ? (kind == .wifi ? ($0 / 100).rounded() * 100 : $0) : nil })
    }

    private static func kind(of interface: String) -> NetworkLink.Kind {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        guard let match = all.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == interface }),
              let type = SCNetworkInterfaceGetInterfaceType(match) else { return .other }
        if type == kSCNetworkInterfaceTypeIEEE80211 { return .wifi }
        return type == kSCNetworkInterfaceTypeEthernet ? .ethernet : .other
    }

    private static func linkSpeed(_ interface: String) -> Double? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next {
            next = entry.pointee.ifa_next
            guard entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), String(cString: entry.pointee.ifa_name) == interface,
                  let data = entry.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
            let bits = Double(data.pointee.ifi_baudrate)
            // 32-bit counter: anything at its limit is "faster than it can say".
            return bits > 0 && bits < 4_290_000_000 ? bits / 1e6 : nil
        }
        return nil
    }
}
