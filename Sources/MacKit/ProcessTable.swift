import Darwin
import Foundation
import HelperCore

/// One running process, read from the kernel without starting any other program.
struct Proc: Sendable, Hashable {
    var pid: Int32; var parent: Int32; var uid: UInt32; var name: String; var started: Date
}

/// A process number is used again after a while, so the start time goes with it.
struct ProcKey: Hashable, Sendable { var pid: Int32; var started: Date }
extension Proc { var key: ProcKey { .init(pid: pid, started: started) } }
/// Counters since the process started: processor seconds of its own, those of children that ended, memory now, and bytes to and from disk.
struct ProcUse: Sendable, Equatable { var cpu: Double; var ended: Double; var memory: Int64; var disk: UInt64 }

/// Everything known about running processes at one moment.
struct ProcessTable: Sendable {
    let byPID: [Int32: Proc]
    let children: [Int32: [Int32]]
    init(_ list: [Proc]) {
        var by: [Int32: Proc] = [:], kids: [Int32: [Int32]] = [:]; by.reserveCapacity(list.count)
        for p in list { if by[p.pid] == nil { by[p.pid] = p; if p.pid != p.parent { kids[p.parent, default: []].append(p.pid) } } }
        byPID = by; children = kids
    }
    static func read() -> ProcessTable? { list().map(ProcessTable.init) }
    /// Parents from nearest to furthest. Stops at launchd or at a loop.
    func ancestors(of pid: Int32) -> [Int32] {
        var out: [Int32] = []; var seen: Set<Int32> = [pid]; var p = byPID[pid]?.parent ?? 0
        while p > 1, seen.insert(p).inserted { out.append(p); p = byPID[p]?.parent ?? 0 }
        return out
    }
    func descendants(of pid: Int32) -> [Int32] {
        var out: [Int32] = []; var seen: Set<Int32> = [pid]; var queue = children[pid] ?? []
        while let n = queue.popLast() { if seen.insert(n).inserted { out.append(n); queue += children[n] ?? [] } }
        return out
    }

    /// nil when macOS did not give the list. That is not the same as nothing running.
    static func list() -> [Proc]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]; var size = 0
        for _ in 0..<4 {   // the list can grow between asking its size and reading it
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { break }
            size += size / 8 + 4096
            let count = size / MemoryLayout<kinfo_proc>.stride
            // Not filled with zeros first: macOS writes over all that is read here.
            let buffer = UnsafeMutableBufferPointer<kinfo_proc>.allocate(capacity: count); defer { buffer.deallocate() }; size = count * MemoryLayout<kinfo_proc>.stride
            guard sysctl(&mib, 3, buffer.baseAddress, &size, nil, 0) == 0 else { if errno == ENOMEM { continue }; break }
            guard size > 0, size.isMultiple(of: MemoryLayout<kinfo_proc>.stride) else { return nil }
            return buffer.prefix(size / MemoryLayout<kinfo_proc>.stride).compactMap { k in
                guard k.kp_proc.p_stat != Int8(SZOMB) else { return nil }          // ended, and only waiting to be cleared away
                let t = k.kp_proc.p_un.__p_starttime
                let name = withUnsafeBytes(of: k.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                return Proc(pid: k.kp_proc.p_pid, parent: k.kp_eproc.e_ppid, uid: k.kp_eproc.e_ucred.cr_uid, name: name,
                            started: Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6))
            }
        }
        return nil
    }
}

