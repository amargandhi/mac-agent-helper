import Darwin
import Foundation
import IOKit.pwr_mgt
import Network

/// Says when the Mac woke up or its network changed. Either can leave the way to a VPN's server dead without a word.
protocol NetWatching: Sendable {
    func start(_ f: @escaping @Sendable (_ woke: Bool) -> Void)
    func stop()
    /// This Mac's own addresses on the way out. Empty: no network.
    var place: String { get }
}
final class MacNet: NetWatching, @unchecked Sendable {
    private let lock = NSLock(), queue = DispatchQueue(label: "AgentHelper.vpn.net")
    private var path: NWPathMonitor?, tell: (@Sendable (Bool) -> Void)?, power: io_connect_t = 0, port: IONotificationPortRef?, note: io_object_t = 0

    func start(_ f: @escaping @Sendable (Bool) -> Void) {
        lock.lock(); defer { lock.unlock() }; tell = f; guard path == nil else { return }
        let p = NWPathMonitor(); path = p; p.pathUpdateHandler = { [weak self] _ in self?.say(false) }; p.start(queue: queue)
        power = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { me, _, message, argument in
            guard let me else { return }; let m = Unmanaged<MacNet>.fromOpaque(me).takeUnretainedValue()
            switch message {
            case 0xe000_0270, 0xe000_0280: IOAllowPowerChange(m.power, Int(bitPattern: argument))        // about to sleep: macOS waits for this answer
            case 0xe000_0300: m.say(true)                                                                // awake again
            default: break
            }
        }, &note)
        if let port { IONotificationPortSetDispatchQueue(port, queue) }
    }
    func stop() {
        lock.lock(); let p = path, was = (power, port, note); path = nil; tell = nil; power = 0; port = nil; note = 0; lock.unlock()
        p?.cancel(); if was.0 != 0 { var n = was.2; IODeregisterForSystemPower(&n); IOServiceClose(was.0) }; if let q = was.1 { queue.sync {}; IONotificationPortDestroy(q) }
    }
    deinit { stop() }
    private func say(_ woke: Bool) { lock.lock(); let f = tell; lock.unlock(); f?(woke) }
    /// Choosing a way sends nothing, and these two addresses belong to nobody.
    var place: String {
        ["192.0.2.1", "2001:db8::1"].compactMap { a in
            guard let d = try? Destination(a, 9), let s = try? Socket.udp(to: d) else { return nil }
            var at = sockaddr_storage(), n = socklen_t(MemoryLayout<sockaddr_storage>.size), b = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            return withUnsafeMutablePointer(to: &at) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s.fd, $0, &n) == 0 && getnameinfo($0, n, &b, socklen_t(b.count), nil, 0, NI_NUMERICHOST) == 0 } } ? String(cString: b) : nil
        }.joined(separator: " ")
    }
}
