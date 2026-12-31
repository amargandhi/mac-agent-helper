import Darwin
import Foundation
import HelperCore

/// One port on 127.0.0.1. Each app has its own, so its connections can be told apart. The desktop apps share one, which macOS sends them to.
final class Listener: @unchecked Sendable {
    let port: UInt16, app: VPNApp?
    struct Check: Sendable { var host: String, force = false, bundle: String? = nil }
    private let gate: Gate, only: Check?, dial: Dial, mine: @Sendable (Socket) -> Bool, asker: @Sendable (Socket) -> String?
    private let queue = DispatchQueue(label: "AgentHelper.vpn.accept"), closed = DispatchGroup(), lock = NSLock()
    private var source: DispatchSourceRead?, clients: [ObjectIdentifier: Socket] = [:], stopped = false, full = false, went: VPNRoute?
    static let most = 400
    /// Seconds that a connection waits for a place in the VPN.
    private let patience: Double
    private let task: Bool
    private var taskListener: Listener?

    /// `only`: a check, for this one site and never counted. With `force` it goes through the VPN whatever was chosen. `mine`: whether the program at the other end belongs to this user.
    init(port: UInt16, app: VPNApp?, gate: Gate, only: Check? = nil, task: Bool = false, dial: @escaping Dial = { try Socket.dial($0) }, patience: Double = 30, mine: @escaping @Sendable (Socket) -> Bool = { $0.isFromThisUser }, asker: @escaping @Sendable (Socket) -> String? = { $0.program.flatMap(Asker.bundle) }) throws {
        self.task = task
        let (socket, bound) = try Socket.listener(port)
        guard fcntl(socket.fd, F_SETFL, O_NONBLOCK) == 0 else { throw ProxyError.unavailable }
        self.port = bound; self.app = app; self.gate = gate; self.only = only; self.dial = dial; self.patience = patience; self.mine = mine; self.asker = asker
        let s = DispatchSource.makeReadSource(fileDescriptor: socket.fd, queue: queue); source = s
        s.setEventHandler { [weak self, weak socket] in if let socket { self?.accept(socket) } }
        var held: Socket? = socket            // let go before anybody is told that the port is free
        closed.enter(); s.setCancelHandler { [closed] in withExtendedLifetime(held) {}; held = nil; closed.leave() }
        s.resume()
    }
    deinit { source?.cancel() }
    /// The way a check went.
    var route: VPNRoute? { lock.lock(); defer { lock.unlock() }; return went }

    func stop() {
        lock.lock(); let all = Array(clients.values), s = source, child = taskListener; stopped = true; source = nil; taskListener = nil; if full { full = false; s?.resume() }; lock.unlock()
        child?.stop()
        all.forEach { $0.interrupt() }; if let s { s.cancel(); closed.wait() }
    }
    /// One separate, same-user port per app. A task can never ask the ordinary port to go direct.
    private func taskPort() throws -> UInt16 {
        try lock.withLock {
            guard !stopped, !task, only == nil, let app else { throw ProxyError.unavailable }
            if let taskListener { return taskListener.port }
            let child = try Listener(port: 0, app: app, gate: gate, task: true, dial: dial, mine: mine)
            taskListener = child
            return child.port
        }
    }
    private func accept(_ listener: Socket) {
        guard let client = try? Socket(Darwin.accept(listener.fd, nil, nil)), fcntl(client.fd, F_SETFL, 0) == 0 else { return }
        // When it is full, the next ones wait their turn. One that is turned away might go direct.
        lock.lock(); let room = !stopped; if room { clients[ObjectIdentifier(client)] = client; if clients.count >= Self.most, !full { full = true; source?.suspend() } }; lock.unlock()
        guard room else { return }
        // A connection can last for hours. The shared queues have too few threads for that, and the rest of the helper needs them.
        let t = Thread { [self] in
            serve(client); gate.drop(client)
            lock.lock(); clients[ObjectIdentifier(client)] = nil; if full { full = false; source?.resume() }; lock.unlock()
        }
        t.stackSize = 512 * 1024; t.name = "AgentHelper.vpn"; t.start()
    }

