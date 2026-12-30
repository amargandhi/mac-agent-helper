import Darwin
import Foundation
import HelperCore

extension SyncEngine: LinkTesting {
    public func silence(of id: String) async -> String? { noAnswer(id) }
    /// Over the way the app uses to that Mac, once it is sure which Mac answers, and on a connection of its own where that asks nobody for a key. Nothing is written on either: what is sent is counted and dropped.
    /// The best way there is, is taken first, so that a cable that was just put in is what is tested.
    public func linkSpeed(peer id: String, bytes: Int64, seconds: Double) async throws -> LinkResult {
        let first = try await way(to: id), p = try await peer(id); await takeBest(p.id)
        return try await linkSpeed(first.title, over: routes[p.id]?.host ?? first.host, bytes, seconds)
    }
    public func linkSpeed(peer id: String, over kind: MacRoute.Kind, bytes: Int64, seconds: Double) async throws -> LinkResult {
        let (title, used, link) = try await way(to: id), p = try await peer(id), name = Text.safe(title, max: 30); await takeBest(p.id)
        let inUse = routes[p.id]?.host ?? used; if WayBook.One(host: inUse, port: await order(p).first { $0.host == inUse }?.port).route == kind { return try await linkSpeed(title, over: inUse, bytes, seconds) }
        let hosts = await order(p).filter { $0.route == kind }.map(\.host); guard !hosts.isEmpty else { throw Failure(.notMet, "No \(kind.title) connection leads to \(name) now. Nothing was tested.", fix: "MacAgentHelper speed routes") }
        // The way in use stays the same: this one is only for the test.
        for h in hosts { if await link.isAnswering(h), await link.open(h, timeout: 8).ok, await wrong(p, h) == nil { return try await linkSpeed(title, over: h, bytes, seconds) } }
        throw Failure(.peerDown, "\(name) did not answer over \(kind.title). Nothing was tested.", fix: "MacAgentHelper speed routes", retry: "safe")
    }
    public func routes(to id: String, now: Bool) async -> [MacRoute] {
        guard let p = try? await peer(id) else { return [] }
        if now { guard (try? await way(to: p.id)) != nil else { return [] }; await takeBest(p.id) } else if asleep.contains(p.id) || noAnswer(p.id) != nil { return [] }
        let used = routes[p.id]?.host, all = await order(p), link = link; var o: [MacRoute] = []
        if let used { o.append(.init(WayBook.One(host: used, port: all.first { $0.host == used }?.port).route, inUse: true, found: CableWay(used) != nil)) }
        // One that is not in use has to answer to be named. That takes a second at most, and nobody signs in.
        let more = await withTaskGroup(of: MacRoute?.self) { g in
            for w in all where w.host != used && w.route.isLocal { g.addTask { await link.isAnswering(w.host) ? .init(w.route, found: CableWay(w.host) != nil) : nil } }
            var o: [MacRoute] = []; for await r in g { if let r { o.append(r) } }; return o
        }
        for r in more.sorted(by: { !$0.found && $1.found }) where !o.contains(where: { $0.kind == r.kind }) { o.append(r) }
        let place = Dictionary(uniqueKeysWithValues: MacRoute.Kind.allCases.enumerated().map { ($1, $0) }); return o.sorted { place[$0.kind]! < place[$1.kind]! }
    }
    private func linkSpeed(_ title: String, over host: String, _ bytes: Int64, _ seconds: Double) async throws -> LinkResult {
        let link = link, isOwn = await link.openOwn(host)
        do {
            var r = try await linkSpeed(title, host, link, isOwn, bytes, seconds); await link.closeOwn(host); r.overTailscale = TailWay(host) != nil
            // The other end says itself which port it has this address on. It need not be the one that it goes to the internet through.
            let said = await link.run(host, PeerScripts.askingPort, input: nil, timeout: 5); r.there = said.ok ? FarPort.kind(said.out) : nil; return r
        } catch { await link.closeOwn(host); throw error }
    }
    private func linkSpeed(_ title: String, _ host: String, _ link: PeerTransport, _ isOwn: Bool, _ bytes: Int64, _ seconds: Double) async throws -> LinkResult {
        guard let echo = await link.stream(host, PeerScripts.echo), let count = await link.stream(host, PeerScripts.count),
              let zeros = await link.stream(host, PeerScripts.zeros(random: echo.compresses, bytes: bytes)) else { throw Failure(.failed, "This connection cannot be tested.") }
        let stop = SpeedStop()
        let r = await withTaskCancellationHandler { await withCheckedContinuation { c in Thread.detachNewThread {
            let shared = isOwn ? false : echo.carrier.map { LinkTest.isWorking($0) } ?? false
            let ms = LinkTest.roundTrip(echo, stop), port = echo.carrier.flatMap(LinkPath.port), up = LinkTest.send(count, bytes: bytes, seconds: seconds, stop), down = LinkTest.receive(zeros, seconds: seconds, stop)
            c.resume(returning: (ms, up, down, port, shared))
        } } } onCancel: { stop.stop() }
        try Task.checkCancellation()
        guard r.1 != nil || r.2 != nil else { throw Failure(.peerDown, "\(Text.safe(title, max: 30)) stopped answering during the test.", retry: "safe") }
        return LinkResult(figures: SpeedFigures(down: r.2?.rate, up: r.1?.rate, roundTripMs: r.0, usedBytes: (r.1?.bytes ?? 0) + (r.2?.bytes ?? 0)), sshBusy: [r.1?.busy, r.2?.busy].compactMap { $0 }.max(), port: r.3, shared: r.4)
    }
}

