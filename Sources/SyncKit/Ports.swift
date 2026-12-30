import Darwin
import Foundation
import HelperCore
import SystemConfiguration

/// The port of this Mac that leads to an address, from macOS's own table of routes and never from a name.
struct WayPort: Sendable, Equatable {
    var name: String, kind: Connection.Kind
    var isDirect: Bool                         // the address is on the same cable or network, with no router between
    var isTailnet = false
    /// The order that ways are taken in: a Thunderbolt cable, Ethernet, Wi-Fi, then what goes further or cannot be told, and a tunnel last.
    static func rank(_ p: WayPort?) -> Int { guard let p else { return 3 }; if p.isTailnet || Connection.isTunnel(p.name) { return 4 }; return p.isDirect ? [.thunderbolt: 0, .ethernet: 1, .wifi: 2][p.kind] ?? 3 : 3 }
    static func route(_ p: WayPort?) -> MacRoute.Kind { p?.isTailnet == true ? .tailscale : rank(p) < 3 ? .init(p?.kind) : .other }
}
/// One port of this Mac that has a connection and an address now.
struct OwnPort: Sendable, Hashable { var name: String, kind: Connection.Kind, addresses: [String] }       // "10.0.0.1/24", "fe80::1"

/// Tests use made-up ports.
protocol PortReading: Sendable {
    /// Which port an SSH name leads through. nil: not known, for example because it goes through another machine.
    func port(of host: String) async -> WayPort?
    func now() -> [OwnPort]
    /// macOS says that a cable came or went. Nothing is asked in between.
    func changes() -> AsyncStream<Void>
    var isReal: Bool { get }
}
struct NoPorts: PortReading {
    func port(of host: String) async -> WayPort? { nil }; func now() -> [OwnPort] { [] }; var isReal: Bool { false }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

struct SystemPorts: PortReading {
    var isReal: Bool { true }
    func port(of host: String) async -> WayPort? {
        if let w = CableWay(host) { return await look(w.address, "22") }
        guard Quote.isPlainHost(host), let a = SSHAddress(await Shell.run("/usr/bin/ssh", ["-G", host], timeout: 3).out) else { return nil }
        return await look(a.host, a.port)
    }
    /// Looking up a name can hang, so nobody waits for it longer than this.
    private func look(_ host: String, _ port: String) async -> WayPort? { try? await within(min(2, max(0.3, Shell.remaining(6) / 3))) { Self.look(host, port) }?.get() }

