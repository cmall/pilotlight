import Foundation

/// One refresh: ask the Macs, store the result for the widgets, and turn any
/// new alerts into notifications.
enum StatusRefresher {
    private static var inFlight: Task<FleetSnapshot?, Never>?

    /// Several widgets ask at the same moment; they share one fetch.
    static func refresh(maxAge: TimeInterval = 60, canNotify: Bool) async -> FleetSnapshot? {
        if let stored = SharedStore.fleet, stored.isReachable, Date().timeIntervalSince(stored.date) < maxAge { return stored }
        if let inFlight { return await inFlight.value }
        let task = Task { await run(canNotify: canNotify) }
        inFlight = task
        defer { inFlight = nil }
        return await task.value
    }

    private static func run(canNotify: Bool) async -> FleetSnapshot? {
        let key = SharedStore.networkKey
        guard !key.isEmpty else { return nil }
        let known = SharedStore.servers
        var targets = known.map { StatusFetcher.Target(id: $0.id, endpoints: $0.endpoints) }
        let covered = Set(known.flatMap(\.endpoints))
        for host in SharedStore.manualHosts.compactMap(EndpointKey.parse) where !covered.contains(host) {
            targets.append(.init(id: nil, endpoints: [host]))
        }

        var replies = await StatusFetcher.fetch(networkKey: key, targets: targets, timeout: 8)
        // One missed connection isn't an outage; ask the quiet ones again.
        let heard = Set(replies.map(\.server.id))
        let quiet = targets.filter { $0.id.map { !heard.contains($0) } ?? false }
        if !replies.isEmpty, !quiet.isEmpty {
            replies += await StatusFetcher.fetch(networkKey: key, targets: quiet, timeout: 8)
        }

        let previous = SharedStore.fleet
        var fleet = FleetSnapshot.merge(previous: previous, fetched: replies.map(\.server),
                                        known: known.map { ($0.id, $0.name) }, now: Date())
        // The user's choice on this phone, or what the machine says it is.
        for i in fleet.servers.indices {
            guard let server = known.first(where: { $0.id == fleet.servers[i].id }) else { continue }
            fleet.servers[i].name = server.name // The user may have renamed it.
            fleet.servers[i].portable = server.alertsWhenOffline.map { !$0 } ?? server.info?.isPortable ?? fleet.servers[i].portable
        }
        // Macs on older versions still log a sleeping laptop as down.
        let away = Set(fleet.servers.filter { $0.portable == true }.map(\.id))
        var alerts = replies.flatMap { $0.alerts ?? [] }.filter { !Self.isLaptopNoise($0, away) }
        if replies.allSatisfy({ $0.alerts == nil }) {
            // Macs older than 1.2 don't share their alerts, so watch for outages ourselves.
            alerts += ownAlerts(previous: previous, fleet: &fleet)
        }
        SharedStore.write(.fleet, fleet)

        if canNotify {
            await AlertInbox.notify(AlertInbox.merge(alerts))
        }
        return fleet
    }

    static func isLaptopNoise(_ alert: AlertRecord, _ laptops: Set<String>) -> Bool {
        [.down, .recovered].contains(alert.kind) && alert.serverID.map(laptops.contains) == true
    }

    static func ownAlerts(previous: FleetSnapshot?, fleet: inout FleetSnapshot, now: Date = Date()) -> [AlertRecord] {
        guard fleet.isReachable, let previous else { return [] }
        let before = Dictionary(previous.servers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var alerts: [AlertRecord] = []
        for i in fleet.servers.indices {
            let server = fleet.servers[i]
            if server.isDown, !server.alertedDown, before[server.id] != nil {
                fleet.servers[i].alertedDown = true
                alerts.append(AlertRecord(date: now, serverID: server.id, serverName: server.name, kind: .down,
                                          title: "\(server.name) is down",
                                          body: "It isn't answering, but your other Macs are. Last data \(Format.time(server.updated))."))
            } else if server.isOnline, before[server.id]?.alertedDown == true {
                alerts.append(AlertRecord(date: now, serverID: server.id, serverName: server.name, kind: .recovered,
                                          title: "\(server.name) is back online", body: "It's answering again."))
            }
        }
        return alerts
    }
}
