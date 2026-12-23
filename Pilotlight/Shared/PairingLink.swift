import Foundation

/// The link behind the QR code that sets up the iPhone app:
/// pilotlight://pair?key=XXXXX-…&host=studio&host=100.64.0.1
/// It contains the network key, so it's only ever shown on screen.
nonisolated struct PairingLink: Equatable, Sendable {
    var networkKey: String
    var hosts: [String]

    init(networkKey: String, hosts: [String]) {
        self.networkKey = networkKey
        self.hosts = hosts
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "pilotlight", url.host()?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let key = items.first(where: { $0.name == "key" })?.value?.trimmingCharacters(in: .whitespaces),
              !key.isEmpty else { return nil }
        networkKey = key
        hosts = items.filter { $0.name == "host" }.compactMap(\.value)
            .filter { EndpointKey.parse($0) != nil }
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = "pilotlight"
        components.host = "pair"
        components.queryItems = [URLQueryItem(name: "key", value: networkKey)]
            + hosts.map { URLQueryItem(name: "host", value: $0) }
        return components.url!
    }
}
