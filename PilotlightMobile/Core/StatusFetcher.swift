import Foundation
import Network

/// Asks every Mac for its current state once, then hangs up. Used by widgets
/// and background refresh, where a lasting connection isn't possible.
final class StatusFetcher {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    struct Target {
        var id: String?
        var endpoints: [EndpointKey]
    }

    struct Reply {
        var server: ServerSnapshot
        /// nil from versions that don't share their alert log.
        var alerts: [AlertRecord]?
    }

    static func fetch(networkKey: String, targets: [Target], timeout: TimeInterval) async -> [Reply] {
        guard !networkKey.isEmpty, !targets.isEmpty else { return [] }
        let parameters = Transport.parameters(networkKey: networkKey)
        let tasks = targets.map { target in
            Task { await Probe(endpoints: target.endpoints, parameters: parameters).run(timeout: timeout) }
        }
        var replies: [String: Reply] = [:]
        for task in tasks {
            if let reply = await task.value { replies[reply.server.id] = reply }
        }
        return Array(replies.values)
    }

    /// Tries every known route to one Mac at once and keeps the first that answers.
    private final class Probe {
        nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

        private var connections: [FramedConnection] = []
        private var winner: FramedConnection?
        private var continuation: CheckedContinuation<Reply?, Never>?
        private var settle: Task<Void, Never>?
        private var remaining = 0

        private var info: HostInfo?
        private var sample: Sample?
        private var trend: Trend?
        private var history: SampleHistory?
        private var docker: DockerSnapshot?
        private var media: MediaSnapshot?
        private var internet: InternetHealth?
        private var alerts: [AlertRecord]?

        init(endpoints: [EndpointKey], parameters: NWParameters) {
            connections = endpoints.map {
                FramedConnection(connection: NWConnection(to: $0.endpoint, using: parameters))
            }
        }

        func run(timeout: TimeInterval) async -> Reply? {
            guard !connections.isEmpty else { return nil }
            let deadline = Task {
                try? await Task.sleep(for: .seconds(timeout))
                if !Task.isCancelled { finish() }
            }
            defer { deadline.cancel() }
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                remaining = connections.count
                for connection in connections {
                    // The connection is retained by `connections` until finish().
                    connection.onMessage = { [unowned self, unowned connection] in receive($0, from: connection) }
                    connection.onClose = { [unowned self, unowned connection] _ in
                        remaining -= 1
                        if remaining == 0 || connection === winner { finish() }
                    }
                    connection.start()
                }
            }
        }

        private func receive(_ message: WireMessage, from connection: FramedConnection) {
            if winner == nil, case .hello = message { winner = connection }
            guard connection === winner else { return }
            switch message {
            case .hello(let value): info = value
            case .sample(let value): sample = value
            case .history(let fine, _):
                var h = SampleHistory()
                h.replace(fine: fine, coarse: [])
                history = h
                sample = fine.last ?? sample
            case .docker(let value): docker = value
            case .media(let value): media = value
            case .internet(let value): internet = value
            case .alerts(let value): alerts = value
            case .trend(let value):
                trend = value
                finish()
            case .events, .processes, .asleep, .tailscale, .picture, .link, .artwork, .arrangement: break
            }
            // Older versions don't send a trend; their greeting ends with `.internet`.
            if case .internet = message {
                settle?.cancel()
                settle = Task {
                    try? await Task.sleep(for: .milliseconds(1500))
                    if !Task.isCancelled { finish() }
                }
            }
        }

        private func finish() {
            guard let continuation else { return }
            self.continuation = nil
            settle?.cancel()
            continuation.resume(returning: reply())
            // Not synchronously: we may be inside one of their callbacks.
            let open = connections
            connections = []
            for connection in open { connection.onMessage = nil; connection.onClose = nil }
            Task { open.forEach { $0.cancel() } }
        }

        private func reply() -> Reply? {
            guard let info else { return nil }
            var server = ServerSnapshot(
                id: info.agentID, name: info.name, isOnline: true, updated: sample?.t ?? Date(),
                portable: info.isPortable,
                bootTime: info.bootTime, memoryTotal: info.memoryTotal, sample: sample,
                trend: trend ?? history.map { Trend($0) }, media: media, internet: internet,
                runningContainers: docker?.containers.filter(\.isRunning).count ?? 0,
                totalContainers: docker?.containers.count ?? 0)
            server.slim()
            return Reply(server: server, alerts: alerts)
        }
    }
}
