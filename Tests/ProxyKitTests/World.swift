import Darwin
import Foundation
import HelperCore
import Testing
@testable import ProxyKit

/// A made-up place on 127.0.0.1: the internet as seen directly, or a VPN's far end. It says which address and country it is, and remembers who was asked for.
final class Place: @unchecked Sendable {
    let port: UInt16, ip: String, country: String
    private let socket: Socket, lock = NSLock(); private var names: [String] = [], logins: [String] = [], open: [Socket] = [], answers = true, silent: Set<String> = []
    init(_ ip: String, _ country: String) throws { (socket, port) = try Socket.listener(0); self.ip = ip; self.country = country
        let t = Thread { [weak self, socket] in while let c = try? Socket(accept(socket.fd, nil, nil)) { guard let self else { return }; Thread { self.serve(c) }.start() } }; t.start() }
    deinit { close() }
    func close() { socket.interrupt(); Darwin.close(dup(socket.fd)); drop() }
    /// The line goes dead: what is open breaks, and new connections get no answer.
    func drop() { lock.lock(); let o = open; open = []; answers = false; lock.unlock(); o.forEach { $0.interrupt() } }
    func comeBack() { lock.lock(); answers = true; lock.unlock() }
    /// These sites are away, though the line is fine.
    func mute(_ names: Set<String>) { lock.lock(); silent = names; lock.unlock() }
    var asked: [String] { lock.lock(); defer { lock.unlock() }; return names }
    var login: String? { lock.lock(); defer { lock.unlock() }; return logins.last }
    func forget() { lock.lock(); names = []; lock.unlock() }
    /// A connection that came here without a proxy between.
    func note(_ name: String) { lock.lock(); names.append(name); lock.unlock() }
    private func serve(_ c: Socket) {
        lock.lock(); let on = answers; if on { open.append(c) }; lock.unlock(); guard on else { return }
        while let h = try? c.header() {
            let first = h.components(separatedBy: "\r\n")[0].split(separator: " ").map(String.init); guard first.count == 3 else { return }
            if let l = h.components(separatedBy: "\r\n").first(where: { $0.hasPrefix("Proxy-Authorization") }) { lock.lock(); logins.append(l); lock.unlock() }
            if first[0] == "CONNECT" { lock.lock(); names.append(first[1]); let off = silent.contains(String(first[1].prefix { $0 != ":" })); lock.unlock(); if off { try? c.send("HTTP/1.1 502 Bad Gateway\r\n\r\n"); return }; try? c.send("HTTP/1.1 200 OK\r\n\r\n"); continue }
            let body = "ip=\(ip)\nloc=\(country)\n"; try? c.send("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
            if first[1].hasPrefix("/close") { c.interrupt(); return }
        }
        lock.lock(); open.removeAll { $0 === c }; lock.unlock()          // so that it closes, as a site does
    }
}
actor FakeDesktop: DesktopProxying {
    var events: [String] = [], broken = false, urls: [URL] = [], open: [Bool] = []
    func fail(_ yes: Bool = true) { broken = yes }
    /// As on a real Mac: a change needs an administrator's yes in macOS's own window. `says`: what the person answers there.
    var locked = false, says = true, asked = 0
    func lock(says: Bool = true) { locked = true; self.says = says }
    nonisolated(unsafe) var told: Bool?
    nonisolated func isTold(_ pac: String) -> Bool? { told }
    var isAsking = false, thinks = false
    func think(_ yes: Bool) { thinks = yes }
    func asked(for pac: String?) async throws -> any DesktopProxying { isAsking = true; while thinks { try? await Task.sleep(for: .milliseconds(20)) }; isAsking = false; return self }
    /// `open`: whether the port named was already answering, and the one named before it still.
    func install(_ pac: String, ask: Bool) async throws -> VPNReport.Desktop { if locked { if !ask { return .init(left: [.init("Wi-Fi", "Needs permission. Open Network settings.")]) }; if !says { throw ProxyError.turnedDown }; asked += 1 }; if broken { throw Failure(.failed, "macOS said no.") }; let u = URL(string: pac)!; events.append("on")
        open.append([u, urls.last ?? u].allSatisfy { (try? Socket.dial(Destination("127.0.0.1", UInt16($0.port!)))) != nil }); urls.append(u) 
        return .init(on: ["Wi-Fi"], left: [.init("Ethernet", "Already uses a proxy. Left unchanged.")]) }
    func restore(ask: Bool) async throws { if locked, events.last == "on" { if !ask || !says { throw ProxyError.turnedDown }; asked += 1 }; if broken, events.last == "on" { throw Failure(.failed, "macOS said no.") }; if events.last == "on" { events.append("off") } }
}
final class FakeNet: NetWatching, @unchecked Sendable {
    private let lock = NSLock(); private var tell: (@Sendable (Bool) -> Void)?, at = "192.0.2.10", looks = 0
    func start(_ f: @escaping @Sendable (Bool) -> Void) { lock.lock(); tell = f; lock.unlock() }
    func stop() { lock.lock(); tell = nil; lock.unlock() }
    var place: String { lock.lock(); defer { lock.unlock() }; looks += 1; return at }
    var looked: Int { lock.lock(); defer { lock.unlock() }; return looks }
    func now(_ place: String, woke: Bool = false) { lock.lock(); at = place; let f = tell; lock.unlock(); f?(woke) }
}
final class FakeKeys: KeyKeeping, @unchecked Sendable {
    private let lock = NSLock(); private var all: [String: Data] = [:]
    func save(_ d: Data, as name: String) throws { lock.lock(); all[name] = d; lock.unlock() }
    func replace(_ d: Data, as name: String) throws { _ = try load(name); try save(d, as: name) }
    func load(_ name: String) throws -> Data { lock.lock(); defer { lock.unlock() }; guard let d = all[name] else { throw Failure(.notFound, "No key.") }; return d }
    func has(_ name: String) -> Bool { (try? load(name)) != nil }
    func remove(_ name: String) { lock.lock(); all[name] = nil; lock.unlock() }
    var names: [String] { lock.lock(); defer { lock.unlock() }; return Array(all.keys) }
}

/// A helper's VPN with a made-up internet and a made-up far end. It never touches this Mac's settings or the real internet.
final class World {
    let folder: URL, direct: Place, far: Place, desktop = FakeDesktop(), net = FakeNet(), keys = FakeKeys(), context: HelperContext, base: Int
    private(set) var vpn: ProxyEngine
    var parts: ProxyEngine.Parts
    init(country: String = "NL", engine: EngineBuild = EngineBuild(folder: URL(fileURLWithPath: "/nowhere"), engineSum: nil, rulesSum: nil, codeSum: nil, tested: true), _ change: (inout ProxyConfig) -> Void = { _ in }) async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "vpn-test-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        direct = try Place("198.51.100.1", "GB"); far = try Place("203.0.113.9", country); base = try Self.ports()
        let d = direct, sites = CheckSites(exit: ["api.openai.com", "api.anthropic.com"].map { URL(string: "http://\($0):443/close")! }, own: URL(string: "http://127.0.0.1:\(d.port)/close")!, vendor: { v in URL(string: "http://\(v.sites[0]):443/close")! })
        let store = try ConfigStore(url: folder.appending(path: "config.json"))
        try await store.update { [base, far] in $0.proxy.kind = "http"; $0.proxy.endpoint = "127.0.0.1:\(far.port)"; $0.proxy.localPort = base; $0.proxy.by = "apps"; $0.proxy.apps = ["codex", "claude"]; $0.proxy.domains = VPNVendor.openai.sites + VPNVendor.anthropic.sites; change(&$0.proxy) }
        context = HelperContext(config: store, db: try Database(path: folder.appending(path: "db.sqlite").path))
        parts = ProxyEngine.Parts(keys: Keys(keeper: keys), desktop: desktop, engine: engine, sites: sites, journal: ChildJournal(file: folder.appending(path: "program.json")),
                                  dial: { t in if t.host == "127.0.0.1" { return try Socket.dial(t) }; d.note("\(t.host):\(t.port)"); return try Socket.dial(Destination("127.0.0.1", d.port)) })
        parts.open = OpenApps(all: { [] }, isOpen: { _ in true }); parts.lastHere = { nil }          // never the apps of the Mac that tests
        parts.finder = AppFinder(folders: [], commands: []); parts.net = net; parts.calm = 0.2; parts.spacing = 1; parts.tidy = 0
        vpn = ProxyEngine(context, parts: parts)
        _ = await vpn.start()
    }
    /// The helper ends without a chance to tidy up, and a new one starts.
    func restart() async -> ProxyStatus { await restart {} }
    func restart(_ meanwhile: () throws -> Void) async rethrows -> ProxyStatus { let old = vpn; vpn = ProxyEngine(context, parts: parts); await old.abandon(); try meanwhile(); return await vpn.start() }
    func end() async { _ = await vpn.stop(); direct.close(); far.close(); try? FileManager.default.removeItem(at: folder) }
    var report: VPNReport { get async { await vpn.status(check: false).vpn! } }
    func on() async throws -> VPNReport { try await vpn.set(on: true).vpn! }
    func port(_ a: VPNApp?) -> UInt16 { UInt16(a.map { $0.port(from: base)! } ?? base) }

