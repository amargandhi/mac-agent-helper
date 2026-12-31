import Darwin
import Foundation
import HelperCore
import Synchronization

typealias Dial = @Sendable (Destination) throws -> Socket

/// How a chosen connection leaves this Mac. The gate knows nothing else about the kind of VPN.
protocol VPNExit: AnyObject, Sendable {
    /// `moved`: ready, ended or broken. Look at `fault` and `ready` again.
    func start(_ moved: @escaping @Sendable () -> Void)
    func stop()
    var ready: Bool { get }
    /// What only a person or a new version can put right.
    var fault: Failure? { get }
    /// The VPN itself does not answer, whatever happened to one site.
    var lost: Bool { get }
    /// How many connections it can carry at once. Nil: as many as come.
    var places: Int? { get }
    func connect(_ t: Destination) throws -> Socket
    /// The Mac woke up or its network changed: open the way afresh.
    func refresh()
}

/// `server`: the one it was first chosen for, host:port. It is never sent to another. nil: not chosen yet.
struct Login: Codable, Sendable, Equatable { var user: String, password: String, server: String? = nil }

/// Asks a proxy server for one connection.
enum Ask {
    static func http(_ s: Socket, _ t: Destination, _ login: Login?) throws {
        let who = login.map { "Proxy-Authorization: Basic \(Data("\($0.user):\($0.password)".utf8).base64EncodedString())\r\n" } ?? ""
        try s.send("CONNECT \(t.authority) HTTP/1.1\r\nHost: \(t.authority)\r\n\(who)\r\n")
        let end = Date() + 10
        while true {
            let status = try s.header().components(separatedBy: "\r\n")[0].split(separator: " ")
            guard Date() < end, status.count >= 2, status[0].hasPrefix("HTTP/1."), let n = Int(status[1]), n != 101 else { throw ProxyError.unavailable }
            if (100..<200).contains(n) { continue }              // the real answer is still to come
            guard (200..<300).contains(n) else { throw ProxyError.turnedDown }; return
        }
    }
    /// The name is sent as it is, so it is looked up at the far end and not here.
    static func socks(_ s: Socket, _ t: Destination, _ login: Login?) throws {
        if let login {
            let user = Array(login.user.utf8), password = Array(login.password.utf8)
            guard (1...255).contains(user.count), (1...255).contains(password.count) else { throw ProxyError.invalidFile }
            try s.send([5, 1, 2]); guard try s.read(2) == [5, 2] else { throw ProxyError.unavailable }
            try s.send([1, UInt8(user.count)] + user + [UInt8(password.count)] + password); guard try s.read(2) == [1, 0] else { throw ProxyError.unavailable }
        } else { try s.send([5, 1, 0]); guard try s.read(2) == [5, 0] else { throw ProxyError.unavailable } }
        guard !Destination.isIP(t.host) else { throw ProxyError.malformed }        // only named sites are ever chosen
        try s.send([5, 1, 0, 3, UInt8(t.host.utf8.count)] + t.host.utf8 + [UInt8(t.port >> 8), UInt8(t.port & 255)])
        let r = try s.read(3); guard r[0] == 5, r[2] == 0 else { throw ProxyError.unavailable }; guard r[1] == 0 else { throw ProxyError.turnedDown }
        switch try s.read(1)[0] { case 1: _ = try s.read(6); case 4: _ = try s.read(18); case 3: _ = try s.read(Int(s.read(1)[0]) + 2); default: throw ProxyError.malformed }
    }
}