/// Which network port a program's connection really uses, from the connection itself. A name can lead to several addresses, and the way to the internet need not be the way to the other Mac.
enum LinkPath {
    static func port(of pid: Int32) -> String? {
        let one = MemoryLayout<proc_fdinfo>.stride, room = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)) / one; guard room > 0 else { return nil }
        var all = [proc_fdinfo](repeating: proc_fdinfo(), count: room + 8); let n = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &all, Int32(all.count * one))) / one
        for f in all.prefix(max(0, n)) where f.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo(); let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDSOCKETINFO, &s, size) == size, s.psi.soi_kind == SOCKINFO_TCP else { continue }
            let t = s.psi.soi_proto.pri_tcp.tcpsi_ini; guard t.insi_fport != 0 else { continue }       // one that only listens
            let own = t.insi_vflag == UInt8(INI_IPV4) ? withUnsafeBytes(of: t.insi_laddr.ina_46.i46a_addr4) { Array($0) } : withUnsafeBytes(of: t.insi_laddr.ina_6) { plain(Array($0)) }
            if let p = name(own), p != "lo0" { return p }
        }
        return nil
    }
    /// The port that has this address.
    static func name(_ a: [UInt8]) -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&first) == 0 else { return nil }; defer { freeifaddrs(first) }
        for i in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let i, let s = i.pointee.ifa_addr else { continue }; let mine: [UInt8]
            switch Int32(s.pointee.sa_family) {
            case AF_INET: mine = s.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) } }
            case AF_INET6: mine = s.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { plain(Array($0)) } }
            default: continue
            }
            if mine == a { return String(cString: i.pointee.ifa_name) }
        }
        return nil
    }
    /// macOS keeps the number of the port inside an address that only counts on one cable.
    private static func plain(_ a: [UInt8]) -> [UInt8] { guard a.count == 16, a[0] == 0xfe, a[1] & 0xc0 == 0x80 else { return a }; var a = a; a[2] = 0; a[3] = 0; return a }
}

