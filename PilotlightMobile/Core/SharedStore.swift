import Foundation
import Security

/// Everything the app and its widgets share: how to reach the Macs, the last
/// known state, and recent alerts. Lives in a keychain group both can read.
/// That suits the network key, and keeps the rest encrypted with it.
nonisolated enum SharedStore {
    private static let service = "Pilotlight shared"
    private static let group = Bundle.main.object(forInfoDictionaryKey: "PilotlightKeychainGroup") as? String

    enum Item: String, CaseIterable {
        case networkKey, manualHosts, servers, fleet, inbox, preferences
    }

    static func read<T: Decodable>(_ item: Item, as type: T.Type = T.self) -> T? {
        var query = base(item)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    @discardableResult
    static func write<T: Encodable>(_ item: Item, _ value: T) -> OSStatus {
        guard let data = try? JSONEncoder().encode(value) else { return errSecParam }
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(base(item) as CFDictionary, update as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var add = base(item)
        add[kSecValueData as String] = data
        // Widgets refresh while the phone is locked; the key never leaves this device.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil)
    }

    static func removeAll() {
        for item in Item.allCases { SecItemDelete(base(item) as CFDictionary) }
    }

    private static func base(_ item: Item) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.rawValue,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    // MARK: Typed access

    static var networkKey: String { read(.networkKey) ?? "" }
    static var manualHosts: [String] { read(.manualHosts) ?? [] }
    static var servers: [KnownServer] { read(.servers) ?? [] }
    static var fleet: FleetSnapshot? { read(.fleet) }
    static var preferences: NotificationPreferences { read(.preferences) ?? NotificationPreferences() }
}

nonisolated struct NotificationPreferences: Codable, Sendable, Equatable {
    var enabled = true
    /// Only things going wrong, not recoveries and normal restarts.
    var problemsOnly = false
    /// The iCloud subscription is in place, so Apple pushes new alerts.
    var cloudActive = false
    /// Alerts from before the app was set up aren't news.
    var since = Date()

    func wants(_ alert: AlertRecord) -> Bool {
        enabled && (!problemsOnly || alert.kind.isProblem || alert.kind == .test)
    }
}