/// A proxy server the owner already has.
final class ServerExit: VPNExit, @unchecked Sendable {
    private let at: Destination, http: Bool, login: Login?, dial: Dial, lock = NSLock(); private var silent = false
    init(_ at: Destination, http: Bool, login: Login?, dial: @escaping Dial = { try Socket.dial($0) }) { self.at = at; self.http = http; self.login = login; self.dial = dial }
    func start(_ moved: @escaping @Sendable () -> Void) {}
    func stop() {}
    func refresh() {}
    var places: Int? { nil }
    var ready: Bool { true }
    var fault: Failure? { nil }
    var lost: Bool { lock.lock(); defer { lock.unlock() }; return silent }
    private func heard(_ yes: Bool) { lock.lock(); silent = !yes; lock.unlock() }
    func connect(_ t: Destination) throws -> Socket {
        do { let s = try dial(at); try http ? Ask.http(s, t, login) : Ask.socks(s, t, login); heard(true); return s }
        catch { if case ProxyError.turnedDown = error { heard(true) } else { heard(false) }; throw error }
    }
}

/// A program that holds the tunnel open: ssh to another Mac, or the WireGuard engine. Started again when it ends.
final class ChildExit: VPNExit, @unchecked Sendable {
    /// What one start needs. Made afresh each time, so a key is read only then and not kept.
    struct Start { var path: String, arguments: [String], environment: [String: String], files: [Int32: Int32]   // the child's number: ours
        var started: (Child) throws -> Void, isReady: @Sendable () -> Bool, connect: @Sendable (Destination) throws -> Socket
        var stop: @Sendable () -> Void = {}, refusal: @Sendable () -> Failure? = { nil }, lost: @Sendable () -> Bool = { false } }     // refusal: why it ended, when it said so itself
    private let prepare: @Sendable () throws -> Start, journal: ChildJournal
    private let queue = DispatchQueue(label: "AgentHelper.vpn.child"), lock = NSLock()
    private var child: Child?, now: Start?, up = false, stopped = true, tries = 0, refusals = 0, turn = 0, since = Date(), problem: Failure?, moved: @Sendable () -> Void = {}
    let places: Int?; private let pace: Double                    // pace: seconds, except in tests
    /// A program that was starved while it started says no to good settings too, so one refusal proves nothing.
    static let refusalsAllowed = 5
    init(journal: ChildJournal, places: Int? = nil, pace: Double = 1, prepare: @escaping @Sendable () throws -> Start) { self.journal = journal; self.places = places; self.pace = pace; self.prepare = prepare }
    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    var ready: Bool { locked { up } }
    var fault: Failure? { locked { problem } }
    var lost: Bool { locked { now }?.lost() == true }

    func start(_ moved: @escaping @Sendable () -> Void) { queue.sync { self.moved = moved; stopped = false; tries = 0; refusals = 0; launch() } }
    func stop() {
        queue.sync {
            stopped = true; let c = child, s = now; child = nil; locked { up = false; now = nil }; s?.stop()
            if let c { c.end(); journal.clear() }
        }
    }
    func connect(_ t: Destination) throws -> Socket {
        guard let s = locked({ up ? now : nil }) else { throw ProxyError.unavailable }
        return try s.connect(t)
    }
    func refresh() {
        queue.async { [self] in
            guard !stopped else { return }; let c = child, s = now; child = nil; locked { up = false; now = nil }; s?.stop(); c?.end(); tries = 0; refusals = 0; launch()
        }
    }