    private static let turn = NSLock(); nonisolated(unsafe) private static var next = Int.random(in: 20_000...50_000)
    private static func ports() throws -> Int { turn.lock(); defer { turn.unlock() }
        while true { next += 8; if (0..<5).allSatisfy({ (try? Socket.listener(UInt16(next + $0))) != nil }) { return next } } }
    func until(_ s: Double = 8, _ f: () async -> Bool) async -> Bool { let end = Date() + s; while Date() < end { if await f() { return true }; try? await Task.sleep(for: .milliseconds(50)) }; return await f() }
}
/// An app that asks its proxy for a site.
struct Visit { let socket: Socket, status: String
    init(_ port: UInt16, _ site: String) throws { socket = try Socket.dial(Destination("127.0.0.1", port)); try socket.send("CONNECT \(site) HTTP/1.1\r\nHost: \(site)\r\n\r\n"); status = String(try socket.header().dropFirst(9).prefix(3)) }
    /// The address the site saw.
    func ask() -> String? { guard status == "200", (try? socket.send("GET / HTTP/1.1\r\nHost: x\r\n\r\n")) != nil, (try? socket.header()) != nil, let b = try? socket.read(6) else { return nil }
        var s = String(decoding: b, as: UTF8.self); while !s.hasSuffix("\n"), let c = try? socket.read(1) { s += String(decoding: c, as: UTF8.self) }
        while let c = try? socket.read(1), c != [10] {}; return s.dropFirst(3).trimmingCharacters(in: .newlines) }
}