enum LinkTest {
    struct Moved { var bytes: Int64, rate: Double, busy: Double? }
    static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    /// Whether an open connection is sending or receiving for something else just now. One that rests uses no processor time at all.
    static func isWorking(_ carrier: Int32) -> Bool {
        guard let a = cpu(of: carrier) else { return false }; let t = now(); usleep(400_000); guard let b = cpu(of: carrier) else { return false }; return (b - a) / (now() - t) >= 0.01
    }
    /// Processor time that a program has used, in seconds.
    static func cpu(of pid: Int32) -> Double? {
        var u = rusage_info_v2(); let r = withUnsafeMutablePointer(to: &u) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }
        guard r == 0 else { return nil }; var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return Double(u.ri_user_time + u.ri_system_time) * Double(t.numer) / Double(t.denom) / 1e9
    }
    /// One byte there and back again, in milliseconds. The middle one of ten, after two that open the way.
    static func roundTrip(_ s: LinkStream, _ stop: SpeedStop = SpeedStop()) -> Double? {
        guard let p = Piped(s, stop) else { return nil }; defer { p.end() }
        var b: UInt8 = 1, all: [Double] = []
        for i in 0..<12 {
            let a = now(); guard write(p.input, &b, 1) == 1, p.ready(p.output, POLLIN, i == 0 ? 6 : 2), read(p.output, &b, 1) == 1 else { break }
            if i >= 2 { all.append((now() - a) * 1000) }
        }
        return all.count < 5 ? nil : all.sorted()[all.count / 2]
    }
    /// Counted by the other Mac, and timed until its count is back. What is still on its way in between is not taken for sent.
    static func send(_ s: LinkStream, bytes: Int64, seconds: Double, _ stop: SpeedStop = SpeedStop()) -> Moved? {
        guard let p = Piped(s, stop) else { return nil }; defer { p.end() }
        let n = 256 << 10; var b = [UInt8](repeating: 0, count: n); arc4random_buf(&b, n); _ = fcntl(p.input, F_SETFL, O_NONBLOCK)
        let cpu = p.cpu(), a = now(); var sent: Int64 = 0
        while sent < bytes, now() - a < seconds {
            guard p.ready(p.input, POLLOUT, max(0.05, seconds - (now() - a))) else { break }
            let w = write(p.input, b, min(n, Int(bytes - sent))); if w > 0 { sent += Int64(w) } else if errno != EAGAIN { return nil }
        }
        p.closeInput(); var text = ""
        while p.ready(p.output, POLLIN, 8) { var o = [UInt8](repeating: 0, count: 64); let r = read(p.output, &o, 64); guard r > 0 else { break }; text += String(decoding: o[0..<r], as: UTF8.self); if text.contains("\n") || text.utf8.count > 64 { break } }       // a count and no more, however much it sends
        guard let got = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)), got > 0 else { return nil }
        let took = max(1e-6, now() - a); return Moved(bytes: got, rate: Double(got) / took, busy: p.busy(since: cpu, over: took))
    }
    /// Timed from the first piece to arrive, so starting the program there does not count.
    static func receive(_ s: LinkStream, seconds: Double, _ stop: SpeedStop = SpeedStop()) -> Moved? {
        guard let p = Piped(s, stop) else { return nil }; defer { p.end() }
        let n = 256 << 10; var b = [UInt8](repeating: 0, count: n), got: Int64 = 0
        guard p.ready(p.output, POLLIN, 8) else { return nil }
        let first = read(p.output, &b, n); guard first > 0 else { return nil }
        let cpu = p.cpu(), a = now(); var end = a
        while now() - a < seconds, p.ready(p.output, POLLIN, max(0.05, seconds - (now() - a))) { let r = read(p.output, &b, n); guard r > 0 else { break }; got += Int64(r); end = now() }
        guard got > 0, end > a else { return nil }
        return Moved(bytes: got + Int64(first), rate: Double(got) / (end - a), busy: p.busy(since: cpu, over: end - a))
    }
}

/// One program with a pipe at each end, always ended by the one who started it.
private final class Piped {
    let input: Int32, output: Int32; private let p = Process(), i: Pipe, o: Pipe, carrier: Int32?, stop: SpeedStop; private var open = true
    init?(_ s: LinkStream, _ stop: SpeedStop) {
        self.stop = stop
        guard !stop.isOn, let i = Pipe.whole(), let o = Pipe.whole() else { return nil }
        self.i = i; self.o = o
        input = i.fileHandleForWriting.fileDescriptor; output = o.fileHandleForReading.fileDescriptor; carrier = s.carrier
        _ = fcntl(input, F_SETNOSIGPIPE, 1)      // a connection that drops must not take the helper with it
        p.executableURL = URL(fileURLWithPath: s.tool); p.arguments = s.args; p.environment = ProcessInfo.processInfo.environment.merging(s.env) { $1 }; p.environment?["AGENTHELPER_CHILD"] = nil
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
    }
    /// Looks up four times a second to see whether the test was stopped.
    func ready(_ fd: Int32, _ what: Int32, _ seconds: Double) -> Bool {
        let end = LinkTest.now() + seconds; var f = pollfd(fd: fd, events: Int16(what), revents: 0)
        while !stop.isOn { let left = end - LinkTest.now(), n = poll(&f, 1, Int32(max(0, min(left, 0.25)) * 1000)); if n == 1 { return f.revents & Int16(what | POLLHUP) != 0 }; if n < 0 && errno != EINTR || left <= 0.25 { return false } }; return false
    }
    func closeInput() { if open { open = false; try? i.fileHandleForWriting.close() } }
    func end() { closeInput(); if p.isRunning { p.terminate() }; let pid = p.processIdentifier; Deadlines.shared.after(3) { [p] in if p.isRunning { kill(pid, SIGKILL) } } }
    /// Of the program that encrypts.
    func cpu() -> Double? { LinkTest.cpu(of: carrier ?? p.processIdentifier) }
    func busy(since a: Double?, over s: Double) -> Double? { guard let a, let b = cpu(), s > 0.2 else { return nil }; return max(0, (b - a) / s) }
}
