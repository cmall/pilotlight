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
    /// Group titles; ones not listed come after them (1.6+, so optional).
    var groupOrder: [String]?

    var groupNames: [String] {
        let position = positions(groupOrder ?? [])
        return Set(groups.values).sorted {
            let (a, b) = (position[$0] ?? .max, position[$1] ?? .max)
            return a != b ? a < b : $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    func positions(_ list: [String]) -> [String: Int] {
        Dictionary(list.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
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

/// Groups folded away on this device. Kept as text so it fits in the settings.
nonisolated struct CollapsedGroups: RawRepresentable, Equatable {
    private var keys: Set<String> = []

    init() {}
    init?(rawValue: String) { keys = Set(rawValue.split(separator: "\n").map(String.init)) }
    var rawValue: String { keys.sorted().joined(separator: "\n") }

    func contains(_ title: String?, _ grouping: ServerGrouping) -> Bool {
        title.map { keys.contains(Self.key($0, grouping)) } ?? false
    }

    mutating func set(_ title: String?, _ grouping: ServerGrouping, _ collapsed: Bool) {
        guard let title else { return }
        if collapsed { keys.insert(Self.key(title, grouping)) } else { keys.remove(Self.key(title, grouping)) }
    }

    private static func key(_ title: String, _ grouping: ServerGrouping) -> String {
        "\(grouping.rawValue):\(title.replacingOccurrences(of: "\n", with: " "))"
    }
}
