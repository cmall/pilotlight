import Foundation
import Network

/// Wraps an NWConnection and exchanges length-prefixed `WireMessage` frames.
/// All callbacks are delivered on the main queue.
final class FramedConnection {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    let connection: NWConnection
    var onReady: (() -> Void)?
    var onMessage: ((WireMessage) -> Void)?
    var onClose: ((NWError?) -> Void)?

    private(set) var isReady = false
    private(set) var isClosed = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.handle(state) }
        }
        connection.start(queue: .main)
        receiveHeader()
    }

    /// The address we actually reached, as plain IPv4 text.
    var remoteAddress: String? {
        guard case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)".split(separator: "%").first.map(String.init)
        case .ipv6(let address): return address.asIPv4.map { "\($0)" }
        default: return nil
        }
    }

    var remotePort: UInt16? {
        guard case .hostPort(_, let port)? = connection.currentPath?.remoteEndpoint else { return nil }
        return port.rawValue
    }

    func cancel() { close(nil) }

    func send(_ message: WireMessage) {
        guard let frame = try? WireCodec.frame(message) else { return }
        send(frame: frame)
    }

    /// Sends an already-encoded frame (lets a broadcaster encode once).
    func send(frame: Data) {
        guard !isClosed else { return }
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            MainActor.assumeIsolated { self?.close(error) }
        })
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            isReady = true
            onReady?()
        case .failed(let error), .waiting(let error):
            // `.waiting` means the path is unusable right now; we manage our own retries.
            close(error)
        case .cancelled:
            close(nil)
        default:
            break
        }
    }

    private func close(_ error: NWError?) {
        guard !isClosed else { return }
        isClosed = true
        isReady = false
        connection.stateUpdateHandler = nil
        connection.cancel()
        let handler = onClose
        onClose = nil
        onReady = nil
        onMessage = nil
        handler?(error)
    }

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                if let error { self.close(error); return }
                guard let data, data.count == 4 else {
                    if isComplete { self.close(nil) } else { self.receiveHeader() }
                    return
                }
                let length = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian)
                guard length > 0, length <= WireCodec.maxFrameSize else {
                    self.close(.posix(.EBADMSG))
                    return
                }
                self.receiveBody(length: length)
            }
        }
    }

    private func receiveBody(length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                if let error { self.close(error); return }
                guard let data, data.count == length else {
                    self.close(isComplete ? nil : .posix(.EBADMSG))
                    return
                }
                if let message = try? WireCodec.decode(data) {
                    self.onMessage?(message)
                }
                // Unknown messages (from a newer version) are skipped, not fatal.
                if !self.isClosed { self.receiveHeader() }
            }
        }
    }
}
