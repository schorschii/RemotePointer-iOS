import Foundation
import Network

/// Line based TCP connection to the RemotePointer desktop application.
/// Callbacks are delivered on the main queue.
final class TcpClient {
    enum CloseReason {
        /// The server closed the connection after answering "AUTHFAILED".
        case authFailed
        /// The server closed the connection.
        case connectionClosed
        /// The connection could not be established.
        case connectionFailed
        /// An established connection broke (e.g. network change, app was suspended).
        case connectionAborted
    }

    var onMessage: ((String) -> Void)?
    var onClose: ((CloseReason) -> Void)?

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "systems.sieber.RemotePointer.tcp")
    private var buffer = Data()
    private var wasReady = false
    private var authFailed = false
    private var finished = false

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let parameters = NWParameters(tls: nil, tcp: tcp)
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(rawValue: Constants.controlPort)!,
            using: parameters
        )
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            self?.handle(state)
        }
        connection.start(queue: queue)
    }

    func send(_ message: String) {
        queue.async { [weak self] in
            guard let self, !self.finished else { return }
            self.connection.send(content: Data((message + "\n").utf8), completion: .contentProcessed { _ in })
        }
    }

    /// Closes the connection without notifying `onClose`.
    /// Captures `self` strongly: the caller usually drops its last reference right after
    /// calling this, and the connection must still be cancelled, otherwise the socket stays
    /// open and the server (which serves one client at a time) never accepts the next connection.
    func stop() {
        queue.async { [self] in
            self.onMessage = nil
            self.onClose = nil
            self.finished = true
            self.connection.cancel()
        }
    }

    // MARK: - Private (on `queue`)

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            wasReady = true
            receive()
        case .waiting, .failed:
            finish(wasReady ? .connectionAborted : .connectionFailed)
        default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processLines()
            }
            if isComplete {
                self.finish(self.authFailed ? .authFailed : .connectionClosed)
            } else if error != nil {
                self.finish(self.authFailed ? .authFailed : .connectionAborted)
            } else {
                self.receive()
            }
        }
    }

    private func processLines() {
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            if line.hasSuffix("\r") { line.removeLast() }
            if line == "AUTHFAILED" { authFailed = true }
            let callback = onMessage
            DispatchQueue.main.async { callback?(line) }
        }
    }

    private func finish(_ reason: CloseReason) {
        guard !finished else { return }
        finished = true
        connection.cancel()
        let callback = onClose
        DispatchQueue.main.async { callback?(reason) }
    }
}
