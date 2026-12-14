import Foundation
import CoreMotion
import UIKit

/// Holds the connection to one computer while the control screen is shown:
/// authentication, keep-alive pings, gyroscope pointer and clipboard sync.
final class ControlSession: ObservableObject {
    let target: ConnectionTarget

    /// Set when an established connection broke; the UI offers to reconnect.
    @Published var showReconnect = false
    @Published var syncClipboard: Bool {
        didSet {
            UserDefaults.standard.set(syncClipboard, forKey: PrefKey.syncClipboard)
            if syncClipboard { sendClipboardIfChanged() }
        }
    }

    /// Called once when the server ends the session.
    var onEnd: ((SessionEndReason) -> Void)?

    private var client: TcpClient?
    private var pingTimer: Timer?
    private let motion = CMMotionManager()
    private var pointerActive = false
    private var lastClipboardText: String?
    private var running = false

    init(target: ConnectionTarget) {
        self.target = target
        self.syncClipboard = UserDefaults.standard.bool(forKey: PrefKey.syncClipboard)
    }

    func start() {
        guard !running else { return }
        running = true
        // demo mode: no connection, all commands are dropped
        if !target.isDemo {
            connect()

            // the server disconnects if no message was received within 5 seconds
            pingTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                self?.send("PING")
            }
        }

        if motion.isGyroAvailable {
            motion.gyroUpdateInterval = 1.0 / 50.0
            motion.startGyroUpdates(to: .main) { [weak self] data, _ in
                guard let self, self.pointerActive, let rate = data?.rotationRate else { return }
                if abs(rate.z) > 0.01 && abs(rate.x) > 0.01 {
                    self.send("S|\(Float(-rate.z))|\(Float(-rate.x))")
                }
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        pingTimer?.invalidate()
        pingTimer = nil
        motion.stopGyroUpdates()
        client?.stop()
        client = nil
    }

    func reconnect() {
        showReconnect = false
        guard !target.isDemo else { return }
        connect()
    }

    func send(_ message: String) {
        client?.send(message)
    }

    // MARK: - Commands

    func pointer(_ active: Bool) {
        send(active ? "START" : "STOP")
        pointerActive = active
    }

    func sendText(_ text: String) {
        if !text.isEmpty { send("TEXT|" + text) }
    }

    func sendLines(_ text: String) {
        for line in text.components(separatedBy: "\n") {
            sendText(line)
            send("RETURN")
        }
    }

    func appBecameActive() {
        sendClipboardIfChanged()
    }

    // MARK: - Private

    private func connect() {
        client?.stop()
        let client = TcpClient(host: target.address, port: target.port)
        client.onMessage = { [weak self] message in self?.handle(message: message) }
        client.onClose = { [weak self] reason in self?.handle(close: reason) }
        self.client = client
        client.start()
    }

    private func handle(message: String) {
        if message == "HELLO!" {
            send(target.authCode)
            sendClipboardIfChanged()
        } else if message.hasPrefix("CLIPBOARD|") && syncClipboard {
            let text = String(message.dropFirst("CLIPBOARD|".count))
            lastClipboardText = text
            UIPasteboard.general.string = text
        }
    }

    private func handle(close reason: TcpClient.CloseReason) {
        client = nil
        switch reason {
        case .connectionAborted: showReconnect = true
        case .authFailed: end(.authFailed)
        case .connectionClosed: end(.connectionClosed)
        case .connectionFailed: end(.connectionFailed)
        }
    }

    private func end(_ reason: SessionEndReason) {
        stop()
        onEnd?(reason)
    }

    private func sendClipboardIfChanged() {
        guard syncClipboard, client != nil, UIPasteboard.general.hasStrings,
              let text = UIPasteboard.general.string, text != lastClipboardText else { return }
        lastClipboardText = text
        send("CLIPBOARD|" + text)
    }
}
