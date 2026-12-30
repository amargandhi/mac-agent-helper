import Darwin
import Foundation
import HelperCore
import Network

/// Watches the network path all the time, so asking is instant.
final class PathWatcher: @unchecked Sendable {
    private let monitor = NWPathMonitor(); private let lock = NSLock(); private var path: NWPath?
    init(_ told: @escaping @Sendable (NWPath) -> Void = { _ in }) {
        monitor.pathUpdateHandler = { [weak self] p in self?.lock.withLock { self?.path = p }; told(p) }
        monitor.start(queue: DispatchQueue(label: "agenthelper.path"))
    }
    deinit { monitor.cancel() }
    func current() async -> NWPath {
        for _ in 0..<20 { if let p = lock.withLock({ path }) { return p }; try? await Task.sleep(for: .milliseconds(25)) }
        return monitor.currentPath
    }
}

enum NetworkReader {
    static func interfaceName(_ p: NWPath) -> String {
        guard p.status == .satisfied else { return "none" }
        for i in p.availableInterfaces { switch i.type { case .wiredEthernet: return "Ethernet"; case .wifi: return "Wi-Fi"; case .cellular: return "Mobile"; default: continue } }
        return p.availableInterfaces.first?.name ?? "unknown"
    }
    /// macOS keeps several empty tunnels of its own. Only one with a real address is a VPN in use.
    static func vpnInterface() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var p = head
        while let i = p {
            let name = String(cString: i.pointee.ifa_name)
            if let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), i.pointee.ifa_flags & UInt32(IFF_UP) != 0, isTunnel(name) { return name }
            p = i.pointee.ifa_next
        }
        return nil
    }
    static func isTunnel(_ name: String) -> Bool { Connection.isTunnel(name) }

    /// Does anything answer on this port? Blocking, with its own time limit; run it through `withDeadline` because name lookup can hang.
    static func answers(_ host: String, port: Int = 445, timeout: TimeInterval) -> Bool {
        var hints = addrinfo(); hints.ai_socktype = SOCK_STREAM; var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0 else { return false }
        defer { freeaddrinfo(list) }
        let end = Date().addingTimeInterval(timeout); var next = list
        while let a = next {
            next = a.pointee.ai_next
            let left = end.timeIntervalSinceNow; guard left > 0 else { return false }
            let fd = socket(a.pointee.ai_family, SOCK_STREAM, 0); guard fd >= 0 else { continue }
            defer { close(fd) }
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            if connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 { return true }
            guard errno == EINPROGRESS else { continue }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&p, 1, Int32(min(left, 1.5) * 1000)) == 1 else { continue }
            var e: Int32 = 0; var n = socklen_t(4)
            if getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n) == 0, e == 0 { return true }
        }
        return false
    }
}