    /// The two lines about type and origin keep a web page from loading the proxy file as a script, which would tell it the chosen websites.
    private static func answer(_ line: String, _ body: String = "", type: String = "text/plain") -> String {
        "HTTP/1.1 \(line)\r\nContent-Type: \(type)\r\nX-Content-Type-Options: nosniff\r\nCross-Origin-Resource-Policy: same-origin\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    }
    private func serve(_ client: Socket) {
        let desktop = app == nil && only == nil && !task
        // CFNetworkAgent fetches the system PAC as root. It first tries TLS on the
        // HTTP port. Close that probe immediately instead of waiting for HTTP headers.
        if desktop {
            var byte: UInt8 = 0
            guard recv(client.fd, &byte, 1, MSG_PEEK) == 1, byte != 0x16 else { return }
        }
        guard desktop || mine(client) else { return }
        let request: HTTPRequest
        do { request = try HTTPRequest(try client.header()) } catch { try? client.send(Self.answer("400 Bad Request")); return }
        let to = request.destination
        // The only shared resource is the routing list at its literal loopback URL.
        // Never accept an absolute proxy request or count a system fetch as a browser visit.
        if desktop, request.asksForThisPort, request.isPAC, to.host == "127.0.0.1", to.port == port, request.bodyLength == 0 {
            if !gate.strays.isEmpty, mine(client) { gate.came(.init(nil, asker(client))) }
            try? client.send(Self.answer("200 OK", gate.pac(port), type: "application/x-ns-proxy-autoconfig"))
            return
        }
        guard !desktop || mine(client) else { return }
        if desktop, !gate.strays.isEmpty { gate.came(.init(nil, asker(client))) }
        if request.asksForThisPort {        // somebody looking at the port itself, not asking it to connect
            if request.asksForTaskPort, to.host == "127.0.0.1", to.port == port, let p = try? taskPort() {
                try? client.send(Self.answer("200 OK", "us-task-v1 \(p)")); return
            }
            try? client.send(Self.answer("404 Not Found")); return
        }
        if task && (!request.connect || to.port != 443 || to.isThisMac || Destination.isIP(to.host)) {
            try? client.send(Self.answer("403 Forbidden", "Use HTTPS to a chosen site.\n")); return
        }
        // A check is for one site. Nothing may go round in a circle. Any other site is answered on the desktop port too, and goes direct:
        // the Claude app asks the proxy file once and hands this port to Claude Code, and to the commands that it runs, for nearly everything they do.
        guard only.map({ $0.host == to.host }) ?? true, !(to.isThisMac && gate.isOurs(to.port)) else { try? client.send(Self.answer("403 Forbidden", "This port is not for that site.\n")); return }
        let from = Gate.From(app, desktop && gate.tellsApart ? asker(client) : only?.bundle); var found: Gate.Way?, pause = 1.0; let asked = Date()
        while found == nil { do {
            let w = try gate.connect(to, from, for: client, check: only, task: task, dial: dial)
            if gate.keep(w, client: client) { found = w } else if !desktop { return }
        } catch ProxyError.full {
            // It waits for one of the others to end. Never direct, and never at the cost of another connection.
            guard waits(client, 0.2) else { return }; if desktop || Date().timeIntervalSince(asked) < patience { continue }
            record(.stopped); try? client.send(Self.answer("503 Service Unavailable", "Too many connections are open through the VPN, so this one was stopped. Close some, then try again.\n")); return
        } catch {
            if task {
                record(.stopped)
                try? client.send(Self.answer("503 Service Unavailable", "No verified US route for this site. Check MacAgentHelper vpn apps and vpn check.\n")); return
            }
            let ours = gate.matches(to, from) && gate.state.on; record(ours ? .stopped : .failed)
            if ours, desktop { guard waits(client, pause) else { return }; pause = min(15, pause * 2); continue }
            try? client.send(ours ? Self.answer("503 Service Unavailable", "The VPN is not connected, so this connection was stopped. Run: MacAgentHelper vpn show\n") : Self.answer("502 Bad Gateway", "That site did not answer.\n")); return
        } }
        guard let way = found else { return }; record(way.route)
        do { if request.connect { try client.send("HTTP/1.1 200 Connection Established\r\n\r\n") } else { try way.socket.send(request.forwarded) } } catch { return }
        var first = true
        // Without CONNECT, only this request goes to that site. Another one behind it might be for a site that has to go another way.
        client.relay(to: way.socket, atMost: request.connect ? nil : request.bodyLength, hush: desktop && way.route == .vpn) { n in
            guard only == nil else { return }
            gate.note(from, to, way.route, bytes: n, first: first, round: way.round); first = false
        }
        way.socket.interrupt(); gate.rise(client)
        if first, only == nil, way.route == .vpn { gate.changed(); if desktop { while waits(client, 60) {} } }           // nothing came back: look whether the VPN still works
        client.interrupt()
    }
    /// Apple's own networking goes direct as soon as a proxy named in a proxy file refuses or hangs up, so a desktop app's chosen connection is kept waiting instead. It goes on when there is a way again. False when the app has given up.
    private func waits(_ client: Socket, _ seconds: Double) -> Bool {
        let start = Date(), end = start + seconds, up = gate.state.health == .up; var b: UInt8 = 0
        while Date() < end {
            lock.lock(); let over = stopped; lock.unlock()
            let n = recv(client.fd, &b, 1, MSG_PEEK | MSG_DONTWAIT)
            if over || n == 0 || n < 0 && ![EAGAIN, EINTR].contains(errno) { return false }
            if !up, gate.state.health == .up || !gate.state.on { return true }
            usleep(Date().timeIntervalSince(start) < 2 ? 200_000 : 1_000_000)       // a VPN can be away for hours, and many can wait
        }
        return true
    }
    private func record(_ r: VPNRoute) { lock.lock(); went = r; lock.unlock() }
}

extension Socket {
    /// The program at the other end of a connection to this Mac runs as this user. macOS only shows us the sockets of our own programs, so finding it is the proof.
    var isFromThisUser: Bool { program != nil }
    /// That program. Nil: it is not this user's.
    var program: pid_t? {
        if let p = asker { return p }; asker = findProgram(); return asker
    }
    private func findProgram() -> pid_t? {
        var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
        let far = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &n) } }
        guard far == 0, a.sin_family == sa_family_t(AF_INET) else { return nil }
        let theirs = Int32(a.sin_port); n = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &n) } }) == 0 else { return nil }
        let here = Int32(a.sin_port)
        return Sockets.first { s in s.soi_proto.pri_tcp.tcpsi_ini.insi_lport == theirs && s.soi_proto.pri_tcp.tcpsi_ini.insi_fport == here }
    }
}
/// This user's TCP sockets, as macOS lists them.
enum Sockets {
    static func each(_ pid: pid_t, _ f: (socket_info) -> Bool) -> Bool {
        let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0); guard need > 0 else { return false }
        let one = MemoryLayout<proc_fdinfo>.stride; var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / one + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * one)); guard got > 0 else { return false }
        for d in fds.prefix(Int(got) / one) where d.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo(); let size = Int32(MemoryLayout<socket_fdinfo>.size)
            if proc_pidfdinfo(pid, d.proc_fd, PROC_PIDFDSOCKETINFO, &s, size) == size, f(s.psi) { return true }
        }
        return false
    }
    /// The programs that asked last. A browser makes many connections, and looking through every program for each of them is slow.
    private final class Recent: @unchecked Sendable {
        private let lock = NSLock(); private var pids: [pid_t] = []
        var now: [pid_t] { lock.lock(); defer { lock.unlock() }; return pids }
        func note(_ p: pid_t) { lock.lock(); pids = [p] + pids.filter { $0 != p }.prefix(7); lock.unlock() }
    }
    private static let recent = Recent()
    static func first(_ f: (socket_info) -> Bool) -> pid_t? {
        func has(_ p: pid_t) -> Bool { each(p) { s in s.soi_kind == SOCKINFO_TCP && f(s) } }
        // Its own socket is looked for each time, so a number that now belongs to another program is not taken for it.
        if let p = recent.now.first(where: has) ?? search(has) { recent.note(p); return p }; return nil
    }
    private static func search(_ has: (pid_t) -> Bool) -> pid_t? {
        let room = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0); guard room > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(room) / 4 + 64); let got = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * 4))
        // Newest first: an app that has just connected is usually near the end.
        return pids.prefix(max(0, Int(got) / 4)).sorted(by: >).first { $0 > 0 && has($0) }
    }
    /// Every address this process waits for connections on. Used to refuse an engine that listens where others could reach it.
    static func listening(_ pid: pid_t) -> [String] {
        var out: [String] = []
        _ = each(pid) { s in
            guard s.soi_kind == SOCKINFO_TCP, s.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { return false }
            let i = s.soi_proto.pri_tcp.tcpsi_ini, port = UInt16(truncatingIfNeeded: i.insi_lport).byteSwapped
            if i.insi_vflag & UInt8(INI_IPV4) != 0 { var a = i.insi_laddr.ina_46.i46a_addr4, b = [CChar](repeating: 0, count: 16); inet_ntop(AF_INET, &a, &b, 16); out.append(String(cString: b) + ":\(port)") }
            else { var a = i.insi_laddr.ina_6, b = [CChar](repeating: 0, count: 46); inet_ntop(AF_INET6, &a, &b, 46); out.append("[" + String(cString: b) + "]:\(port)") }
            return false
        }
        return out
    }
}