    /// ssh takes the first address that the system gives for a name, so this does too. Connecting a datagram socket sends nothing: macOS only chooses the way.
    static func look(_ host: String, _ port: String) -> WayPort? {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?; hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, port, &hints, &list) == 0, let a = list else { return nil }; defer { freeaddrinfo(a) }
        let fd = socket(a.pointee.ai_family, SOCK_DGRAM, 0); guard fd >= 0 else { return nil }; defer { close(fd) }
        guard connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 else { return nil }
        var own = sockaddr_storage(), size = socklen_t(MemoryLayout<sockaddr_storage>.size)
        guard withUnsafeMutablePointer(to: &own, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } }) == 0 else { return nil }
        let mine = withUnsafePointer(to: &own) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bytes($0) } }, far = bytes(a.pointee.ai_addr)
        guard let i = interfaces().first(where: { $0.address == mine }) else { return nil }
        let isDirect = zip(zip(mine, far), i.mask).allSatisfy { ($0.0 ^ $0.1) & $1 == 0 } && i.mask.contains { $0 != 0 }
        return WayPort(name: i.name, kind: kinds()[i.name] ?? .unknown, isDirect: isDirect, isTailnet: TailWay.isTailnet(text(a.pointee.ai_addr)))
    }
    func now() -> [OwnPort] {
        let kinds = Self.kinds(), on = Self.connected(); var all: [String: OwnPort] = [:]
        for i in Self.interfaces() where on.contains(i.name) {
            guard let k = kinds[i.name], [.thunderbolt, .ethernet, .wifi].contains(k), i.address.count == 4 || i.text.hasPrefix("fe80:") else { continue }
            let t = i.address.count == 4 ? "\(i.text)/\(i.mask.reduce(0) { $0 + $1.nonzeroBitCount })" : String(i.text.split(separator: "%")[0])
            all[i.name, default: OwnPort(name: i.name, kind: k, addresses: [])].addresses.append(t)
        }
        return all.values.map { var p = $0; p.addresses.sort(); return p }.sorted { $0.name < $1.name }
    }
    func changes() -> AsyncStream<Void> { AsyncStream { c in let e = Ear(c); c.onTermination = { _ in e?.stop() } } }

    private struct Interface { var name: String, address: [UInt8], mask: [UInt8], text: String }
    private static func interfaces() -> [Interface] {
        var first: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&first) == 0 else { return [] }; defer { freeifaddrs(first) }
        return sequence(first: first, next: { $0?.pointee.ifa_next }).compactMap { i in
            guard let i, i.pointee.ifa_flags & UInt32(IFF_UP) != 0, let a = i.pointee.ifa_addr, [AF_INET, AF_INET6].contains(Int32(a.pointee.sa_family)) else { return nil }
            var m = i.pointee.ifa_netmask.map { mask($0, a.pointee.sa_family) } ?? []; let b = bytes(a); if m.count < b.count { m += [UInt8](repeating: 0, count: b.count - m.count) }
            return Interface(name: String(cString: i.pointee.ifa_name), address: b, mask: m, text: text(a))
        }
    }
    /// macOS keeps the number of the port inside an address that only counts on one cable.
    private static func bytes(_ a: UnsafePointer<sockaddr>) -> [UInt8] {
        if Int32(a.pointee.sa_family) == AF_INET { return a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) } } }
        // The scope goes in front, so that the same address on two cables is not taken for one.
        return a.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in var b = withUnsafeBytes(of: p.pointee.sin6_addr) { Array($0) }; if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { let n = p.pointee.sin6_scope_id; guard n != 0 else { return b }; b[2] = UInt8(truncatingIfNeeded: n >> 8); b[3] = UInt8(truncatingIfNeeded: n) }; return b }
    }
    /// A mask can be shorter than an address, and then its family is left out as well.
    private static func mask(_ a: UnsafePointer<sockaddr>, _ family: sa_family_t) -> [UInt8] {
        let from = family == sa_family_t(AF_INET) ? 4 : 8, all = Int(a.pointee.sa_len); guard all > from else { return [] }
        return Array(UnsafeRawBufferPointer(start: a, count: min(all, from + (from == 4 ? 4 : 16))).dropFirst(from))
    }
    private static func text(_ a: UnsafePointer<sockaddr>) -> String { var t = [CChar](repeating: 0, count: Int(NI_MAXHOST)); return getnameinfo(a, socklen_t(a.pointee.sa_len), &t, socklen_t(t.count), nil, 0, NI_NUMERICHOST) == 0 ? String(cString: t) : "" }
    private static func kinds() -> [String: Connection.Kind] {
        Dictionary((SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []).compactMap { i in
            guard let n = SCNetworkInterfaceGetBSDName(i) as String? else { return nil }; let h = SCNetworkInterfaceGetLocalizedDisplayName(i) as String?
            return (n, SCNetworkInterfaceGetInterfaceType(i) == kSCNetworkInterfaceTypeIEEE80211 ? .wifi : Connection.isThunderbolt(h) ? .thunderbolt : .ethernet)
        }, uniquingKeysWith: { a, _ in a })
    }
    /// A bridge stays there with its address for a moment when its cable is out. Whether something is at the other end is said here.
    private static func connected() -> Set<String> {
        guard let s = SCDynamicStoreCreate(nil, "Mac Agent Helper" as CFString, nil, nil), let all = SCDynamicStoreCopyMultiple(s, nil, ["State:/Network/Interface/.*/Link"] as CFArray) as? [String: [String: Any]] else { return [] }
        return Set(all.compactMap { k, v in v["Active"] as? Bool == true ? k.split(separator: "/").dropLast().last.map(String.init) : nil })
    }

    /// macOS's message for the whole Mac says nothing of a cable that does not lead to the internet, so these ports are listened to by themselves.
    private final class Ear: @unchecked Sendable {
        private let c: AsyncStream<Void>.Continuation; private var store: SCDynamicStore?
        init?(_ c: AsyncStream<Void>.Continuation) {
            self.c = c
            // The store holds on to this until `stop`, so a message on its way always finds it.
            var x = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: { UnsafeRawPointer(Unmanaged<Ear>.fromOpaque($0).retain().toOpaque()) }, release: { Unmanaged<Ear>.fromOpaque($0).release() }, copyDescription: nil)
            guard let s = SCDynamicStoreCreate(nil, "Mac Agent Helper" as CFString, { _, _, i in if let i { Unmanaged<Ear>.fromOpaque(i).takeUnretainedValue().c.yield() } }, &x),
                  SCDynamicStoreSetNotificationKeys(s, nil, ["State:/Network/Interface/(en|bridge)[0-9]+/(Link|IPv4)"] as CFArray) else { return nil }
            store = s; SCDynamicStoreSetDispatchQueue(s, DispatchQueue(label: "agenthelper.ports", qos: .utility))
        }
        func stop() { if let store { SCDynamicStoreSetDispatchQueue(store, nil) }; store = nil }
    }
}