enum ProcInfo {
    static func path(_ pid: Int32) -> String? {
        var b = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN)); let n = proc_pidpath(pid, &b, UInt32(b.count))
        return n > 0 ? String(decoding: b.prefix(Int(n)), as: UTF8.self) : nil
    }
    /// Up to 32 letters, where the list of processes has room for 16.
    static func name(_ pid: Int32) -> String? {
        var b = [UInt8](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1); let n = proc_name(pid, &b, UInt32(b.count))
        return n > 0 ? Text.safe(String(decoding: b.prefix(Int(n)), as: UTF8.self), max: 32) : nil
    }
    static func started(_ pid: Int32) -> Date? {
        var s = proc_bsdinfo(); let n = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &s, n) == n else { return nil }
        return Date(timeIntervalSince1970: Double(s.pbi_start_tvsec) + Double(s.pbi_start_tvusec) / 1e6)
    }
    static func workingDirectory(_ pid: Int32) -> String? { WorkFolder.of(pid) }
    /// How a program was started, as far as it matters here. Its arguments can hold passwords and the owner's own words, so they are compared
    /// where the kernel put them, only up to the first command, and never made into text. nil when they could not be read.
    static func command(_ pid: Int32, _ kind: AgentRules.Kind) -> AgentRules.Shape?? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]; var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        return withUnsafeTemporaryAllocation(byteCount: size, alignment: 8) { b in
            defer { b.initializeMemory(as: UInt8.self, repeating: 0) }
            guard sysctl(&mib, 3, b.baseAddress, &size, nil, 0) == 0, size > 4, size <= b.count else { return nil }
            var words = AgentWords(UnsafeRawBufferPointer(rebasing: b[0..<min(size, b.count)]))
            return .some(AgentRules.shape(kind, &words))
        }
    }
    /// What a process has used so far. nil for processes that belong to someone else. The second version has all that is read here: the later ones add counters of the processor and take longer.
    static func use(_ pid: Int32) -> ProcUse? {
        var r = rusage_info_v2()
        guard withUnsafeMutablePointer(to: &r, { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }) == 0 else { return nil }
        return .init(cpu: Double(r.ri_user_time + r.ri_system_time) * tick, ended: Double(r.ri_child_user_time + r.ri_child_system_time) * tick,
                     memory: Int64(clamping: r.ri_phys_footprint), disk: r.ri_diskio_bytesread &+ r.ri_diskio_byteswritten)
    }
    enum Counters { case read(ProcUse), ended, unread }
    /// A program that has ended and been cleared away is not one that refuses to say. A build ends many between the list and this question.
    static func counters(_ pid: Int32) -> Counters { if let u = use(pid) { return .read(u) }; return errno == ESRCH ? .ended : .unread }
    /// Certain only: it has gone, it only waits to be cleared away, or its number belongs to another program now.
    static func hasEnded(_ key: ProcKey) -> Bool { guard let s = started(key.pid) else { return errno == ESRCH }; return s != key.started }
    private static let tick: Double = { var b = mach_timebase_info_data_t(); mach_timebase_info(&b); return Double(b.numer) / Double(b.denom) / 1e9 }()

    struct OpenFiles {
        enum State { case complete, incomplete, changed, exited, reused }
        var paths: [String] = []
        var state: State = .complete
        // SQLite can unlink a WAL while a reader still holds it. Keep its kernel timestamp
        // from this descriptor walk. A missing path alone still means incomplete evidence.
        var detachedWrites: [String: Date] = [:]
        mutating func detached(_ path: String, _ info: vinfo_stat) {
            guard info.vst_nlink == 0, info.vst_ino != 0, info.vst_mtime > 0,
                  (0..<1_000_000_000).contains(info.vst_mtimensec) else { return }
            let date = Date(timeIntervalSince1970: Double(info.vst_mtime) + Double(info.vst_mtimensec) / 1e9)
            detachedWrites[path] = max(detachedWrites[path] ?? .distantPast, date)
        }
        var complete: Bool { state == .complete }

        // An fd closed during the walk is a race. Neither it nor a denied lookup proves the chat closed.
        mutating func missed(_ error: Int32) {
            if error != EBADF { state = .incomplete }
            else if complete { state = .changed }
        }
        /// Never read a replacement process's files. An exit is confirmed by the next process list.
        func checked(_ key: ProcKey, started: Date?, error: Int32) -> Self {
            guard let started else { return Self(state: error == ESRCH ? .exited : .incomplete) }
            return started == key.started ? self : Self(state: .reused)
        }
    }

    /// A working program opens and closes files all the time. When one closed during the walk, another walk can answer for all of them.
    static func settled(_ tries: Int = 3, _ walk: () -> OpenFiles) -> OpenFiles {
        var found = walk(), left = tries - 1
        while found.state == .changed, left > 0 { found = walk(); left -= 1 }
        return found
    }
    /// Only matching paths are made into text. Keep positive evidence even if another descriptor was unreadable.
    static func openFiles(_ key: ProcKey, containing part: StaticString, ending: StaticString...) -> OpenFiles {
        let pid = key.pid
        func checked(_ files: OpenFiles) -> OpenFiles {
            let start = started(pid)
            return files.checked(key, started: start, error: errno)
        }
        let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        let stride = MemoryLayout<proc_fdinfo>.stride
        guard need > 0, Int(need) <= Int(Int32.max) - 32 * stride else { return checked(.init(state: .incomplete)) }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / stride + 32)
        let capacity = fds.count * stride
        let got = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(capacity)))
        guard got > 0, got <= capacity, got.isMultiple(of: stride) else { return checked(.init(state: .incomplete)) }
        var result = OpenFiles(state: got == capacity ? .incomplete : .complete)
        var out: Set<String> = []; let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        var v = vnode_fdinfowithpath()
        for f in fds.prefix(got / stride) where f.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            let bytes = proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDVNODEPATHINFO, &v, size)
            guard bytes == size else { result.missed(bytes <= 0 ? errno : EIO); continue }
            let info = v.pvip.vip_vi.vi_stat
            withUnsafeBytes(of: &v.pvip.vip_path) { b in
                let n = strnlen(b.baseAddress!.assumingMemoryBound(to: CChar.self), b.count)
                guard n > 0, n < b.count else { result.missed(EIO); return }
                guard ending.contains(where: { let e = $0.utf8CodeUnitCount; return n >= e && memcmp(b.baseAddress! + n - e, $0.utf8Start, e) == 0 }), memmem(b.baseAddress!, n, part.utf8Start, part.utf8CodeUnitCount) != nil else { return }
                guard let path = String(validating: b[0..<n], as: UTF8.self) else { result.missed(EILSEQ); return }
                out.insert(path)
                if path.hasSuffix(".db-wal") || path.hasSuffix(".db") { result.detached(path, info) }
            }
        }
        result.paths = out.sorted()
        return checked(result)
    }
    /// Ports this process waits for connections on. Only the port number is read, never what passes through it.
    static func listeningPorts(_ pid: Int32) -> [Int] {
        let need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0); guard need > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need) / stride + 32)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride)); guard got > 0 else { return [] }
        var out: Set<Int> = []; let size = Int32(MemoryLayout<socket_fdinfo>.size)
        for f in fds.prefix(Int(got) / stride) where f.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            guard proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDSOCKETINFO, &s, size) == size, s.psi.soi_kind == Int32(SOCKINFO_TCP), s.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            out.insert(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: s.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))))
        }
        return out.sorted()
    }
    private static func string<T>(_ tuple: T) -> String { withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
}
