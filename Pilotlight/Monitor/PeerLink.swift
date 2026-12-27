import Foundation
import Network
import Observation

/// An outbound connection to one endpoint (Bonjour service or host:port).
/// Reconnection timing is driven by `MonitorService.tick()`.
@Observable
final class PeerLink {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    enum State: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    let key: EndpointKey
    private(set) var state: State = .idle
    /// Set once the peer has said hello.
    var agentID: String?
    /// Another link already carries this peer, so this one stays idle.
    var isStandby = false

    @ObservationIgnored private(set) var lastMessage = Date.distantPast
    @ObservationIgnored private(set) var startedAt = Date.distantPast
    @ObservationIgnored private(set) var nextAttempt = Date.distantPast
    @ObservationIgnored private var backoff: TimeInterval = 2
    @ObservationIgnored private var connection: FramedConnection?
    @ObservationIgnored private var dropReason: String?

    @ObservationIgnored var onMessage: ((PeerLink, WireMessage) -> Void)?
    @ObservationIgnored var onDisconnect: ((PeerLink) -> Void)?

    /// Something is there, but it isn't sharing: the machine is on.
    @ObservationIgnored private(set) var wasRefused = false

    init(key: EndpointKey) {
        self.key = key
    }

    var remoteAddress: String? { connection?.remoteAddress }
    var remotePort: UInt16? { connection?.remotePort }

    var isActive: Bool { connection != nil }

    var endpoint: NWEndpoint { key.endpoint }

    func connect(parameters: NWParameters, now: Date = Date()) {
        guard connection == nil else { return }
        state = .connecting
        startedAt = now
        let framed = FramedConnection(connection: NWConnection(to: endpoint, using: parameters))
        framed.onReady = { [weak self] in
            guard let self else { return }
            self.state = .connected
            self.backoff = 2
            self.wasRefused = false
            self.lastMessage = Date()
        }
        framed.onMessage = { [weak self] message in
            guard let self else { return }
            self.lastMessage = Date()
            self.onMessage?(self, message)
        }
        framed.onClose = { [weak self] error in
            guard let self else { return }
            self.connection = nil
            self.wasRefused = error == .posix(.ECONNREFUSED)
            self.state = .failed(self.dropReason ?? Transport.describe(error))
            self.dropReason = nil
            self.scheduleRetry()
            self.onDisconnect?(self)
        }
        connection = framed
        nextAttempt = .distantFuture
        framed.start()
    }

    /// Drops the connection; it will be retried after the usual backoff.
    func drop(reason: String) {
        guard let connection else { return }
        dropReason = reason
        connection.cancel()
    }

    /// Closes without reporting a failure (used for duplicates and shutdown).
    func close(retryAfter delay: TimeInterval? = nil) {
        let current = connection
        connection = nil
        current?.onClose = nil
        current?.cancel()
        state = .idle
        nextAttempt = delay.map { Date().addingTimeInterval($0) } ?? .distantFuture
    }

    func retryNow() {
        backoff = 2
        if connection == nil { nextAttempt = .distantPast }
    }

    private func scheduleRetry() {
        nextAttempt = Date().addingTimeInterval(backoff)
        backoff = min(backoff * 2, 30)
    }
}

extension PeerLink: Identifiable {
    var id: EndpointKey { key }
}
