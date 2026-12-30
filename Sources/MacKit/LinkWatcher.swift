import CoreWLAN
import Darwin
import Foundation
import HelperCore
import Network
import SystemConfiguration

/// How this Mac is connected, kept true by what macOS tells us and never by asking on a timer.
/// The Wi-Fi network's name needs Location Services, so it is not asked for. No address is read either.
final class LinkWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "agenthelper.link", qos: .utility), radio = DispatchQueue(label: "agenthelper.link.radio", qos: .utility), settle: Double, look: @Sendable (NWPath) -> LinkLook, air: LateAnswer<Air>
    struct Air: Equatable, Sendable { var dBm: Int, mbps: Double }
    private(set) var client: CWWiFiClient?; private var seen: LinkLook?, waiting: DispatchWorkItem?, followers: [UUID: AsyncStream<Connection>.Continuation] = [:]
    private let lock = NSLock(); private var kept: Connection?      // apart from the queue, so asking never waits for macOS
    private var last: Connection? { get { lock.withLock { kept } } set { lock.withLock { kept = newValue } } }
    init(settle: Double = 1.5, look: @escaping @Sendable (NWPath) -> LinkLook = LinkLook.of, air: @escaping @Sendable () -> (dBm: Int, mbps: Double)? = { LinkWatcher.air() }) {
        self.settle = settle; self.look = look; self.air = LateAnswer { air().map { Air(dBm: $0.dBm, mbps: $0.mbps) } }
        self.air.changed = { [weak self] a in if let a { self?.felt(a.dBm, a.mbps) } }
    }
    deinit { if let client { radio.async { try? client.stopMonitoringAllEvents() } } }

    /// nil until macOS has said something.
    var current: Connection? { last }
    /// Begins with how it is now.
    func changes() -> AsyncStream<Connection> {
        AsyncStream { c in
            let id = UUID(); c.onTermination = { [weak self] _ in self?.queue.async { self?.followers[id] = nil } }
            queue.async { self.followers[id] = c; if let last = self.last { c.yield(last) } }
        }
    }
    /// Waking up or changing a cable gives several of these at once. Only where it ends up counts.
    func path(_ p: NWPath) {
        queue.async { [weak self] in
            guard let self else { return }; waiting?.cancel()
            let w = DispatchWorkItem { [weak self] in guard let self else { return }; let l = look(p); heard(l, l.wireless ? signal() : nil) }; waiting = w; queue.asyncAfter(deadline: .now() + (last == nil ? 0 : settle), execute: w)
        }
    }
    /// On the queue.
    func heard(_ l: LinkLook, _ w: (dBm: Int, mbps: Double)?) {
        seen = l; follow(l.wireless)
        let c = l.connection(w, last: last?.signal), new = last.map { !$0.isSame(as: c) } ?? true; last = c
        if new { for f in followers.values { f.yield(c) } }
    }
    /// The Wi-Fi's own events are only wanted while the Mac is on Wi-Fi.
    private func follow(_ on: Bool) {
        guard on != (client != nil) else { return }
        // Each of these waits for the Wi-Fi service, which can take for ever. They have a queue of their own, so that the connection never waits with them.
        guard on else { if let c = client { radio.async { try? c.stopMonitoringAllEvents() } }; client = nil; return }
        let c = CWWiFiClient(), e = Ears(self); c.delegate = e; client = c
        // The client keeps no hold of who listens, and still delivers what was on its way when that one has gone. So the listener lives as long as the client.
        objc_setAssociatedObject(c, Ears.place, e, .OBJC_ASSOCIATION_RETAIN)
        radio.async { for e in [CWEventType.linkQualityDidChange, .linkDidChange] { try? c.startMonitoringEvent(with: e) } }
    }
    private final class Ears: NSObject, CWEventDelegate {
        nonisolated(unsafe) static let place = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))
        private weak let owner: LinkWatcher?
        init(_ o: LinkWatcher) { owner = o }
        func linkQualityDidChangeForWiFiInterface(withName interfaceName: String, rssi: Int, transmitRate: Double) { owner?.felt(rssi, transmitRate) }
        func linkDidChangeForWiFiInterface(withName interfaceName: String) { owner?.changed() }
    }
    private func changed() { queue.async { [weak self] in if let self, let w = signal() { now(w.dBm, w.mbps) } } }
    func tell(_ l: LinkLook, _ w: (dBm: Int, mbps: Double)?) { queue.async { [weak self] in self?.heard(l, w) } }
    func felt(_ dBm: Int, _ mbps: Double) { queue.async { [weak self] in self?.now(dBm, mbps) } }
    private func now(_ dBm: Int, _ mbps: Double) { if let l = seen, l.wireless { heard(l, (dBm, mbps)) } }

    /// Waits a second at most, and only while no other question is open.
    func signal() -> (dBm: Int, mbps: Double)? { air.now().map { ($0.dBm, $0.mbps) } }
    static func air() -> (dBm: Int, mbps: Double)? { CWWiFiClient.shared().interface().map { ($0.rssiValue(), $0.transmitRate()) } }
}

