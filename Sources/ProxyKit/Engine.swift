import CryptoKit
import Darwin
import Foundation
import HelperCore
import Security

/// The WireGuard program that comes with the app, and the macOS sandbox rules it runs under. Its source is in Engine/tunnel, and how to talk to it in Engine/tunnel/USE.md.
struct EngineBuild: Sendable {
    var folder: URL, engineSum: String?, rulesSum: String?, codeSum: String?         // Contents/Resources/engine in the app. SHA-256 of the only two files that may be used, and macOS's own hash of the program's code
    var tested: Bool                                                                 // VPNFileKind.tested, except in tests
    /// The sandbox only knows real paths, without links.
    var file: URL { (realpath(folder.path, nil).map { p in defer { free(p) }; return URL(fileURLWithPath: String(cString: p)) } ?? folder).appending(path: "engine") }
    static let bundled = EngineBuild(folder: (Bundle.main.executableURL ?? URL(fileURLWithPath: "/")).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/engine"), engineSum: EngineSum.engine, rulesSum: EngineSum.rules, codeSum: EngineSum.code, tested: VPNFileKind.tested)

    var report: VPNReport.Engine {
        guard tested else { return .init("switched_off", note: VPNFileKind.off) }
        guard engineSum != nil, rulesSum != nil, codeSum != nil, FileManager.default.fileExists(atPath: file.path) else { return .init("missing", note: "The WireGuard engine is not in this version of the app, so a VPN file cannot be used yet. Nothing was downloaded.") }
        return Self.seen.isGood(self) ? .init("ready") : .init("refused", note: "The WireGuard engine is not the one this version came with, so it will not be run. Reinstall Mac Agent Helper.")
    }
    /// For showing only, which happens every few seconds: both files are read again when one of them has changed. A start always reads them.
    static let seen = Seen()
    final class Seen: @unchecked Sendable {
        private let lock = NSLock(); private var last: (key: String, good: Bool)?, reads = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return reads }
        func isGood(_ b: EngineBuild) -> Bool {
            let key = ([b.engineSum ?? "", b.rulesSum ?? ""] + [b.file, b.folder.appending(path: "engine.sb")].map { f in
                var s = stat(); return stat(f.path, &s) == 0 ? "\(f.path) \(s.st_dev) \(s.st_ino) \(s.st_size) \(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec)" : UUID().uuidString }).joined(separator: "|")
            lock.lock(); defer { lock.unlock() }; if let l = last, l.key == key { return l.good }
            reads += 1; let good = b.rules != nil; last = (key, good); return good
        }
    }
    /// The sandbox rules, once both files are exactly the ones this helper was built with. Nothing starts without them, so nothing starts while the switch is off.
    var rules: String? { !tested || checked(file, engineSum) == nil ? nil : checked(folder.appending(path: "engine.sb"), rulesSum).map { String(decoding: $0, as: UTF8.self) } }
    private func checked(_ f: URL, _ sum: String?) -> Data? { (try? Data(contentsOf: f)).flatMap { Self.sum($0) == sum ? $0 : nil } }
    /// The program that is running now is the one we came with. The file could have been changed after it was looked at, and before it was started.
    func isRunning(_ pid: pid_t) -> Bool {
        var at = [CChar](repeating: 0, count: 4096), code: SecCode?, rule: SecRequirement?
        for _ in 0..<300 where proc_pidpath(pid, &at, 4096) <= 0 || String(cString: at) != file.path { usleep(10_000) }         // the sandbox starts it in its own place
        guard String(cString: at) == file.path, let codeSum, SecRequirementCreateWithString("cdhash H\"\(codeSum)\"" as CFString, [], &rule) == errSecSuccess, let rule,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess
    }
    static func codeSum(_ f: URL) -> String? {
        var c: SecStaticCode?, i: CFDictionary?
        guard SecStaticCodeCreateWithPath(f as CFURL, [], &c) == errSecSuccess, let c, SecCodeCopySigningInformation(c, [], &i) == errSecSuccess else { return nil }
        return ((i as? [CFString: Any])?[kSecCodeInfoUnique] as? Data)?.map { String(format: "%02x", $0) }.joined()
    }
    static func sum(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
}

/// Everything we say to the engine. If USE.md changes, only this changes.
enum EngineTalk {
    /// The engine's own numbers for its files: settings, words, our requests, and the one connection it may use.
    static let settings: Int32 = 0, words: Int32 = 1, requests: Int32 = 3, server: Int32 = 4
    static let ready = "ready", refused = "refused settings", quiet = "server not answering"      // the last is for display only: the engine alone decides that the tunnel is lost, and then it ends

