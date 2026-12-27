import Darwin
import Foundation
import IOKit.ps

/// Reads system statistics using APIs that are permitted inside the App Sandbox
/// (Mach host statistics and read-only sysctls).
final class SystemSampler {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    private let host = mach_host_self()
    private lazy var pageSize: UInt64 = {
        var size: vm_size_t = 0
        return host_page_size(host, &size) == KERN_SUCCESS && size > 0 ? UInt64(size) : 16_384
    }()
    private var previousTicks: CPUTicks?
    private var previousNet: (rx: UInt64, tx: UInt64, at: TimeInterval)?
    private var diskFree: UInt64?
    private var lastDiskCheck: TimeInterval = -.infinity

    init() {
        _ = sample() // prime the deltas
    }

    func sample(now: Date = Date()) -> Sample {
        let uptime = ProcessInfo.processInfo.systemUptime

        // CPU
        var user = 0.0, system = 0.0
        if let ticks = SystemSampler.cpuTicks(host: host) {
            if let previous = previousTicks {
                let d = ticks.delta(from: previous)
                let total = Double(d.user + d.system + d.idle + d.nice)
                if total > 0 {
                    user = Double(d.user + d.nice) / total
                    system = Double(d.system) / total
                }
            }
            previousTicks = ticks
        }

        // Memory
        let vm = SystemSampler.vmStats(host: host)
        let page = pageSize
        let app = vm.map { (UInt64($0.internal_page_count) &- UInt64($0.purgeable_count)) * page } ?? 0
        let wired = vm.map { UInt64($0.wire_count) * page } ?? 0
        let compressed = vm.map { UInt64($0.compressor_page_count) * page } ?? 0
        let swap = Sysctl.value("vm.swapusage", as: xsw_usage.self)?.xsu_used ?? 0
        let pressure = Int(Sysctl.value("kern.memorystatus_vm_pressure_level", as: Int32.self) ?? 1)

        // Network
        var netIn = 0.0, netOut = 0.0
        if let totals = SystemSampler.networkTotals() {
            if let previous = previousNet, uptime > previous.at {
                let dt = uptime - previous.at
                if totals.rx >= previous.rx { netIn = Double(totals.rx - previous.rx) / dt }
                if totals.tx >= previous.tx { netOut = Double(totals.tx - previous.tx) / dt }
            }
            previousNet = (totals.rx, totals.tx, uptime)
        }

        // Load average
        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)

        // Disk (cheap, but no need to check every tick)
        if uptime - lastDiskCheck > 120 {
            lastDiskCheck = uptime
            diskFree = SystemInfo.rootVolumeCapacity()?.available
        }

