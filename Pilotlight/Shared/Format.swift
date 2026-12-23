import Foundation

nonisolated enum Format {
    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }

    /// Installed memory as sold: Linux reports a little less than what's fitted.
    static func ram(_ value: UInt64) -> String {
        value < 1 << 30 ? bytes(value) : "\(Int((Double(value) / 1_073_741_824).rounded(.up))) GB"
    }

    static func gigabytes(_ value: UInt64) -> String {
        String(format: "%.1f GB", Double(value) / 1_073_741_824)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var value = max(0, bytesPerSecond)
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return unit == 0 ? "\(Int(value)) \(units[unit])"
                         : String(format: value < 10 ? "%.1f %@" : "%.0f %@", value, units[unit])
    }

    /// CPU in cores the way Activity Monitor shows it: 1 core = 100%.
    static func cores(_ cores: Double) -> String {
        let pct = cores * 100
        return pct < 10 ? String(format: "%.1f%%", pct) : "\(Int(pct.rounded()))%"
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    /// "45s", "12m", "3h 5m", "2d 4h"
    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s < 60 { return "\(s)s" }
        if s < 3_600 { return "\(s / 60)m" }
        if s < 86_400 { return s % 3_600 / 60 == 0 ? "\(s / 3_600)h" : "\(s / 3_600)h \(s % 3_600 / 60)m" }
        return s % 86_400 / 3_600 == 0 ? "\(s / 86_400)d" : "\(s / 86_400)d \(s % 86_400 / 3_600)h"
    }

    static func time(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func pressure(_ level: Int) -> String {
        switch level {
        case 4...: "Critical"
        case 2...: "Warning"
        default: "Normal"
        }
    }

    static func thermal(_ state: Int) -> String {
        switch state {
        case 3: "Critical"
        case 2: "Serious"
        case 1: "Fair"
        default: "Nominal"
        }
    }
}
