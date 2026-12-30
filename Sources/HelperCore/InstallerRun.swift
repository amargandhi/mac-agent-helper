import Darwin
import Foundation

/// Our installer, started so that it outlives whoever starts it: the helper for `MacAgentHelper update`, and the app for what Sparkle has put in place.
/// It says how it went in a file, and whichever helper answers afterwards reads that.
public enum InstallerRun {
    /// What the installer is given of our own surroundings. AGENTHELPER_HOME travels too: the installer refuses to run with it, and without it would take the real folders for its own.
    static func environment(_ e: [String: String]) -> [String] {
        ["HOME", "USER", "LOGNAME", "TMPDIR", "SHELL", "LANG", "SSH_AUTH_SOCK", "AGENTHELPER_HOME"].compactMap { k in e[k].map { "\(k)=\($0)" } } + ["PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
    }
    /// In a session of its own, with no part of this process left open in it.
    public static func start(_ app: URL, options: [String], log: URL) -> Bool {
        var a: posix_spawnattr_t?, f: posix_spawn_file_actions_t?; posix_spawnattr_init(&a); posix_spawn_file_actions_init(&f); defer { posix_spawnattr_destroy(&a); posix_spawn_file_actions_destroy(&f) }
        posix_spawnattr_setflags(&a, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        var none = sigset_t(), all = sigset_t(); sigemptyset(&none); sigfillset(&all); posix_spawnattr_setsigmask(&a, &none); posix_spawnattr_setsigdefault(&a, &all)
        posix_spawn_file_actions_addopen(&f, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&f, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600); posix_spawn_file_actions_addopen(&f, 2, log.path + ".err", O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addchdir_np(&f, "/")
        let e = ProcessInfo.processInfo.environment, words = ["/bin/zsh", "-f", app.appending(path: "Contents/Resources/install/deploy.sh").path, app.path, "auto", "--json"] + options
        let env = environment(e)
        var argv = words.map { strdup($0) } + [nil], envp = env.map { strdup($0) } + [nil]; defer { (argv + envp).forEach { Darwin.free($0) } }
        var pid: pid_t = 0; guard posix_spawn(&pid, "/bin/zsh", &f, &a, &argv, &envp) == 0 else { return false }
        // It is nobody's child once this process has gone. Until then its end is collected here.
        let p = pid; Thread.detachNewThread { var s: Int32 = 0; while waitpid(p, &s, 0) == -1, errno == EINTR {} }; return true
    }
}
/// How a run of our installer ended.
public struct InstallerEnd: Sendable, Equatable {
    public var result: UpdateResult, reason: UpdateReason?
    public init(result: UpdateResult, reason: UpdateReason?) { self.result = result; self.reason = reason }
    /// From the installer's own lines, see "Installing" in docs/CONTRACT.md. nil: there is no end yet.
    public static func read(_ lines: String) -> InstallerEnd? {
        struct Line: Decodable { var schema: String, stage: String, state: String, reason: String?, result: String? }
        var why: String?, end: String?
        for l in lines.split(separator: "\n") {
            guard let x = try? JSONDecoder().decode(Line.self, from: Data(l.utf8)), x.schema == "agentbar-install/1" else { continue }
            if x.stage == "total" { end = x.result ?? "" } else if x.state == "failed", why == nil { why = x.reason }
        }
        guard let end else { return nil }
        let reason: UpdateReason? = switch why {
        case nil: nil
        case "newer": .lower; case "signature": .signature; case "space": .space; case "old_macos": .oldSystem; case "signed_out": .signedOut; case "login_items": .loginItems; case "no_answer": .noAnswer; case "busy": .busy; case "unreachable": .offline
        default: .other
        }
        switch end {
        case "installed", "updated", "repaired": return .init(result: .updated, reason: reason)
        case "same": return .init(result: .current, reason: nil)
        // Not the fault of that version: it can go in once there is room.
        case "restored" where why == "space": return .init(result: .refused, reason: .space)
        case "restored": return .init(result: .putBack, reason: reason ?? .other)
        case "unchanged": return why == "busy" ? .init(result: .waiting, reason: .busy) : why == "unreachable" ? .init(result: .away, reason: nil) : .init(result: .refused, reason: reason ?? .other)
        default: return .init(result: .unfinished, reason: reason ?? .other)
        }
    }
}