    /// Sent once, down a pipe that is then closed. Never in an argument, a variable or a file.
    static func settings(_ f: WireGuardFile, at server: Destination, hosts: [String]) throws -> Data {
        guard let key = Data(base64Encoded: f.privateKey), let peer = Data(base64Encoded: f.publicKey), key.count == 32, peer.count == 32 else { throw ProxyError.invalidFile }
        let mine = f.ownAddresses, dns = f.usableDNS.prefix(2)
        guard !mine.isEmpty, !dns.isEmpty, (1...32).contains(hosts.count) else { throw ProxyError.invalidFile }
        // A router forgets a quiet connection, and a slow reply with it, unless something is sent now and then. So never off, whatever the file says.
        let keep = f.keepAlive.flatMap { $0 > 0 ? $0 : nil } ?? 25, words = [server.authority, mine.joined(separator: ","), dns.joined(separator: ","), hosts.joined(separator: ","), "\(f.mtu.map { min($0, 1420) } ?? 0)", "\(min(120, max(10, keep)))"]
        var d = key + peer
        if let encoded = f.presharedKey {
            guard var shared = Data(base64Encoded: encoded), shared.count == 32 else { throw ProxyError.invalidFile }
            defer { shared.resetBytes(in: 0..<shared.count) }
            // NUL cannot start a numeric address. An older engine must refuse this frame.
            d.append(0); d.append(shared); d.append(0)
        }
        d.append(contentsOf: words.joined(separator: " ").utf8)
        guard d.count <= 4096 else { throw ProxyError.invalidFile }
        return d
    }
    /// The makers' sites with everything under them, and the two pages the checks use. Nil: a name the engine would not take.
    static func rules(_ sites: [String]) -> [String]? {
        let own = VPNVendor.allCases.compactMap { $0.mirror?.host() }, names = Array(Set(sites.map { $0.lowercased() })).sorted()
        let all = names.map { "." + $0 } + own.filter { h in !names.contains { h == $0 || h.hasSuffix("." + $0) } }
        return all.count <= 32 && names.allSatisfy { $0.wholeMatch(of: #/([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}/#) != nil && !$0.hasSuffix(".local") && !$0.hasSuffix(".localhost") } ? all : nil
    }
}

/// Our end of the engine's one socket. Each connection is a new pair of private sockets, of which the engine gets one. It never opens or listens for anything.
final class EngineLink: @unchecked Sendable {
    private let channel: Socket, lock = NSLock()
    init(_ channel: Socket) { self.channel = channel }
    func open(_ t: Destination) throws -> Socket {
        let name = Array(t.host.utf8); guard t.port == 443, (1...253).contains(name.count) else { throw ProxyError.unavailable }
        let (mine, theirs) = try Socket.pair(); try mine.send([UInt8(name.count)] + name); mine.wait(12)       // it gives itself 9 seconds
        try pass(theirs); let reply = try withExtendedLifetime(theirs) { try mine.read(1) }; guard reply == [0] else { throw ProxyError.unavailable }
        mine.wait(8); return mine
    }
    func close() { channel.interrupt() }
    private func pass(_ s: Socket) throws {
        lock.lock(); defer { lock.unlock() }
        var rights = [UInt32(16), UInt32(SOL_SOCKET), UInt32(SCM_RIGHTS), UInt32(s.fd)], tag: UInt8 = 1       // one file number, laid out as CMSG_LEN(4) and CMSG_SPACE(4)
        guard MemoryLayout<cmsghdr>.size == 12 else { throw ProxyError.unavailable }
        let sent = withUnsafeMutablePointer(to: &tag) { b in
            var io = iovec(iov_base: b, iov_len: 1)
            return withUnsafeMutablePointer(to: &io) { i in rights.withUnsafeMutableBytes { r in
                var m = msghdr(); m.msg_iov = i; m.msg_iovlen = 1; m.msg_control = r.baseAddress; m.msg_controllen = socklen_t(r.count)
                var n: Int; repeat { n = sendmsg(channel.fd, &m, 0) } while n < 0 && errno == EINTR; return n
            } }
        }
        guard sent == 1 else { throw ProxyError.unavailable }
    }
}
extension Socket {
    static func pair() throws -> (Socket, Socket) { var f: [Int32] = [-1, -1]; guard socketpair(AF_UNIX, SOCK_STREAM, 0, &f) == 0 else { throw ProxyError.unavailable }; return (try Socket(f[0]), try Socket(f[1])) }
    /// UDP to one address and no other. Whoever holds it can reach nothing else with it.
    static func udp(to d: Destination) throws -> Socket {
        var hints = addrinfo(), head: UnsafeMutablePointer<addrinfo>?; hints.ai_socktype = SOCK_DGRAM; hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        guard getaddrinfo(d.host, String(d.port), &hints, &head) == 0, let a = head?.pointee else { throw ProxyError.unavailable }; defer { freeaddrinfo(head) }
        let s = try Socket(Darwin.socket(a.ai_family, SOCK_DGRAM, IPPROTO_UDP)); guard Darwin.connect(s.fd, a.ai_addr, a.ai_addrlen) == 0 else { throw ProxyError.unavailable }; return s
    }
    func waitForever() { wait(0) }
    func wait(_ seconds: Int) { var t = timeval(tv_sec: seconds, tv_usec: 0); for o in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(fd, SOL_SOCKET, o, &t, socklen_t(MemoryLayout<timeval>.size)) } }
}

extension ChildExit {
    static func wireguard(_ build: EngineBuild, sites: [String], journal: ChildJournal, pace: Double = 1, key: @escaping @Sendable () throws -> WireGuardFile) -> ChildExit {
        ChildExit(journal: journal, places: 32, pace: pace) {
            // Looked at before every start, because a file can be changed at any time.
            guard let box = build.rules else { throw Failure(.notMet, build.report.note ?? "The WireGuard engine is missing.") }
            guard let hosts = EngineTalk.rules(sites) else { throw Failure(.notMet, "One of the sites cannot be used with a WireGuard file.", fix: "MacAgentHelper vpn configure --domains …") }
            let file = try key(), server = try Destination(try address(file.server), file.port), heard = Words(), settings = try Pipe2(), words = try Pipe2()
            let (mine, theirs) = try Socket.pair(), way = try Socket.udp(to: server), link = EngineLink(mine); theirs.waitForever(); way.waitForever()
            return Start(path: "/usr/bin/sandbox-exec", arguments: ["-D", "ENGINE=\(build.file.path)", "-p", box, build.file.path], environment: [:],
                         files: [EngineTalk.settings: settings.read, EngineTalk.words: words.write, EngineTalk.requests: theirs.fd, EngineTalk.server: way.fd],
                         started: { child in
                             withExtendedLifetime((theirs, way)) {}; settings.closeRead(); words.closeWrite(); heard.listen(words)
                             // Before it is given the key.
                             guard build.isRunning(child.pid) else { throw Failure(.notMet, "The WireGuard engine is not the one this version came with, so it was stopped.", fix: "Reinstall Mac Agent Helper.") }
                             var d = try EngineTalk.settings(file, at: server, hosts: hosts); defer { d.resetBytes(in: 0..<d.count) }
                             try settings.send(d)
                         }, isReady: { heard.last == EngineTalk.ready || heard.last == EngineTalk.quiet }, connect: { let s = try link.open($0); heard.worked(); return s }, stop: { link.close() },
                         refusal: { heard.refused ? Failure(.usage, "The WireGuard engine did not accept this file.", fix: "Download it from your VPN provider again, then choose it in the main window → VPN.") : nil }, lost: { heard.last == EngineTalk.quiet })
        }
    }
    /// The engine never looks up its server, so that is done here, at each start. A wrong answer cannot pose as the server: it does not have the server's key.
    private static func address(_ host: String) throws -> String {
        if Destination.isIP(host) { return Destination.plain(host) }
        var hints = addrinfo(), head: UnsafeMutablePointer<addrinfo>?; hints.ai_socktype = SOCK_DGRAM; hints.ai_family = AF_UNSPEC; hints.ai_flags = AI_ADDRCONFIG
        guard getaddrinfo(host, nil, &hints, &head) == 0, let first = head else { throw ProxyError.unavailable }; defer { freeaddrinfo(first) }
        var b = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &b, socklen_t(b.count), nil, 0, NI_NUMERICHOST) == 0 else { throw ProxyError.unavailable }
        let s = String(cString: b); guard Destination.isIP(s) else { throw ProxyError.unavailable }; return Destination.plain(s)
    }
}

/// The engine's fixed words, one on each line. Anything else it says is dropped and never logged.
final class Words: @unchecked Sendable {
    private let lock = NSLock(); private var word = "", no = false
    var last: String { lock.lock(); defer { lock.unlock() }; return word }
    func worked() { lock.lock(); if word == EngineTalk.quiet { word = EngineTalk.ready }; lock.unlock() }
    var refused: Bool { lock.lock(); defer { lock.unlock() }; return no }
    func listen(_ p: Pipe2) {
        let t = Thread { [weak self] in
            var line = [UInt8](), b = [UInt8](repeating: 0, count: 256)
            while true {
                let n = Darwin.read(p.read, &b, b.count); if n < 0, errno == EINTR { continue }; guard n > 0 else { break }
                for c in b.prefix(n) { if c == 10 { self?.set(String(decoding: line, as: UTF8.self)); line = [] } else if line.count < 40 { line.append(c) } }
            }
            self?.set("")
        }
        t.stackSize = 128 * 1024; t.start()
    }
    private func set(_ s: String) { lock.lock(); word = s; if s == EngineTalk.refused { no = true }; lock.unlock() }
}
/// A pipe whose ends are closed on their own, and never passed on by accident.
final class Pipe2: @unchecked Sendable {
    private(set) var read: Int32, write: Int32
    init() throws { var p: [Int32] = [0, 0]; guard pipe(&p) == 0 else { throw ProxyError.unavailable }; (read, write) = (p[0], p[1]); p.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }; _ = fcntl(write, F_SETNOSIGPIPE, 1) }
    deinit { closeRead(); closeWrite() }
    func closeRead() { if read >= 0 { close(read); read = -1 } }
    func closeWrite() { if write >= 0 { close(write); write = -1 } }
    func send(_ d: Data) throws {
        defer { closeWrite() }; _ = fcntl(write, F_SETFL, O_NONBLOCK)       // 64 KB fit, and a program that does not read must not hold us up
        guard d.withUnsafeBytes({ Darwin.write(write, $0.baseAddress!, d.count) }) == d.count else { throw ProxyError.unavailable }
    }
}
