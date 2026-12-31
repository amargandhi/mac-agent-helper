import Foundation
import Darwin
@testable import HelperCore
@testable import LinkKit

/// A clock the tests move by hand. Shared by every simulated Mac in one world.
final class Clock: @unchecked Sendable {
    private let lock = NSLock(); private var t: Date
    init(_ t: Date = Date(timeIntervalSince1970: 1_800_000_000)) { self.t = t }
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}

/// Some Macs that share one temporary cards folder. Each has its own temporary home, database, ~/.ssh and /etc/ssh.
/// Nothing here touches the real home, iCloud, ~/.ssh or /etc/ssh.
final class World: @unchecked Sendable {
    let root: URL, cards: URL, clock = Clock()
    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "linkkit-" + UUID().uuidString.prefix(8))
        cards = root.appending(path: "iCloud/Mac Agent Helper/Macs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    static let gate = "/Applications/Mac Agent Helper.app/Contents/MacOS/agentbar"

    func mac(_ name: String, uuid: String = UUID().uuidString, port: UInt16 = Listener.open.port, folder: String? = nil, extra: [String] = [], tweak: (inout LinkEngine.Setup) -> Void = { _ in }) async throws -> Mac {
        let home = root.appending(path: folder ?? name), etc = home.appending(path: "etc-ssh")
        try FileManager.default.createDirectory(at: etc, withIntermediateDirectories: true)
        try keygen(etc.appending(path: "ssh_host_ed25519_key").path)
        let config = try ConfigStore(url: home.appending(path: "config.json"), title: name)
        let db = try Database(path: home.appending(path: "helper.sqlite").path)
        var s = LinkEngine.Setup()
        s.cards = cards; s.folder = home.appending(path: "data/link"); s.authorizedKeys = home.appending(path: "ssh/authorized_keys"); s.hostKeys = etc
        s.iCloudRoot = nil; s.sshPort = port; s.loginTimeout = 0.5; s.tailscale = false
        s.here = LinkHere(uuid: uuid, title: name, modelCode: "Mac16,10", user: "owner")
        s.hosts = [Text.slug(name) + ".local", "192.168.1.\(Int.random(in: 2...250))"]; s.extraNames = extra
        s.agentbar = Self.gate; s.appVersion = "1.0"
        let c = clock; s.clock = { c.now }
        tweak(&s)
        return Mac(name: name, uuid: uuid, home: home, setup: s, db: db, engine: LinkEngine(HelperContext(config: config, db: db), setup: s))
    }

    /// Every Mac takes `times` rounds in turn, so each has read the others' newest cards. With `approve`, each Mac then allows every Mac
    /// waiting there, as the owner would once on each, and they take `times` rounds more.
    func rounds(_ macs: [Mac], times: Int = 2, approve: Bool = true) async -> [String: [LinkEvent]] {
        var o: [String: [LinkEvent]] = [:]
        for _ in 0..<times { for m in macs { o[m.name, default: []] += await m.engine.round(listed: []) } }
        guard approve else { return o }
        var allowed = false
        for m in macs {
            for w in await m.engine.status().macs where w.isWaiting && macs.contains(where: { $0.uuid == w.id }) { try? await m.engine.readd(w.id); allowed = true }
        }
        if allowed { for _ in 0..<times { for m in macs { o[m.name, default: []] += await m.engine.round(listed: []) } } }
        return o
    }
}

struct Mac {
    let name: String, uuid: String, home: URL, setup: LinkEngine.Setup, db: Database, engine: LinkEngine
    var authorizedKeys: URL { setup.authorizedKeys }
    var card: URL { setup.cards.appending(path: uuid + ".json") }
    func keys() -> String { (try? String(contentsOf: authorizedKeys, encoding: .utf8)) ?? "" }
    /// The Macs whose app key is in this Mac's authorized_keys.
    func lets(in other: Mac) -> Bool { keys().contains("peer-gate \(other.uuid)\",restrict ") }
    func state(of other: Mac) async -> LinkMac.State? { await engine.status().macs.first { $0.id == other.uuid }?.state }
}

func keygen(_ path: String) throws {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen"); p.arguments = ["-t", "ed25519", "-N", "", "-q", "-f", path, "-C", "fixture"]
    try p.run(); p.waitUntilExit(); guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
}

/// A local TCP listener on an ephemeral port of 127.0.0.1.
final class Listener: @unchecked Sendable {
    let fd: Int32, port: UInt16
    /// One that accepts and closes every connection, for the whole test run: Remote Login "on".
    static let open = Listener(backlog: 64, accepts: true)!
    init?(backlog: Int32, accepts: Bool) {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return nil }
        var one: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET); a.sin_port = 0; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        guard withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0, listen(fd, backlog) == 0 else { close(fd); return nil }
        var b = sockaddr_in(), l = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &b) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &l) } }
        self.fd = fd; port = UInt16(bigEndian: b.sin_port)
        if accepts { Thread.detachNewThread { while true { let c = accept(fd, nil, nil); if c >= 0 { close(c) } else if errno != EINTR { return } } } }
    }
    func stop() { close(fd) }
    /// A port nothing listens on: bound for a moment, then let go.
    static func closedPort() -> UInt16 {
        let l = Listener(backlog: 1, accepts: false)!; let p = l.port; l.stop(); return p
    }
    /// Connects once and keeps the connection, so a backlog of one is full.
    func fill() -> Int32 {
        let c = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(c, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        return c
    }
}
