import Darwin
import Foundation

/// Commands that a helper which has gone left running, because they did not end when told. macOS ties no child to its parent, so each one carries the
/// mark of the helper that started it. macOS hides the mark in its own programs, which are therefore left alone. What put itself in the background, as a tool's own service does, has a session of its own and is left alone.
public enum Orphans {
    private static let key = "AGENTHELPER_CHILD"
    private static let commands: Set<String> = [
        "claude", "codex", "agy", "grok", "gh", "tmux", "zstd", "tar", "git", "system_profiler",
        "rsync", "dns-sd", "networkQuality", "log", "xcode-select", "swiftc", "swift-driver",
        "uname", "ioreg", "awk", "scutil", "sysctl"
    ]
    private static let interpreters: Set<String> = ["sh", "bash", "zsh", "dash", "node", "bun", "python", "python3", "ruby", "perl"]

    struct Mark: Equatable {
        let pid: pid_t, seconds: UInt64, session: pid_t
        var value: String { "\(pid).\(seconds).\(session)" }
        var gone: Bool {
            if let b = Orphans.info(pid) { return b.pbi_start_tvsec != seconds }
            return kill(pid, 0) == -1 && errno == ESRCH
        }
    }
    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var b = proc_bsdinfo(); let n = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, n) == n ? b : nil
    }
    static let own = info(getpid()).map { Mark(pid: getpid(), seconds: $0.pbi_start_tvsec, session: getsid(0)) }
    public static func mark() {
        if let own { setenv(key, own.value, 1) } else { unsetenv(key) }
    }
    public static func with(_ env: [String: String]) -> [String: String] {
        var e = env
        if let value = getenv(key) { e[key] = String(cString: value) }
        return e
    }

    // Skip exactly argc words, including empty ones. A mark in an argument proves nothing.
    static func read(_ bytes: UnsafeRawBufferPointer, executable: String) -> Mark? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes.loadUnaligned(as: Int32.self))
        guard argc > 0, argc < bytes.count else { return nil }
        var rest = bytes.dropFirst(4)
        func word() -> Slice<UnsafeRawBufferPointer>? {
            guard let end = rest.firstIndex(of: 0) else { return nil }
            let part = rest[..<end]; rest = rest[(end + 1)...]; return part
        }
        guard let path = word(), !path.isEmpty else { return nil }
        rest = rest.drop(while: { $0 == 0 })
        var known = commands.contains(executable), shellCommand = false
        let script = interpreters.contains(executable)
        guard known || script else { return nil }
        for i in 0..<argc {
            guard let arg = word() else { return nil }
            if script && i < 2 {
                let name = arg.suffix(from: (arg.lastIndex(of: 47).map { $0 + 1 } ?? arg.startIndex))
                if commands.contains(where: { name.elementsEqual($0.utf8) }) { known = true }
                // The kits also ask Node its version and run the Mac discovery command through sh.
                if i == 1 && executable == "node" && arg.elementsEqual("--version".utf8) { known = true }
                if i == 1 && executable == "sh" { shellCommand = arg.elementsEqual("-c".utf8) }
            }
            if shellCommand && i == 2 && arg.starts(with: #"[ "$(uname -s)" = Darwin ] || exit 9; /usr/sbin/ioreg "#.utf8) { known = true }
        }
        guard known else { return nil }
        let prefix = (key + "=").utf8
        while let field = word(), !field.isEmpty {
            guard field.starts(with: prefix) else { continue }
            let value = field.dropFirst(prefix.count)
            guard value.count <= 42 else { return nil }
            let n = String(decoding: value, as: UTF8.self).split(separator: ".", omittingEmptySubsequences: false)
            guard n.count == 3, let pid = pid_t(n[0]), pid > 1, let seconds = UInt64(n[1]), seconds > 0, let session = pid_t(n[2]), session >= 0 else { return nil }
            let mark = Mark(pid: pid, seconds: seconds, session: session)
            return value.elementsEqual(mark.value.utf8) ? mark : nil
        }
        return nil
    }

    private static func owner(_ pid: pid_t) -> Mark? {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        let name = (String(cString: path) as NSString).lastPathComponent
        guard commands.contains(name) || interpreters.contains(name) else { return nil }
        var mib = [CTL_KERN, KERN_PROCARGS2, pid], n = 0
        guard sysctl(&mib, 3, nil, &n, nil, 0) == 0, n > 4 else { return nil }
        return withUnsafeTemporaryAllocation(byteCount: n, alignment: 8) { b in
            defer { b.initializeMemory(as: UInt8.self, repeating: 0) }
            guard sysctl(&mib, 3, b.baseAddress, &n, nil, 0) == 0, n <= b.count else { return nil }
            return read(UnsafeRawBufferPointer(rebasing: b[..<n]), executable: name)
        }
    }
    private static func pids() -> [pid_t] {
        let size = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard size > 0 else { return [] }
        var ids = [pid_t](repeating: 0, count: Int(size) / 4 + 64)
        let n = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &ids, Int32(ids.count * 4))
        return n > 0 ? Array(ids.prefix(Int(n) / 4)) : []
    }

    private struct Child {
        let pid: pid_t, start: UInt64, fraction: UInt64
        func same(_ b: proc_bsdinfo) -> Bool { b.pbi_start_tvsec == start && b.pbi_start_tvusec == fraction }
    }
    private static func signal(_ pid: pid_t, _ previous: Child?, ours: Bool) -> Child? {
        guard pid > 1, pid != getpid(), let b = info(pid), b.pbi_uid == getuid(), ours || b.pbi_ppid == 1,
              previous?.same(b) != false, let mark = owner(pid), getsid(pid) == mark.session, ours ? mark == own : mark.gone else { return nil }
        let child = Child(pid: pid, start: b.pbi_start_tvsec, fraction: b.pbi_start_tvusec)
        guard let now = info(pid), child.same(now), now.pbi_uid == getuid(), ours || now.pbi_ppid == 1,
              kill(pid, previous == nil ? SIGTERM : SIGKILL) == 0 else { return nil }
        return child
    }
    private static func report(_ children: [Child]) {
        print("helper.children.ended \(children.count)")
    }
    public static func end() async { await end(pids()) }
    static func end(_ ids: [pid_t]) async {
        let children = ids.compactMap { signal($0, nil, ours: false) }
        guard !children.isEmpty else { return }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        for c in children { _ = signal(c.pid, c, ours: false) }
        report(children)
    }
    public static func endOwn() {
        let until = ContinuousClock.now + .seconds(1)
        var children = [Child]()
        for pid in pids() {
            if ContinuousClock.now >= until - .milliseconds(100) { break }
            if let c = signal(pid, nil, ours: true) { children.append(c) }
        }
        guard !children.isEmpty else { return }
        usleep(50_000)
        for c in children {
            if ContinuousClock.now >= until { break }
            _ = signal(c.pid, c, ours: true)
        }
        report(children)
    }
}