/// Where ssh would go for a name, from what `ssh -G` says. nil: through another machine, or not usable.
struct SSHAddress: Equatable {
    var host: String, port: String
    init?(_ said: String) {
        var v: [Substring: String] = [:]; for l in said.split(separator: "\n") { let w = l.split(separator: " ", maxSplits: 1); if w.count == 2, v[w[0]] == nil { v[w[0]] = String(w[1]) } }
        guard v["proxyjump"].map({ $0 == "none" }) ?? true, v["proxycommand"].map({ $0 == "none" }) ?? true, let h = v["hostname"], !h.hasPrefix("-"), h.utf8.count < 200, let p = v["port"], Int(p) != nil else { return nil }
        host = h; port = p
    }
}

/// Another Mac over a Thunderbolt cable that no SSH name on the list leads through. As over Tailscale it is the owner's own SSH entry with only the address changed: the same user, the same key
/// and the identity that his known_hosts already has. One that is not known is refused, and nothing is ever written there.
struct CableWay: Hashable {
    var address: String, over: String
    static let mark = "thunderbolt/"           // no SSH name can hold a slash
    var host: String { Self.mark + address + "/" + over }
    init?(address: String, over: String) { guard Self.isCable(address), Quote.isPlainHost(over) else { return nil }; self.address = address; self.over = over }
    init?(_ host: String) {
        guard host.hasPrefix(Self.mark) else { return nil }
        let p = host.dropFirst(Self.mark.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init); guard p.count == 2 else { return nil }
        self.init(address: p[0], over: p[1])
    }
    /// A private address, or one that only counts on one cable, with this Mac's port behind it. Nothing else that another Mac says is ever called.
    static func isCable(_ a: String) -> Bool {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, a, &four) == 1 { let b = withUnsafeBytes(of: four) { Array($0) }; return b[0] == 10 || b[0] == 192 && b[1] == 168 || b[0] == 172 && 16...31 ~= b[1] }
        let p = a.split(separator: "%", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 2, p[1].wholeMatch(of: #/(en|bridge)[0-9]{1,3}/#) != nil, inet_pton(AF_INET6, p[0], &six) == 1 else { return false }
        return withUnsafeBytes(of: six) { $0[0] == 0xfe && $0[1] & 0xc0 == 0x80 }
    }
    func options(alias: String) -> [String] { ["-o", "HostName=\(address.replacing("%", with: "%%"))", "-o", "HostKeyAlias=\(alias)", "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no", "-o", "ProxyCommand=none"] }

    /// What the other Mac is asked over the way that works: the addresses of its own Thunderbolt ports that have a cable in. An older Mac Agent Helper there can answer too.
    static let ask = PeerScripts.cable
    /// The ways that its answer and this Mac's own ports make together: an address on the same network of the same cable, then the one that every Mac gives itself on a cable. Four at most.
    static func ways(_ said: String, own: [OwnPort], over: String) -> [CableWay] {
        let far = said.split(separator: "\n").filter { $0.hasPrefix("CABLE ") }.flatMap { $0.split(separator: " ").dropFirst().map(String.init) }.prefix(16), ports = own.filter { $0.kind == .thunderbolt }
        func bits(_ a: String) -> UInt32? { var f = in_addr(); return inet_pton(AF_INET, a, &f) == 1 ? UInt32(bigEndian: f.s_addr) : nil }
        var all: [CableWay] = []
        for p in ports { for a in p.addresses {
            let s = a.split(separator: "/").map(String.init); guard s.count == 2, let mine = bits(s[0]), let n = Int(s[1]), 1...30 ~= n else { continue }
            for f in far { if let b = bits(f), b != mine, (b ^ mine) >> UInt32(32 - n) == 0, let w = CableWay(address: f, over: over) { all.append(w) } }
        } }
        for p in ports where p.addresses.contains(where: { $0.hasPrefix("fe80:") }) { for f in far where !p.addresses.contains(f) { if let w = CableWay(address: f + "%" + p.name, over: over) { all.append(w) } } }
        return Array(all.prefix(4))
    }
}

/// The owner's own SSH entry with another address: over Tailscale, or over a cable the two Macs found.
enum OtherWay {
    static func over(_ host: String) -> String? { TailWay(host)?.over ?? CableWay(host)?.over }
    static func options(_ host: String, alias: String) -> [String] { TailWay(host)?.options(alias: alias) ?? CableWay(host)?.options(alias: alias) ?? [] }
}

/// What kind of port the other Mac has a connection on, asked over that very connection.
enum FarPort {
    static let ask = PeerScripts.port
    static func kind(_ said: String) -> Connection.Kind? {
        func v(_ k: String) -> String? { said.split(separator: "\n").first { $0.hasPrefix(k + " ") }.map { String($0.dropFirst(k.count + 1)) } }
        guard v("PORT") != nil, let name = v("NAME") else { return nil }
        return Connection.isThunderbolt(name) ? .thunderbolt : v("TYPE") == "WiFi" || name == "Wi-Fi" ? .wifi : .ethernet
    }
}
