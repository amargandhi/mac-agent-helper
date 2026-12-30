import Foundation
import HelperCore

/// One JSON line in, one JSON line out, then the connection closes. Nothing here blocks a thread on a client.
final class SocketServer: @unchecked Sendable {
    typealias Handler = @Sendable (Data, PeerInfo) async -> Data
    static let maxRequest = 1_048_576, maxConnections = 128
    private let path: String, peers: PeerIdentifying, handler: Handler
    private let q = DispatchQueue(label: "com.agenthelper.socket", qos: .userInitiated)
    private var listener: DispatchSourceRead?, open: [Int32: Connection] = [:], inode: ino_t = 0
    private let readDeadline: Double
    private var checking = 0, waiting: [Int32] = []  // on q, only while the connection is open
    private var lost = 0; static let mostLost = 14   // checks that hang and gave their place back. Each still holds a thread and a descriptor
    private let duplicate: @Sendable (Int32) -> Int32

    init(path: String, peers: PeerIdentifying, readDeadline: Double = 5, duplicate: @escaping @Sendable (Int32) -> Int32 = { fcntl($0, F_DUPFD_CLOEXEC, 0) }, handler: @escaping Handler) {
        self.path = path; self.peers = peers; self.readDeadline = readDeadline; self.duplicate = duplicate; self.handler = handler
    }

