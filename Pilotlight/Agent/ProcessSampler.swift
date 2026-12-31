import Darwin
import Foundation

/// Finds what is using CPU and memory, grouped by app (all of Chrome's helpers
/// count as "Google Chrome") or, outside an app bundle, by executable name.
///
/// macOS only lets an unprivileged process read its own user's processes, so
/// root daemons (kernel_task, WindowServer, launchd jobs) aren't itemised. Their
/// share is reported as `hiddenCPU`, the gap between the whole-system CPU reading
/// and the sum of what we could see.
nonisolated final class ProcessSampler {
    private struct Previous {
        var cpuNanos: UInt64
        var at: UInt64 // mach_continuous_time
    }

    private struct Identity {
        var startTime: UInt64
        var group: String
        var detail: String
    }

    private var previous: [pid_t: Previous] = [:]
    private var identities: [pid_t: Identity] = [:]
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Asks `ps`, which may look at everyone's processes, about those this one can't read.
    private let seesAllUsers: Bool

    init(seesAllUsers: Bool = false) {
        self.seesAllUsers = seesAllUsers
        _ = sample(systemCPU: 0, cpuCount: 1) // prime the deltas
    }

    /// - Parameters:
    ///   - systemCPU: whole-machine CPU use over the same period, 0...1.
    ///   - cpuCount: logical cores, to turn that fraction into cores.
    func sample(systemCPU: Double, cpuCount: Int, limit: Int = 12, now: Date = Date()) -> ProcessSnapshot {
        let pids = Self.allPIDs()
        let nowTicks = mach_continuous_time()
        var groups: [String: ProcessGroup] = [:]
        var seen = Set<pid_t>()
        var unreadable = 0
        let others = seesAllUsers ? Self.readWithPS() : [:]

        for pid in pids where pid > 0 {
            let cpuNanos: UInt64, memory: UInt64, startTime: UInt64
            if let usage = Self.rusage(pid) {
                cpuNanos = toNanos(usage.ri_user_time + usage.ri_system_time)
                memory = usage.ri_phys_footprint
                startTime = usage.ri_proc_start_abstime
            } else if let other = others[pid] {
                (cpuNanos, memory, startTime) = (other.cpuNanos, other.memory, 0)
                // Less CPU time than before: another process with a reused number.
                if let p = previous[pid], cpuNanos < p.cpuNanos { identities[pid] = nil }
            } else {
                unreadable += 1
                continue
            }
            seen.insert(pid)
            var cores = 0.0
            if let p = previous[pid], nowTicks > p.at, cpuNanos >= p.cpuNanos {
                cores = Double(cpuNanos - p.cpuNanos) / Double(toNanos(nowTicks - p.at))
            }
            previous[pid] = Previous(cpuNanos: cpuNanos, at: nowTicks)

            let identity = identity(for: pid, startTime: startTime)
            var group = groups[identity.group] ?? ProcessGroup(name: identity.group, detail: identity.detail,
                                                               pid: pid, count: 0, cpu: 0, memory: 0)
            group.count += 1
            group.cpu += cores
            group.memory += memory
            if group.count > 1 { group.pid = nil }
            groups[identity.group] = group
        }
        previous = previous.filter { seen.contains($0.key) }
        identities = identities.filter { seen.contains($0.key) }

        let all = Array(groups.values)
        let visibleCPU = all.reduce(0) { $0 + $1.cpu }
        let visibleMemory = all.reduce(0) { $0 + $1.memory }
        let byCPU = all.sorted { $0.cpu > $1.cpu }.prefix(limit)
        let byMemory = all.sorted { $0.memory > $1.memory }.prefix(limit)
        var top: [String: ProcessGroup] = [:]
        for group in byCPU where group.cpu >= 0.001 { top[group.name] = group }
        for group in byMemory { top[group.name] = group }

        return ProcessSnapshot(
            t: now,
            groups: top.values.sorted { $0.cpu > $1.cpu },
            processCount: pids.count,
            hiddenCount: unreadable,
            hiddenCPU: max(0, systemCPU * Double(cpuCount) - visibleCPU),
            visibleMemory: visibleMemory
        )
    }

    struct Reading: Equatable { var cpuNanos: UInt64, memory: UInt64 }

    private static func readWithPS() -> [pid_t: Reading] {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/ps")
        process.arguments = ["-axo", "pid=,time=,rss="]
        process.environment = ["LC_ALL": "C"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parsePS(String(decoding: data, as: UTF8.self))
    }

    /// Lines like `  123  61:02.34  5120`: number, minutes and seconds of CPU time, kilobytes.
    static func parsePS(_ text: String) -> [pid_t: Reading] {
        var result: [pid_t: Reading] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 3, let pid = pid_t(fields[0]), let kilobytes = UInt64(fields[2]) else { continue }
            let parts = fields[1].split(separator: ":").map { Double($0) }
            guard !parts.isEmpty, !parts.contains(nil) else { continue }
            let seconds = parts.reduce(0) { $0 * 60 + $1! }
            result[pid] = Reading(cpuNanos: UInt64(seconds * 1e9), memory: kilobytes * 1024)
        }
        return result
    }

    private func toNanos(_ ticks: UInt64) -> UInt64 {
        timebase.numer == timebase.denom ? ticks : ticks * UInt64(timebase.numer) / UInt64(timebase.denom)
    }

    private func identity(for pid: pid_t, startTime: UInt64) -> Identity {
        if let cached = identities[pid], cached.startTime == startTime { return cached }
        let path = Self.path(pid)
        let (group, detail) = Self.classify(path: path, fallback: Self.name(pid) ?? "pid \(pid)")
        let identity = Identity(startTime: startTime, group: group, detail: detail)
        identities[pid] = identity
        return identity
    }

    /// Groups by the outermost .app bundle in the path, so helpers fold into
    /// their app; otherwise by the executable's name.
    static func classify(path: String?, fallback: String) -> (group: String, detail: String) {
        guard let path, !path.isEmpty else { return (fallback, fallback) }
        let components = path.split(separator: "/")
        if let app = components.first(where: { $0.hasSuffix(".app") }) {
            return (String(app.dropLast(4)), path)
        }
        return (String(components.last ?? Substring(fallback)), path)
    }

    // MARK: libproc

    static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.stride))
        }
        return count > 0 ? Array(pids.prefix(Int(count))) : []
    }

    static func rusage(_ pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info : nil
    }

    static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    static func name(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}
