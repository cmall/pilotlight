import Foundation
import Network

/// Accepts monitor connections, advertises itself over Bonjour, greets each
/// new monitor, and broadcasts live samples.
final class AgentServer {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    enum State: Equatable {
        case stopped
        case starting
        case ready(port: UInt16)
        case failed(String)
    }

    private(set) var state: State = .stopped {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    var onStateChange: ((State) -> Void)?
    var onClientCountChange: ((Int) -> Void)?

    /// Messages sent to each monitor as soon as it connects.
    private let greeting: () -> [WireMessage]
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: FramedConnection] = [:] {
        didSet { if clients.count != oldValue.count { onClientCountChange?(clients.count) } }
    }

    init(greeting: @escaping () -> [WireMessage]) {
        self.greeting = greeting
    }

    var clientCount: Int { clients.count }

    func start(port: UInt16, networkKey: String, bonjourName: String?, agentID: String) {
        stop()
        let params = Transport.parameters(networkKey: networkKey)
        params.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: params, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        } catch {
            state = .failed(Transport.describe(error as? NWError))
            return
        }
        if let bonjourName {
            listener.service = NWListener.Service(
                name: bonjourName, type: Transport.serviceType, domain: nil,
                txtRecord: NWTXTRecord(["id": agentID]))
        }
        listener.stateUpdateHandler = { [weak self, weak listener] newState in
            MainActor.assumeIsolated {
                guard let self, let listener, listener === self.listener else { return }
                switch newState {
                case .ready:
                    self.state = .ready(port: listener.port?.rawValue ?? port)
                case .failed(let error), .waiting(let error):
                    self.state = .failed(Transport.describe(error))
                    listener.cancel()
                    self.listener = nil
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        self.listener = listener
        state = .starting
        listener.start(queue: .main)
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        let current = clients.values
        clients.removeAll()
        current.forEach { $0.cancel() }
        state = .stopped
    }

    func broadcast(_ message: WireMessage) {
        guard !clients.isEmpty, let frame = try? WireCodec.frame(message) else { return }
        for client in clients.values where client.isReady {
            client.send(frame: frame)
        }
    }

    private func accept(_ connection: NWConnection) {
        let client = FramedConnection(connection: connection)
        let id = ObjectIdentifier(client)
        client.onReady = { [weak self, weak client] in
            guard let self, let client else { return }
            for message in self.greeting() { client.send(message) }
        }
        client.onClose = { [weak self] _ in
            self?.clients[id] = nil
        }
        // Monitors never send anything; the receive loop just notices disconnects.
        clients[id] = client
        client.start()
    }
}
