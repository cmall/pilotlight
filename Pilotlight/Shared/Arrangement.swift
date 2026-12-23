import Foundation

/// The user's own names, groups and order. Macs pass it on to every monitor, and the
/// most recently edited one wins, so it only has to be set up once.
nonisolated struct Arrangement: Codable, Sendable, Equatable {
    var updated = Date.distantPast
    /// Server ID to group name.
    var groups: [String: String] = [:]
    /// Server ID to the name the user gave it (1.6+, so optional).
    var names: [String: String]?
    /// Server IDs; ones not listed come last.
    var order: [String] = []

    var groupNames: [String] {
        Set(groups.values).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func cleanName(_ text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(40))
    }
}

nonisolated enum ServerSort: String, CaseIterable, Identifiable {
    case name, status, cpu, memory, uptime, manual
    var id: String { rawValue }
    var label: String {
        switch self {
        case .name: "Name"
        case .status: "Problems First"
        case .cpu: "Busiest CPU"
        case .memory: "Fullest Memory"
        case .uptime: "Longest Uptime"
        case .manual: "My Order"
        }
    }
    /// Changes by itself as the machines work.
    var isLive: Bool { self == .cpu || self == .memory }
}

nonisolated enum ServerGrouping: String, CaseIterable, Identifiable {
    case none, custom, kind, status
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: "No Groups"
        case .custom: "My Groups"
        case .kind: "Type of Machine"
        case .status: "Status"
        }
    }
}
