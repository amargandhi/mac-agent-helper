import Foundation
import HelperCore
import Security

/// What the kernel says about the process on the other end of a connection.
public struct PeerInfo: Sendable {
    /// One process, for as long as it lives: a number is used again, a number and a start time are not.
    public struct Program: Sendable, Equatable { public var pid: Int32; public var started: Double; public init(pid: Int32, started: Double = 0) { self.pid = pid; self.started = started }
        public var id: String { started > 0 ? "\(pid).\(Int64(started * 1000))" : "\(pid)" } }
    public var pid: Int32; public var agent: String?; public var agentPid: Int32?
    public var isApp: Bool; public var hasTerminal: Bool; public var overSSH: Bool
    public var fromApp = false         // MacAgentHelper, run by our own remover, from the app or from a person's window: see `Who`
    public var tool: Program?          // the agent, or else the first program above the caller that is not a shell
    public var toolHasTTY: Bool        // it runs in a terminal of its own, so it is one session. Without one it may serve several
    public var shell: Program?         // the shell nearest that program, or nearest the app or terminal
    public var line: [Program] = []    // the caller and everything above it
    public init(pid: Int32, agent: String? = nil, agentPid: Int32? = nil, isApp: Bool = false, hasTerminal: Bool = false, overSSH: Bool = false, tool: Program? = nil, toolHasTTY: Bool = true, shell: Program? = nil) {
        self.pid = pid; self.agent = agent; self.agentPid = agentPid; self.isApp = isApp; self.hasTerminal = hasTerminal; self.overSSH = overSSH
        self.tool = tool ?? agentPid.map { Program(pid: $0) }; self.toolHasTTY = toolHasTTY; self.shell = shell
    }
    /// What a thing belongs to. `named`: the caller gave its session a name, which tells sessions in one program apart.
    func program(named: Bool) -> String? { (named || toolHasTTY ? tool : nil)?.id ?? shell?.id }
}
public protocol PeerIdentifying: Sendable { func identify(fd: Int32) -> PeerInfo? }