/// What macOS says of the way out that is in use.
struct LinkLook: Sendable, Equatable {
    var kind: Connection.Kind, wireless = false, linkMbps: Double? = nil

    static let of: @Sendable (NWPath) -> LinkLook = { p in
        guard p.status == .satisfied else { return LinkLook(kind: .none) }
        // A VPN comes first in this list. The first real one after it carries it.
        guard let i = p.availableInterfaces.first(where: { [.wiredEthernet, .wifi, .cellular].contains($0.type) }) else { return LinkLook(kind: .unknown) }
        return of(port: i.name, wifi: i.type == .wifi, costly: p.isExpensive || i.type == .cellular)
    }
    static func of(port: String, wifi: Bool = false, costly: Bool = false) -> LinkLook {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [], one = all.first { SCNetworkInterfaceGetBSDName($0) as String? == port }
        return of(type: one.flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? }, hardware: one.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? }, wifi: wifi, costly: costly, bits: counters(port)?.speed)
    }
    /// `costly` is how macOS marks a phone's hotspot, over the air or by cable. `hardware` is Apple's name for the port, such as "Thunderbolt Bridge".
    static func of(type: String?, hardware: String?, wifi: Bool, costly: Bool, bits: UInt64?) -> LinkLook {
        let wireless = wifi || type == kSCNetworkInterfaceTypeIEEE80211 as String
        if costly { return LinkLook(kind: .hotspot, wireless: wireless) }
        if wireless { return LinkLook(kind: .wifi, wireless: true) }
        if Connection.isThunderbolt(hardware) { return LinkLook(kind: .thunderbolt, linkMbps: mbps(bits)) }
        return LinkLook(kind: type == nil ? .unknown : .ethernet, linkMbps: mbps(bits))
    }
    /// The counter has room for 4.29 Gbps and is full when the link is faster, so then the speed is not known. Under 1 Mbps is no link's speed.
    static func mbps(_ bits: UInt64?) -> Double? { bits.flatMap { $0 >= 1_000_000 && $0 != UInt64(UInt32.max) ? Double($0) / 1e6 : nil } }
    func connection(_ w: (dBm: Int, mbps: Double)?, last: Connection.Signal? = nil) -> Connection {
        guard wireless else { return Connection(kind, linkMbps: linkMbps) }
        return Connection(kind, linkMbps: w.flatMap { $0.mbps >= 1 ? $0.mbps.rounded() : nil }, signal: w.flatMap { Connection.Signal.of(dBm: $0.dBm, last: last) })
    }
    static func counters(_ name: String) -> (speed: UInt64, down: UInt64, up: UInt64)? {
        let n = if_nametoindex(name); guard n != 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(n)], len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len >= MemoryLayout<if_msghdr2>.size else { return nil }
        var b = [UInt8](repeating: 0, count: len); guard sysctl(&mib, 6, &b, &len, nil, 0) == 0, len >= MemoryLayout<if_msghdr2>.size else { return nil }
        return b.withUnsafeBytes { p in let h = p.loadUnaligned(as: if_msghdr2.self); return Int32(h.ifm_type) == RTM_IFINFO2 ? (h.ifm_data.ifi_baudrate, h.ifm_data.ifi_ibytes, h.ifm_data.ifi_obytes) : nil }
    }
}

extension MacEngine: ConnectionWatching { 
    public func connections() async -> AsyncStream<Connection> { link.changes() }
    public func connection(through port: String) async -> Connection? {
        let l = LinkLook.of(port: port); return l.kind == .unknown ? nil : l.connection(l.wireless ? link.signal() : nil)
    }
}