    func start() throws {
        guard path.utf8.count < 104 else { throw Failure(.failed, "The socket path is too long: \(path)") }
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        func with<R>(_ f: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R { withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } }
        var st = stat()
        if lstat(path, &st) == 0 {
            guard st.st_mode & S_IFMT == S_IFSOCK else { throw Failure(.failed, "\(path) exists and is not a socket. It was left alone.") }
            let probe = socket(AF_UNIX, SOCK_STREAM, 0); let live = with { connect(probe, $0, $1) } == 0; close(probe)
            if live { throw Failure(.failed, "Another helper is already answering on this Mac.") }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); guard fd >= 0 else { throw Failure(.failed, "Could not open a socket.") }
        // No umask here: it is shared by the whole process, and folders other threads make meanwhile would be unusable. The data folder is private and every caller's user is checked.
        let rc = with { bind(fd, $0, $1) }
        guard rc == 0, chmod(path, 0o600) == 0, listen(fd, 128) == 0 else { let e = String(cString: strerror(errno)); close(fd); throw Failure(.failed, "Could not listen on \(path): \(e)") }
        if stat(path, &st) == 0 { inode = st.st_ino }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK); _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: q)
        s.setEventHandler { [weak self] in self?.acceptAll(fd) }; s.setCancelHandler { close(fd) }
        s.resume(); listener = s
    }
    func stop() {
        q.sync { listener?.cancel(); listener = nil; for c in open.values { c.finish() }
            var st = stat(); if stat(path, &st) == 0, st.st_ino == inode { unlink(path) } }   // never remove a newer helper's socket
    }

    private func acceptAll(_ l: Int32) {
        for _ in 0..<16 {                       // then the others get a turn; what is left calls again
            let fd = accept(l, nil, nil)
            if fd < 0 {
                // Out of file numbers: whoever waits would call again at once, and for ever.
                if errno == EMFILE || errno == ENFILE, let s = listener { s.suspend(); q.asyncAfter(deadline: .now() + 1) { s.resume() } }
                return
            }
            _ = fcntl(fd, F_SETFL, O_NONBLOCK); _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
            guard open.count < Self.maxConnections else { close(fd); continue }
            let c = Connection(fd: fd, q: q, readDeadline: readDeadline) { [weak self] in
                self?.waiting.removeAll { $0 == fd }; self?.open[fd] = nil
            }
            open[fd] = c
            c.begin { [handler] line, who in await handler(line, who) }
            waiting.append(fd); checkCallers()
        }
    }
    private final class Check: @unchecked Sendable { var isOver = false, isLost = false, late: DispatchSourceTimer? }        // on q
    // Only a check that was begun needs a descriptor of its own. Two at a time. One that hangs past the caller's deadline gives its place back, or two of them would shut everybody out.
    private func checkCallers() {
        while checking < 2, !waiting.isEmpty {
            guard let c = open[waiting.removeFirst()], c.writer == nil else { continue }
            let own = duplicate(c.fd); guard own >= 0 else { c.finish(); continue }
            checking += 1
            let check = Check(), late = DispatchSource.makeTimerSource(queue: q); check.late = late
            late.schedule(deadline: .now() + readDeadline, leeway: .milliseconds(100))
            late.setEventHandler { [weak self] in
                guard let self, !check.isOver, !check.isLost, lost < Self.mostLost else { return }
                check.isLost = true; lost += 1; checking -= 1; checkCallers()
            }
            late.activate()
            Task(executorPreference: Lanes.answer) { [weak self, peers, q] in
                let who = q.sync { c.done } ? nil : peers.identify(fd: own)
                close(own)
                q.async { [weak self] in
                    check.isOver = true; check.late?.cancel(); check.late = nil
                    if let self { if check.isLost { lost -= 1 } else { checking -= 1 } }
                    c.known(who); self?.checkCallers()
                }
            }
        }
    }
    static func refusal(_ f: Failure) -> Data { line(Answer(req: "", outcome: .notDone, text: f.message, error: f)) }
    static func line(_ a: Answer) -> Data { var d = (try? a.written()) ?? Data(#"{"schema":"agentbar/1","req":"","at":"1970-01-01T00:00:00Z","outcome":"not_done","text":"The answer could not be written.","facts":[],"next":[]}"#.utf8); d.append(10); return d }
}

/// All state is touched on the server's queue only.
private final class Connection: @unchecked Sendable {
    let fd: Int32, q: DispatchQueue, gone: () -> Void, readDeadline: Double
    typealias Handle = @Sendable (Data, PeerInfo) async -> Data
    var input = Data(), output = Data(), sent = 0, working = false, done = false
    private var who: PeerInfo?, line: Data?, handle: Handle?       // a request waits here until the caller is known
    var reader: DispatchSourceRead?, writer: DispatchSourceWrite?, timer: DispatchSourceTimer?, task: Task<Void, Never>?
    init(fd: Int32, q: DispatchQueue, readDeadline: Double, gone: @escaping () -> Void) { self.fd = fd; self.q = q; self.readDeadline = readDeadline; self.gone = gone }

    func begin(_ handle: @escaping Handle) {
        self.handle = handle
        let r = DispatchSource.makeReadSource(fileDescriptor: fd, queue: q); reader = r
        r.setEventHandler { [self] in readable() }
        let fd = fd; r.setCancelHandler { close(fd) }
        r.resume()
        limit(readDeadline) { [weak self] in guard let self, !done else { return }
            if !working { finish() } else if line != nil { line = nil; reply(SocketServer.refusal(Failure(.failed, "The helper could not check who is asking in time. Nothing was done.", retry: "safe"))) }
        }
    }
    /// Nil: another user, or somebody who cannot be read. They get no answer at all.
    func known(_ p: PeerInfo?) { guard !done, writer == nil else { return }; guard let p else { return finish() }; who = p; run() }
    private func run() {
        guard !done, let who, let line, let handle else { return }; self.line = nil; timer?.cancel(); timer = nil
        task = Task(executorPreference: Lanes.answer) { [self] in let d = await handle(line, who); q.async { self.reply(d) } }
    }
    private func readable() {
        var b = [UInt8](repeating: 0, count: 65536)
        while !done {
            let n = read(fd, &b, b.count)
            if n < 0 { if errno == EAGAIN || errno == EINTR { return }; finish(); return }
            if n == 0 { finish(); return }          // caller hung up: stop waiting on its behalf
            if working { continue }                 // one request per connection
            let end = b[0..<n].firstIndex(of: 10)      // only what just came: the rest was looked at before
            input.append(contentsOf: b[0..<(end ?? n)])
            if end != nil {
                working = true; let all = input; input = Data()
                if all.count > SocketServer.maxRequest { tooBig(); return }
                line = all; run()
            } else if input.count > SocketServer.maxRequest { tooBig(); return }
        }
    }
    private func tooBig() { working = true; input = Data(); reply(SocketServer.refusal(Failure(.usage, "The request is over 1 MB. Nothing was done."))) }
    private func reply(_ d: Data) {
        guard !done, writer == nil else { return }
        output = d; let w = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: q); writer = w
        w.setEventHandler { [self] in
            while sent < output.count {
                let n = output.withUnsafeBytes { write(fd, $0.baseAddress! + sent, output.count - sent) }
                if n < 0 { if errno == EAGAIN || errno == EINTR { return }; finish(); return }
                sent += n
            }
            finish()
        }
        w.resume()
        limit(10) { [weak self] in self?.finish() }
    }
    /// One limit at a time, for the request to come or for the answer to go. Nothing is left behind by a quick answer.
    private func limit(_ seconds: Double, _ over: @escaping () -> Void) {
        timer?.cancel(); let t = DispatchSource.makeTimerSource(queue: q); timer = t
        t.schedule(deadline: .now() + seconds, leeway: .milliseconds(100)); t.setEventHandler(handler: over); t.activate()
    }
    func finish() { guard !done else { return }; done = true; shutdown(fd, SHUT_RDWR); task?.cancel(); timer?.cancel(); timer = nil; writer?.cancel(); writer = nil; reader?.cancel(); reader = nil; handle = nil; line = nil; gone() }
}
