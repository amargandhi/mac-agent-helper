import Darwin
import Foundation

package struct Transport: Sendable {
    private let socket: String, isAct: @Sendable (Request) -> Bool
    package init(socket: String, isAct: @escaping @Sendable (Request) -> Bool) { self.socket = socket; self.isAct = isAct }

    package func send(_ r: Request, timeout: TimeInterval) throws -> Answer { try checked(r) { try Answer.read(exchange(r, socket, timeout)) } }
    /// For a large payload of a known kind: `send(r, as: [Series].self)`. See `Answer.read(_:as:)`.
    package func send<T: Decodable>(_ r: Request, as t: T.Type, timeout: TimeInterval) throws -> (answer: Answer, data: T?) {
        var data: T?; let a = try checked(r) { let x = try Answer.read(exchange(r, socket, timeout), as: t); data = x.data; return x.answer }; return (a, data)
    }
    package func asyncSend(_ r: Request, timeout: TimeInterval) async throws -> Answer {
        try await Self.offMain { try self.send(r, timeout: timeout) }
    }
    package func asyncSend<T: Decodable & Sendable>(_ r: Request, as t: T.Type, timeout: TimeInterval) async throws -> (answer: Answer, data: T?) {
        try await Self.offMain { try self.send(r, as: t, timeout: timeout) }
    }
    package typealias Reader = @Sendable (Request, TimeInterval, Bool) async throws -> Data
    /// Even a supplied exchange goes through the same envelope and request id checks.
    package func receive<T: Sendable>(_ r: Request, timeout: TimeInterval, reader: Reader?,
                                     decode: @escaping @Sendable (Data) throws -> (Answer, T?)) async throws -> (Answer, T?) {
        let bytes = try await reader?(r, timeout, isAct(r))
        @Sendable func read() throws -> (Answer, T?) {
            var value: T?
            let answer = try checked(r) {
                let pair = try decode(bytes ?? exchange(r, socket, timeout))
                value = pair.1; return pair.0
            }
            return (answer, value)
        }
        if bytes != nil { return try read() }
        return try await Self.offMain { try read() }
    }
    /// The socket client blocks, so it gets a real thread, not one of the few that Swift tasks share.
    package static func offMain<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result(catching: f)) } }
    }
    /// An answer cut short, or to something else, says nothing about whether an act happened. For a read there is nothing to look up.
    private func checked(_ r: Request, _ read: () throws -> Answer) throws -> Answer {
        let a: Answer; do { a = try read() } catch let f as Failure { throw f } catch { throw lost(r) }
        if a.schema == Wire.schema, a.req == r.id { return a }
        // Refused before it was read far enough to know its id. Nothing was started.
        if a.schema == Wire.schema, a.req.isEmpty, a.outcome == .notDone, a.error != nil { var b = a; b.req = r.id; return b }
        throw lost(r)
    }
    private func lost(_ r: Request, _ why: String = "The answer was lost.") -> Failure {
        // Asking what became of a request, and getting no answer: that request is still the one to look up.
        if r.verb == "show", r.args["topic"] == "request", let id = r.args["id"]?.string { return Failure(.unconfirmed, why + " What became of request \(id) is still not known. Do not repeat it.", fix: "MacAgentHelper show request \(id)", retry: "look_up_first") }
        return isAct(r) ? Failure(.unconfirmed, why + " Check the request before you try again.", fix: "MacAgentHelper show request \(r.id)", retry: "look_up_first") : Failure(.failed, why, fix: "Try again.", retry: "safe")
    }
    /// One time limit for the whole exchange, so an answer that comes in slow pieces cannot stretch it. Time the Mac sleeps does not count.
    private func exchange(_ r: Request, _ socket: String, _ timeout: TimeInterval) throws -> Data {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0); guard fd >= 0 else { throw Failure(.appDown, "Could not open a socket.") }
        defer { close(fd) }
        var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        guard let rc = Self.connectSocket(fd, socket) else { throw Failure(.appDown, "Socket path is too long.") }
        guard rc == 0 else {
            if errno == EPERM || errno == EACCES { throw Failure(.sandboxed, "This shell cannot reach Mac Agent Helper.", fix: "Go on with what needs no change here. MacAgentHelper show gives the last readings, with their age. Nothing was changed.", retry: "safe") }
            throw Failure(.appDown, "Mac Agent Helper is not running on this Mac.", fix: "Open Mac Agent Helper.", retry: "safe")
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let end = ProcessInfo.processInfo.systemUptime + max(0, timeout)
        /// Waits until the socket is ready. False when the time is up.
        func ready(_ what: Int32) -> Bool {
            while true {
                var p = pollfd(fd: fd, events: Int16(what), revents: 0); let left = end - ProcessInfo.processInfo.systemUptime
                let n = poll(&p, 1, Int32(min(max(0, left * 1000).rounded(.up), 3_600_000))); if n > 0 { return left > 0 }; if n == 0 ? left <= 0 : errno != EINTR { return false }
            }
        }
        var out = try Wire.encoder().encode(r); out.append(10)
        try out.withUnsafeBytes { b in var n = 0; while n < b.count { let w = write(fd, b.baseAddress! + n, b.count - n); if w > 0 { n += w } else if w == 0 || errno != EAGAIN && errno != EINTR || !ready(POLLOUT) { throw lost(r, "The request was not sent in full.") } } }
        var buf = Data(); var chunk = [UInt8](repeating: 0, count: 65536)
        while true { guard ready(POLLIN) else { throw lost(r, "Mac Agent Helper did not reply in time.") }; let n = read(fd, &chunk, chunk.count); if n > 0 { buf.append(chunk, count: n); if chunk[n - 1] == 10 { break } } else if n == 0 { break } else if errno != EAGAIN && errno != EINTR { throw lost(r) } }
        return buf
    }
    private static func connectSocket(_ fd: Int32, _ socket: String) -> Int32? {
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        guard socket.utf8.count < 104 else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { p in socket.utf8CString.withUnsafeBytes { s in p.copyMemory(from: s) } }
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }
    package static func pid(of path: String) -> pid_t? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0); guard fd >= 0 else { return nil }
        defer { close(fd) }
        let rc = connectSocket(fd, path)
        var pid: pid_t = 0, size = socklen_t(MemoryLayout<pid_t>.size)
        guard rc == 0, getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
    }
}