public struct SocketPeers: PeerIdentifying {
    public init() {}
    /// nil when the other end is another user or cannot be read.
    public func identify(fd: Int32) -> PeerInfo? {
        var uid = uid_t(), gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return nil }
        var pid: pid_t = 0; var n = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &n) == 0, pid > 0 else { return nil }
        var info = Self.walk(from: pid)
        info.isApp = Self.isOwnApp(fd: fd, pid: pid)
        return info
    }

    /// One process on the way up from the caller.
    struct Step { var pid: Int32; var started = 0.0; var path: String; var arguments: [String] = []; var tty = true; var group: Int32 = 0; var shell = Shell.typed }      // group: which job it belongs to. 0: one of its own
    static func walk(from start: pid_t) -> PeerInfo {
        var steps: [Step] = [], p = start, whole = false
        let me = path(of: getpid()) as NSString, app = me.lastPathComponent == "agent-helperd" ? me.deletingLastPathComponent + "/AgentHelperApp" : nil      // as the kernel says it, like the paths below
        let remover = app.map { (($0 as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/Resources/install/uninstall.sh" }
        for _ in 0..<40 {
            guard p > 1 else { whole = p == 1; break }
            guard let k = process(p) else { break }
            let real = path(of: p), path = real.isEmpty ? k.name : real; steps.append(Step(pid: p, started: k.started, path: path, arguments: firstArguments(p), tty: k.tty, group: k.group, shell: shells.contains(command(path)) && command(path) != "login" ? Shell(firstArguments(p, most: Shell.most), remover: remover) : .typed)); p = k.parent
        }
        return judge(steps, whole: whole, app: app)
    }
    /// What a shell was started for. A window that opens a file runs a shell too, and any program can ask for one: `open -a Terminal x.command`, or a terminal's own `-e`.
    enum Shell: Equatable { case typed, script, remover
        static let most = 12
        /// Only what is known to wait for somebody's typing is taken for that. Every other word is a script, a command or something not known here.
        init(_ all: [String], remover: String?) {
            let words = all.dropFirst(), known: Set = ["--login", "--interactive", "--posix", "--noprofile", "--norc", "--no-rcs", "-nologo", "-login", "--no-config"]
            if all.isEmpty || all.count >= Self.most { self = .script }        // it could not be read whole
            else if words.allSatisfy({ w in known.contains(w.lowercased()) || w.wholeMatch(of: #/-[ilf]+/#) != nil }) { self = .typed }
            else if let file = words.first(where: { !$0.hasPrefix("-") }), words.prefix(while: { $0 != file }).allSatisfy({ $0 == "-f" }), file == remover || file.hasSuffix("/packaging/uninstall.sh") { self = .remover }
            else { self = .script }
        }
    }
    private static let shells: Set = ["zsh", "bash", "sh", "dash", "ksh", "fish", "tcsh", "csh", "nu", "pwsh", "login"]
    /// Apps whose windows only a person types in. Editors, and terminals with an agent built in, run an agent's commands in the same window, so they do not prove a person.
    private static let terminals = ["/Terminal.app/", "/iTerm.app/", "/iTerm2.app/", "/Ghostty.app/", "/Alacritty.app/", "/kitty.app/", "/WezTerm.app/"]
    private static func command(_ path: String) -> String { let n = (path as NSString).lastPathComponent.lowercased(); return n.hasPrefix("-") ? String(n.dropFirst()) : n }
    /// `steps`: the caller first. `whole`: nothing on the way up was missing. The whole way decides, so a program nobody has heard of is never taken for the owner.
    /// `app`: our own app, beside this helper.
    static func judge(_ steps: [Step], whole: Bool, app: String? = nil) -> PeerInfo {
        guard let first = steps.first else { return PeerInfo(pid: 0) }
        var info = PeerInfo(pid: first.pid); let above = steps.dropFirst()
        func program(_ s: Step) -> PeerInfo.Program { .init(pid: s.pid, started: s.started) }
        info.line = steps.map(program); info.overSSH = steps.contains { command($0.path).hasPrefix("sshd") }
        if let a = steps.first(where: { agentName(path: $0.path, args: $0.arguments) != nil }) {
            info.agent = agentName(path: a.path, args: a.arguments); info.agentPid = a.pid; info.tool = program(a); info.toolHasTTY = a.tty
            info.shell = steps.prefix { $0.pid != a.pid }.last { shells.contains(command($0.path)) }.map(program); return info
        }
        let line = above.prefix { shells.contains(command($0.path)) }, rest = above.dropFirst(line.count)
        info.shell = line.last { command($0.path) != "login" }.map(program)
        let top = rest.drop { command($0.path).hasPrefix("itermserver") }.first      // iTerm keeps its windows in a program of its own
        let isTerminal = top.map { t in terminals.contains { t.path.contains($0) } } == true
        if let t = rest.first, !isTerminal, !info.overSSH, !t.path.contains(".app/Contents/") { info.tool = program(t); info.toolHasTTY = t.tty }
        // Somebody typed it: a shell that waits for typing gives each command a job of its own. What a script runs shares the job of that script, also where the script's name does not show.
        let asked = [first] + line.prefix { $0.shell == .remover }, hands = line.dropFirst(asked.count - 1)
        func job(_ s: Step) -> Int32 { s.group == 0 ? s.pid : s.group }
        let isTyped = hands.first.map { h in command(h.path) != "login" && h.tty && (job(h) != job(asked.last!) || command(h.path) == "pwsh") } == true && hands.allSatisfy { $0.shell == .typed }
        let atWindow = whole && first.tty && isCommand(first.path) && isOurs(first.path, app) && isTerminal && isTyped
        info.hasTerminal = atWindow && asked.count == 1
        info.fromApp = atWindow && asked.count > 1 || whole && !line.isEmpty && isCommand(first.path) && app != nil && rest.first?.path == app      // the remover, from a window or from the app
        return info
    }
    /// Our own command, not another program of that name that a window was told to open. In tests there is no app beside the helper.
    private static func isOurs(_ path: String, _ app: String?) -> Bool { app.map { a in CommandName.all.contains { path == (a as NSString).deletingLastPathComponent + "/" + $0 } } ?? true }
    /// One of the two names of our command, in any case, as for every name here.
    private static func isCommand(_ path: String) -> Bool { CommandName.all.contains { $0.lowercased() == command(path) } }
    static func process(_ pid: pid_t) -> (parent: pid_t, tty: Bool, started: Double, name: String, group: pid_t)? {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]; var k = kinfo_proc(); var n = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &k, &n, nil, 0) == 0, n > 0 else { return nil }
        let t = k.kp_proc.p_starttime, name = withUnsafeBytes(of: &k.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (k.kp_eproc.e_ppid, k.kp_eproc.e_tdev != -1 && k.kp_eproc.e_tdev != 0, Double(t.tv_sec) + Double(t.tv_usec) / 1e6, name, k.kp_eproc.e_pgid)
    }
    static func path(of pid: pid_t) -> String {
        var b = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &b, UInt32(b.count)) > 0 ? String(cString: b) : ""
    }
    /// Program name and first argument only: enough to see `node …/claude`, and nothing private. More only of a shell, to tell what it was started for. None of it is kept.
    static func firstArguments(_ pid: pid_t, most: Int = 2) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]; var n = 0
        guard sysctl(&mib, 3, nil, &n, nil, 0) == 0, n > 4 else { return [] }
        var b = [UInt8](repeating: 0, count: n)
        guard sysctl(&mib, 3, &b, &n, nil, 0) == 0, n > 4 else { return [] }
        let argc = b.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        while i < n, b[i] != 0 { i += 1 }
        while i < n, b[i] == 0 { i += 1 }
        var out: [String] = []
        while i < n, out.count < min(most, Int(argc)) { let s = i; while i < n, b[i] != 0 { i += 1 }; out.append(String(decoding: b[s..<i], as: UTF8.self)); i += 1 }
        return out
    }
    /// Other agent tools, by the exact name of the command. This only gives them their name: one that is missing here is still not the owner.
    private static let others = ["grok": "grok", "cursor-agent": "cursor", "devin": "devin", "gemini": "gemini", "opencode": "opencode", "copilot": "copilot", "amp": "amp", "droid": "droid", "kiro-cli": "kiro", "cline": "cline", "openclaw": "openclaw", "aider": "aider", "goose": "goose", "qwen": "qwen", "auggie": "auggie", "crush": "crush"]
    static func agentName(path: String, args: [String]) -> String? {
        func name(_ s: String) -> String? {
            let low = s.lowercased(), last = (low as NSString).lastPathComponent
            if last == "claude" || low.contains("/claude/versions/") || low.contains("/claude-code/") { return "claude" }
            if last == "codex" || last.hasPrefix("codex-") { return "codex" }
            return last == "agy" || last == "antigravity" || low.contains("/antigravity.app/") ? "antigravity" : others[last]
        }
        if let a = name(path) ?? args.first.flatMap(name) { return a }
        // Then the script it runs. Node and Bun run the tools themselves. For a shell, a script such as codex-tidy.sh is a person's own: only a tool's exact name counts.
        guard args.count > 1, !args[1].hasPrefix("-") else { return nil }
        let runs = ["node", "bun", "deno", "electron"].contains { (path.lowercased() as NSString).lastPathComponent.hasPrefix($0) }
        let last = (args[1].lowercased() as NSString).lastPathComponent
        return runs || ["claude", "codex", "agy", "antigravity"].contains(last) || others[last] != nil ? name(args[1]) : nil
    }

    /// Our own app: the AgentHelperApp beside this helper, or the same signing team with our app's identifier.
    static func isOwnApp(fd: Int32, pid: pid_t) -> Bool {
        // As macOS says them, with no links in them. Looking a path up would ask the drive it is on, and one that hangs would hold up every other caller.
        let mine = path(of: getpid()) as NSString, theirs = path(of: pid) as NSString
        guard theirs.lastPathComponent == "AgentHelperApp" else { return false }
        if mine.lastPathComponent == "agent-helperd", mine.deletingLastPathComponent == theirs.deletingLastPathComponent { return true }
        var token = audit_token_t(); var n = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &n) == 0 else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var them: SecCode?, me: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &them) == errSecSuccess, let them,
              SecCodeCheckValidity(them, [], nil) == errSecSuccess, SecCodeCopySelf([], &me) == errSecSuccess, let me else { return false }
        guard let a = signing(them), let b = signing(me), let team = a.team, team == b.team else { return false }
        return a.id == "com.agenthelper.app"
    }
    private static func signing(_ c: SecCode) -> (id: String?, team: String?)? {
        var s: SecStaticCode?; var d: CFDictionary?
        guard SecCodeCopyStaticCode(c, [], &s) == errSecSuccess, let s, SecCodeCopySigningInformation(s, SecCSFlags(rawValue: kSecCSSigningInformation), &d) == errSecSuccess, let i = d as? [CFString: Any] else { return nil }
        return (i[kSecCodeInfoIdentifier] as? String, i[kSecCodeInfoTeamIdentifier] as? String)
    }
}