    private func launch() {
        guard !stopped else { return }
        since = Date(); turn += 1
        do {
            let first = try prepare(), c = try Child(first.path, first.arguments, first.environment, first.files)
            // `started` holds the key and our copies of the program's files. What is kept while it runs does not.
            var s = first; s.started = { _ in }; s.files = [:]
            child = c; journal.note(c); locked { now = s; problem = nil }
            c.whenEnded(queue) { [weak self, weak c] in guard let self, let c, self.child === c else { return }; self.again() }
            try first.started(c); wait(c, s)
        } catch {
            if let c = child { child = nil; c.end(); journal.clear() }
            locked { problem = error as? Failure }; again()
        }
    }
    private func wait(_ c: Child, _ s: Start) {
        queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self, self.child === c else { return }
            if s.isReady() {
                // It may only be reached from this Mac. One that opens itself to others is stopped for good.
                let odd = Sockets.listening(c.pid).filter { !$0.hasPrefix("127.0.0.1:") && !$0.hasPrefix("[::1]:") }
                guard odd.isEmpty else { self.locked { self.problem = Failure(.failed, "The VPN’s program could be reached from other machines, so it was stopped.", fix: "Reinstall Mac Agent Helper.") }; self.stopped = true; self.child = nil; c.end(); self.journal.clear(); self.moved(); return }
                self.refusals = 0; self.locked { self.up = true }; self.moved()
            } else if Date().timeIntervalSince(self.since) < 20 * self.pace { self.wait(c, s) } else { c.end(); self.again() }         // it was ended here, so nobody else says that it has
        }
    }
    private func again() {
        child = nil; let last = now, was = locked { defer { up = false; now = nil }; return up }; journal.clear()
        guard !stopped else { return }
        // Nothing goes out while it tries again. After the last refusal it waits for a person, or for the Mac to wake or change network.
        if let f = last?.refusal() { refusals += 1; if refusals >= Self.refusalsAllowed { locked { problem = f }; moved(); return } }
        if was, Date().timeIntervalSince(since) > 60 { tries = 0 }
        let delay = min(30, 1 << min(tries, 6)); tries += 1; let mine = turn
        moved(); queue.asyncAfter(deadline: .now() + Double(delay) * pace) { [weak self] in if self?.child == nil, self?.turn == mine { self?.launch() } }
    }
}

/// One started program. It gets only the files named here and none of the helper's other open ones.
final class Child: @unchecked Sendable {
    let pid: pid_t, path: String
    private var source: DispatchSourceProcess?
    init(_ path: String, _ arguments: [String], _ environment: [String: String], _ files: [Int32: Int32]) throws {
        var acts: posix_spawn_file_actions_t?, attr: posix_spawnattr_t?
        posix_spawn_file_actions_init(&acts); posix_spawnattr_init(&attr); defer { posix_spawn_file_actions_destroy(&acts); posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var none = sigset_t(), all = sigset_t(); sigemptyset(&none); sigfillset(&all); posix_spawnattr_setsigmask(&attr, &none); posix_spawnattr_setsigdefault(&attr, &all)
        for n in Int32(0)...2 where files[n] == nil { posix_spawn_file_actions_addopen(&acts, n, "/dev/null", O_RDWR, 0) }
        // Above every number in the child and every one of ours first, so that one move cannot cover another's source. With many connections open ours are high too.
        let above = max(200, (files.values.max() ?? 0) + 1)
        for (i, f) in files.sorted(by: { $0.key < $1.key }).enumerated() { posix_spawn_file_actions_adddup2(&acts, f.value, above + Int32(i)) }
        for (i, f) in files.sorted(by: { $0.key < $1.key }).enumerated() { posix_spawn_file_actions_adddup2(&acts, above + Int32(i), f.key); posix_spawn_file_actions_addclose(&acts, above + Int32(i)) }
        var argv = ([path] + arguments).map { strdup($0) } + [nil], env = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; env.forEach { free($0) } }
        var p: pid_t = 0
        guard posix_spawn(&p, path, &acts, &attr, &argv, &env) == 0 else { throw Failure(.failed, "The VPN’s program did not start.", retry: "safe") }
        pid = p; self.path = path
    }
    func whenEnded(_ q: DispatchQueue, _ f: @escaping () -> Void) {
        let p = pid, s = DispatchSource.makeProcessSource(identifier: p, eventMask: .exit, queue: q); source = s
        s.setEventHandler { var st: Int32 = 0; waitpid(p, &st, 0); s.cancel(); f() }; s.resume()
    }
    /// Back only when it has gone, so that nothing is left running when the helper stops.
    func end() {
        source?.cancel(); source = nil; kill(pid, SIGTERM); var st: Int32 = 0
        for _ in 0..<150 { if waitpid(pid, &st, WNOHANG) != 0 { return }; usleep(10_000) }
        kill(pid, SIGKILL); waitpid(pid, &st, 0)
    }
    static func startedAt(_ pid: pid_t) -> Double? {
        var i = proc_bsdinfo(); let n = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, n) == n ? Double(i.pbi_start_tvsec) + Double(i.pbi_start_tvusec) / 1e6 : nil
    }
}
/// Remembers the running program, so one left behind by a crash is ended at the next start.
struct ChildJournal: Sendable {
    private struct Entry: Codable { var pid: Int32, startedAt: Double }
    let file: URL
    func note(_ c: Child) { try? PrivateFile.prepare(file.deletingLastPathComponent()); if let t = Child.startedAt(c.pid), let d = try? JSONEncoder().encode(Entry(pid: c.pid, startedAt: t)) { try? PrivateFile.write(d, to: file, replace: true) } }
    func clear() { try? FileManager.default.removeItem(at: file) }
    func endLeftBehind() {
        if let d = try? PrivateFile.read(file), let e = try? JSONDecoder().decode(Entry.self, from: d), Child.startedAt(e.pid) == e.startedAt { kill(e.pid, SIGTERM); usleep(200_000); if Child.startedAt(e.pid) == e.startedAt { kill(e.pid, SIGKILL) } }
        clear()
    }
}