        return Sample(
            t: now,
            cpuUser: user,
            cpuSystem: system,
            memApp: app,
            memWired: wired,
            memCompressed: compressed,
            swapUsed: swap,
            pressure: pressure,
            netIn: netIn,
            netOut: netOut,
            load1: loads[0],
            diskFree: diskFree,
            thermal: ProcessInfo.processInfo.thermalState.rawValue
        )
    }

    // MARK: - Mach

    struct CPUTicks {
        var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32

        func delta(from p: CPUTicks) -> (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
            (UInt64(user &- p.user), UInt64(system &- p.system), UInt64(idle &- p.idle), UInt64(nice &- p.nice))
        }
    }

    static func cpuTicks(host: host_t) -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return CPUTicks(user: t.0, system: t.1, idle: t.2, nice: t.3)
    }

    static func vmStats(host: host_t) -> vm_statistics64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        return result == KERN_SUCCESS ? stats : nil
    }

    // MARK: - Network

    /// Total received/sent bytes on physical Ethernet/Wi-Fi interfaces, using the
    /// 64-bit counters from NET_RT_IFLIST2 (getifaddrs' counters wrap at 4 GB).
    static func networkTotals() -> (rx: UInt64, tx: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var rx: UInt64 = 0, tx: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            let headerSize = MemoryLayout<if_msghdr>.size
            while offset + headerSize <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= length {
                    let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if info.ifm_flags & IFF_LOOPBACK == 0,
                       isPhysical(index: info.ifm_index) {
                        rx &+= info.ifm_data.ifi_ibytes
                        tx &+= info.ifm_data.ifi_obytes
                    }
                }
                offset += messageLength
            }
        }
        return (rx, tx)
    }

    /// Looking a name up is most of the cost of a sample, and they hardly ever change.
    private static var physical: [UInt16: Bool] = [:]
    private static var physicalChecked = Date.distantPast

    private static func isPhysical(index: UInt16) -> Bool {
        if Date().timeIntervalSince(physicalChecked) > 60 {
            physical = [:]
            physicalChecked = Date()
        }
        if let known = physical[index] { return known }
        let result = interfaceName(index: index)?.hasPrefix("en") == true
        physical[index] = result
        return result
    }

    private static func interfaceName(index: UInt16) -> String? {
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        guard if_indextoname(UInt32(index), &name) != nil else { return nil }
        return name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

/// Static facts about this Mac.
nonisolated enum SystemInfo {
    static func bootTime() -> Date {
        guard let tv = Sysctl.value("kern.boottime", as: timeval.self) else {
            return Date().addingTimeInterval(-ProcessInfo.processInfo.systemUptime)
        }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    static func bootID() -> String? { Sysctl.string("kern.bootsessionuuid") }

    /// macOS noted an orderly shutdown before this start. It often doesn't, so
    /// finding nothing proves nothing.
    static func shutdownWasRecorded(from: Date, to: Date) -> Bool {
        setutxent_wtmp(0) // Newest first.
        defer { endutxent_wtmp() }
        while let entry = getutxent_wtmp() {
            let time = Date(timeIntervalSince1970: Double(entry.pointee.ut_tv.tv_sec))
            if time < from { return false }
            if Int32(entry.pointee.ut_type) == SHUTDOWN_TIME, time <= to { return true }
        }
        return false
    }

    /// Apple silicon reports the hardware reason for the previous shutdown,
    /// e.g. "ap_restart" or watchdog/panic codes.
    static func shutdownReason() -> String? {
        Sysctl.string("kern.shutdownreason")
    }

    static func rootVolumeCapacity() -> (available: UInt64, total: UInt64)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let available = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity else { return nil }
        return (UInt64(max(0, available)), UInt64(max(0, total)))
    }

    static func osVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion == 0 ? "macOS \(v.majorVersion).\(v.minorVersion)"
                                   : "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static let hasBattery: Bool = {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        // A desktop on a UPS lists one too, but not an internal battery.
        return sources.contains {
            let description = IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }()

    static func appVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static func hostInfo(agentID: String, name: String) -> HostInfo {
        HostInfo(
            protocolVersion: WireCodec.protocolVersion,
            agentID: agentID,
            name: name,
            model: Sysctl.string("hw.model") ?? "Mac",
            chip: Sysctl.string("machdep.cpu.brand_string") ?? "",
            osVersion: osVersion(),
            cpuCount: ProcessInfo.processInfo.activeProcessorCount,
            memoryTotal: ProcessInfo.processInfo.physicalMemory,
            diskTotal: rootVolumeCapacity()?.total,
            bootTime: bootTime(),
            appVersion: appVersion(),
            addresses: LocalAddresses.tailscale(),
            portable: hasBattery,
            bootID: bootID()
        )
    }
}

nonisolated enum Sysctl {
    static func value<T>(_ name: String, as type: T.Type) -> T? {
        var size = MemoryLayout<T>.size
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard sysctlbyname(name, pointer, &size, nil, 0) == 0, size == MemoryLayout<T>.size else { return nil }
        return pointer.load(as: T.self)
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size + 1)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let value = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
