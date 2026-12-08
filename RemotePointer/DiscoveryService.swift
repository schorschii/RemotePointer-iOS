import Foundation
import Darwin

struct ControlComputer: Identifiable, Equatable {
    var hostname: String
    var address: String
    var recognized: Date

    var id: String { address + "|" + hostname }
}

/// Listens for the UDP broadcasts ("HELLOREMOTEPOINTER|<hostname>") the desktop
/// application sends on port 4445 and keeps a list of recently seen computers.
final class DiscoveryService: ObservableObject {
    @Published private(set) var computers: [ControlComputer] = []

    /// Computers not heard from within this interval are removed from the list.
    private let staleInterval: TimeInterval = 5

    private let queue = DispatchQueue(label: "systems.sieber.RemotePointer.discovery")
    private var readSource: DispatchSourceRead?
    private var staleTimer: Timer?

    func start() {
        guard readSource == nil else { return }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            print("Discovery: cannot create socket (errno \(errno))")
            return
        }
        var yes: Int32 = 1
        let optLen = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, optLen)
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, optLen)
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, optLen)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Constants.broadcastPort.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            print("Discovery: cannot bind to port \(Constants.broadcastPort) (errno \(errno))")
            close(fd)
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readPackets(fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        readSource = source

        staleTimer = Timer.scheduledTimer(withTimeInterval: staleInterval, repeats: true) { [weak self] _ in
            self?.removeStaleComputers()
        }
    }

    func stop() {
        readSource?.cancel()
        readSource = nil
        staleTimer?.invalidate()
        staleTimer = nil
    }

    deinit {
        stop()
    }

    private func readPackets(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 15000)
        while true {
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buffer, buffer.count, 0, $0, &senderLen)
                }
            }
            if count <= 0 { break }

            var addressBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = sender.sin_addr
            inet_ntop(AF_INET, &sinAddr, &addressBuffer, socklen_t(INET_ADDRSTRLEN))
            let address = String(cString: addressBuffer)

            let data = String(decoding: buffer[0..<count], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            guard data.hasPrefix(Constants.discoveryPrefix) else { continue }

            let parts = data.split(separator: "|", omittingEmptySubsequences: false)
            let hostname = parts.count > 1 ? String(parts[1]) : "???"
            DispatchQueue.main.async { [weak self] in
                self?.computerSeen(hostname: hostname, address: address)
            }
        }
    }

    private func computerSeen(hostname: String, address: String) {
        if let index = computers.firstIndex(where: { $0.address == address && $0.hostname == hostname }) {
            computers[index].recognized = Date()
        } else {
            computers.append(ControlComputer(hostname: hostname, address: address, recognized: Date()))
        }
    }

    private func removeStaleComputers() {
        let now = Date()
        let fresh = computers.filter { now.timeIntervalSince($0.recognized) < staleInterval }
        if fresh != computers { computers = fresh }
    }
}