extension ChildExit {
    static func sshArguments(at authority: String, host: String) -> [String] {
        SSHDefaults.keyExchange + ["-N", "-D", authority, "-oBatchMode=yes", "-oConnectTimeout=6", "-oExitOnForwardFailure=yes", "-oServerAliveInterval=15", "-oServerAliveCountMax=2", "-oControlMaster=no", "-oControlPath=none", "-oForkAfterAuthentication=no", "-oClearAllForwardings=no", "--", host]
    }
    /// Through another Mac the owner can already reach. ssh cannot ask for a password on its local port, so that port is open to other programs on this Mac.
    /// It opens the port only once the other Mac has let it in, and its command line shows the number to everybody here. So an answer on the port proves nothing: it has to be ssh that waits there.
    static func ssh(hosts: @escaping @Sendable () -> [String], journal: ChildJournal) -> ChildExit {
        let turn = Turn()
        return ChildExit(journal: journal) {
            guard let host = turn.pick(hosts()) else { throw Failure(.notMet, "The Mac to go through is not set up any more.", fix: "Choose another in the main window → VPN.") }
            let at = try Destination("127.0.0.1", Socket.listener(0).1), mine = ProcessInfo.processInfo.environment.filter { ["HOME", "PATH", "USER", "LOGNAME", "SSH_AUTH_SOCK", "TMPDIR"].contains($0.key) }
            let own = Mutex<pid_t>(0)
            return Start(path: "/usr/bin/ssh", arguments: sshArguments(at: at.authority, host: host),
                         environment: mine, files: [:], started: { c in own.withLock { $0 = c.pid } }, isReady: { guard Sockets.listening(own.withLock { $0 }).contains(at.authority) else { return false }; turn.worked(host); return true }, connect: { let s = try Socket.dial(at); try Ask.socks(s, $0, nil); return s })
        }
    }
}
/// Which of a Mac's names to try. The one that worked last comes first, and the next only after a failure.
final class Turn: @unchecked Sendable {
    private let lock = NSLock(); private var good: String?, tried: String?
    func pick(_ hosts: [String]) -> String? {
        lock.lock(); defer { lock.unlock() }; guard !hosts.isEmpty else { tried = nil; return nil }
        if let g = good, hosts.contains(g) { good = nil; tried = g; return g }
        let i = tried.flatMap(hosts.firstIndex(of:)).map { ($0 + 1) % hosts.count } ?? 0; tried = hosts[i]; return tried
    }
    func worked(_ h: String) { lock.lock(); good = h; lock.unlock() }
}
