import Darwin
import Foundation

/// The rank a program is started with. macOS starts each one at the rank of ordinary work, whoever asks for it. One that only background work needs must not stand in the way of what somebody is doing.
public enum ChildRank {
    /// Whether whoever asks now is background work.
    public static var isQuiet: Bool { Task.currentPriority <= .utility }
    public static func set(_ p: Process, isQuiet: Bool = isQuiet) { if isQuiet { p.qualityOfService = .utility } }
}

/// Runs a program that may never come back. A command that touches a dead network drive cannot always be killed,
/// so this never waits for one: at the limit it is told to stop, left behind, and the caller goes on.
public enum Abandon {
    public struct Result: Sendable { public var status: Int32?; public var out: String; public var timedOut: Bool   // out holds what arrived, even at the limit
        public init(status: Int32?, out: String, timedOut: Bool) { self.status = status; self.out = out; self.timedOut = timedOut }
        public var ok: Bool { status == 0 && !timedOut } }

    /// Output and errors come back together. `enough` ends the wait early. With `group`, everything the program started is told to stop too.
    /// `env`: all the program is told about its surroundings. Nil passes on ours.
    /// `errors`: false leaves out what it says as errors, so what comes back is only its answer.
    /// `leave`: at the limit it is not told to stop, now or when the helper starts again. For one that could be in the middle of saving something of the person's, such as `gh` renewing a login.
    public static func run(_ path: String, _ args: [String] = [], limit: TimeInterval, group: Bool = false, env: [String: String]? = nil, errors: Bool = true, leave: Bool = false, enough: ((String) -> Bool)? = nil) -> Result {
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(max(0.01, limit) * 1e9)
        var ends: [Int32] = [0, 0]; guard pipe(&ends) == 0 else { return Result(status: nil, out: "", timedOut: false) }
        let (rd, wr) = (ends[0], ends[1]); var isLeft = false; defer { if !isLeft { close(rd) } }
        var acts: posix_spawn_file_actions_t?; posix_spawn_file_actions_init(&acts); defer { posix_spawn_file_actions_destroy(&acts) }
        posix_spawn_file_actions_addopen(&acts, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&acts, wr, 1); if errors { posix_spawn_file_actions_adddup2(&acts, wr, 2) } else { posix_spawn_file_actions_addopen(&acts, 2, "/dev/null", O_WRONLY, 0) }
        var attr: posix_spawnattr_t?; posix_spawnattr_init(&attr); defer { posix_spawnattr_destroy(&attr) }
        // Nothing else is passed on: a program left behind must not hold the asker's own output open.
        // `Shell` ignores broken pipes in this process. Without the default back, the program would inherit that and complain into its output.
        var usual = sigset_t(); sigemptyset(&usual); sigaddset(&usual, SIGPIPE); posix_spawnattr_setsigdefault(&attr, &usual)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | (group ? POSIX_SPAWN_SETPGROUP : 0)))
        if ChildRank.isQuiet { posix_spawnattr_set_qos_class_np(&attr, QOS_CLASS_UTILITY) }
        var argv = ([path] + args).map { strdup($0) } + [nil]; defer { argv.forEach { free($0) } }
        var vars = (env.map { leave ? $0 : Orphans.with($0) } ?? [:]).map { strdup("\($0)=\($1)") } + [nil]; defer { vars.forEach { free($0) } }
        var pid: pid_t = 0; let rc = vars.withUnsafeMutableBufferPointer { v in posix_spawn(&pid, path, &acts, &attr, &argv, env == nil ? environ : v.baseAddress!) }; close(wr)
        guard rc == 0 else { return Result(status: nil, out: String(cString: strerror(rc)), timedOut: false) }

        _ = fcntl(rd, F_SETFL, O_NONBLOCK)
        var data = Data(), chunk = [UInt8](repeating: 0, count: 65536), code: Int32?, open = true
        // One that says far too much is ended at once, with its first 4 MB kept. Left alone it would keep `poll` returning, and a processor busy, until the limit.
        let most = 4_000_000; var tooMuch = false, asked = -1
        func drain() {
            while !tooMuch {
                let n = read(rd, &chunk, min(chunk.count, most - data.count + 1)); guard n > 0 else { if n == 0 { open = false }; return }
                tooMuch = data.count + n > most; data.append(chunk, count: min(n, most - data.count))
            }
        }
        while true {
            if open { var p = pollfd(fd: rd, events: Int16(POLLIN), revents: 0); _ = poll(&p, 1, 15); drain() } else { usleep(3000) }
            var st: Int32 = 0
            if code == nil, waitpid(pid, &st, WNOHANG) == pid { code = (st & 0x7f) == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f); if open { drain() } }
            let text = { String(decoding: data, as: UTF8.self) }
            if code != nil { return Result(status: tooMuch ? nil : code, out: text(), timedOut: false) }
            let done = !tooMuch && asked != data.count && enough?(text()) ?? false; asked = data.count
            if done || tooMuch || DispatchTime.now().uptimeNanoseconds >= end {
                if leave {
                    // It can say the rest to nobody, so that a full pipe does not hold it up.
                    isLeft = true; let left = pid; _ = fcntl(rd, F_SETFL, 0)
                    Thread.detachNewThread { var b = [UInt8](repeating: 0, count: 65536), s: Int32 = 0; while read(rd, &b, b.count) > 0 {}; close(rd); _ = waitpid(left, &s, 0) }
                    return Result(status: nil, out: text(), timedOut: !done && !tooMuch)
                }
                kill(group ? -pid : pid, SIGKILL)
                // Collected later on a thread of its own, or never, if the kernel will not let it go.
                let left = pid; Thread.detachNewThread { var s: Int32 = 0; _ = waitpid(left, &s, 0) }
                return Result(status: nil, out: text(), timedOut: !done && !tooMuch)
            }
        }
    }
}
