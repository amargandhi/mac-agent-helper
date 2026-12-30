import Foundation

/// The rules that decide what counts as an agent. Pure, so they can be tested without real processes.
enum AgentRules {
    enum Shape: Equatable { case session, server }   // server: one process that can carry several chats, or none

    /// What a program could be, from its path alone. `languageServer` is always a server, so its arguments are never looked at.
    enum Kind: Sendable { case claude, script, bun, codex, agy, languageServer, grok, devin
        var tool: String { switch self { case .claude, .script, .bun: "claude"; case .codex: "codex"; case .agy, .languageServer: "antigravity"; case .grok: "grok"; case .devin: "devin" } } }
    static func kind(path: String) -> Kind? {
        guard let slash = path.utf8.lastIndex(of: 47) else { return nil }
        let exe = path[path.index(after: slash)...]
        if exe == "claude" || path.contains("/claude/versions/") { return .claude }
        if exe == "node" { return .script }
        if exe == "bun" { return .bun }
        if exe == "codex" || (exe.hasPrefix("codex-") && path.contains("/vendor/") && !exe.contains("host")) { return .codex }
        if exe == "agy" { return .agy }
        // Grok's own installer names the file by its version. The same file is also Cursor's command, so the name it was started by decides.
        if exe == "grok" || (exe.hasPrefix("agent-host-") && path.contains("/.grok/")) { return .grok }
        if exe == "devin" { return .devin }
        if exe.hasPrefix("language_server"), path.lowercased().contains("antigravity") { return .languageServer }
        return nil
    }

    /// Session, server, or nil for neither. Reads word by word and stops at the first command: what follows can be the owner's own prompt.
    static func shape(_ kind: Kind, _ words: inout AgentWords) -> Shape? {
        words.skip()                                                        // the program's own name
        let isGrok = words.lastIs("grok") || words.lastEnds("/grok")
        switch kind {
        case .languageServer: return .server
        case .claude: return words.next(claudeSide) == .known ? nil : .session
        case .script, .bun:
            while true {
                switch words.next(kind == .bun ? ["run", "-e", "--eval", "-p", "--print"] : ["-e", "--eval", "-p", "--print"], valued: scriptValues, part: "@anthropic-ai/claude-code/") {
                case .part: return words.next(claudeSide) == .known ? nil : .session
                case .option: continue
                case .valued: words.skip()
                case .known: if words.lastIs("run") { continue }; return nil     // code given on the command line, not a script
                case .other, .end: return nil
                }
            }
        case .codex:
            var unsure = false
            while true {
                switch words.next(codexSide + ["app-server", "--"], valued: codexValues) {
                case .known: return words.lastIs("app-server") ? .server : words.lastIs("--") ? .session : nil
                case .valued: words.skip(); unsure = false
                case .option: unsure = true
                // After an option not known here, a word can be its value. Then the next word may still be the command.
                case .other: if unsure, !["exec", "e", "resume", "fork", "review"].contains(where: words.lastIs) { unsure = false; if words.next(["app-server"]) == .known { return .server } }; return .session
                case .part, .end: return .session
                }
            }
        case .agy:
            var hub = false
            while true {
                switch words.next(["--hub", "--remote-agent", "server", "acp", "remote-control"] + agySide, valued: agyValues) {
                case .known where words.lastIs("--hub"): hub = true
                case .known: return words.lastIs("server") || words.lastIs("acp") || words.lastIs("remote-control") ? .server : nil     // a remote agent works somewhere else
                case .valued: words.skip()
                case .option: continue
                case .part, .other, .end: return hub ? .server : .session
                }
            }
        case .grok:
            guard isGrok else { return nil }
            while true {
                switch words.next(["--", "agent", "agent-host", "ah", "leader", "worker"] + grokSide, valued: grokValues) {
                case .known: return words.lastIs("--") ? .session : ["agent", "agent-host", "ah", "leader", "worker"].contains(where: words.lastIs) ? .server : nil
                case .valued: words.skip()
                case .option: continue
                case .part, .other, .end: return .session
                }
            }
        case .devin:
            var first = true           // the command comes first; --cloud can stand anywhere before "--"
            while true {
                switch words.next(["--", "--cloud"] + (first ? ["acp"] + devinSide : []), valued: devinValues) {
                case .known: return words.lastIs("--") ? .session : words.lastIs("acp") ? .server : nil
                case .valued: words.skip()
                case .option: continue
                case .part, .other: first = false
                case .end: return .session
                }
            }
        }
    }
    private static let claudeSide = ["mcp", "daemon", "doctor", "update", "install", "config", "setup-token", "auth", "plugin", "--version", "--claude-in-chrome-mcp", "--chrome-native-host", "--computer-use-mcp"]
    private static let codexSide = ["mcp-server", "mcp", "login", "logout", "sandbox", "completion", "features", "--version", "exec-server", "debug"]
    private static let codexValues = ["-c", "--config", "--enable", "--disable", "--remote", "--remote-auth-token-env", "--env", "-i", "--image", "-m", "--model", "--local-provider", "-p", "--profile", "-s", "--sandbox", "-C", "--cd", "--add-dir", "-a", "--ask-for-approval"]
    private static let agySide = ["agent", "agents", "changelog", "conversations", "help", "install", "login", "logout", "mcp", "mic-serve", "models", "plugin", "plugins", "update", "usage", "-h", "--help", "--version"]
    private static let agyValues = ["--add-dir", "--agent", "--conversation", "-r", "--resume", "--effort", "--hub-port", "-i", "--prompt-interactive", "-p", "--print", "--prompt", "--input-format", "--output-format", "--json-schema", "--log-file", "--mode", "--model", "--print-timeout", "--project", "--settings"]
    private static let grokSide = ["about", "automations", "bedrock", "clone", "cloud", "completions", "dashboard", "doctor", "du", "disk-usage", "env", "export", "generate-rule", "rule", "help", "import", "inspect", "login", "logout", "mcp", "memory", "models", "persist", "plugin", "sessions", "setup", "team", "trace", "update", "usage", "version", "v", "whoami", "worktree", "wrap", "-h", "--help", "-v", "--version"]
    private static let grokValues = ["--add-dir", "--agent", "--agents", "--allow", "--allowedTools", "--allowed-tools", "--cwd", "--debug-file", "--deny", "--disallowedTools", "--disallowed-tools", "--json-schema", "--leader-socket", "-m", "--model", "--max-turns", "--output-format", "--permission-mode", "--prompt-file", "--prompt-json", "--reasoning-effort", "--effort", "--rules", "--append-system-prompt", "-s", "--session-id", "--sandbox", "--system-prompt", "--system-prompt-file", "--system-prompt-override", "--tools", "--worktree-ref", "--ref"]
    private static let devinSide = ["cloud", "connect", "ssh", "forward", "worker", "auth", "mcp", "models", "rules", "skills", "plugins", "migrate", "list", "ls", "setup", "sandbox", "computer-use", "doctor", "airgap", "diagnostics", "update", "version", "uninstall", "help", "-h", "--help", "-V", "--version"]
    private static let devinValues = ["--model", "--permission-mode", "--prompt-file", "--config"]
    private static let scriptValues = ["-r", "--require", "--import", "--loader", "--experimental-loader", "-C", "--conditions", "--cwd", "--preload"]

    /// Names the app an agent runs in, from its parents' program paths, nearest first.
    static func hostName(parentPaths: [String]) -> String {
        for p in parentPaths {
            if let app = appName(in: p) { return app }
            let exe = (p as NSString).lastPathComponent
            if exe == "sshd" || exe.hasPrefix("sshd-") { return "SSH" }
            if exe == "tmux" || exe == "screen" { return exe }
        }
        return "unknown"
    }
    /// The outermost app in a path, so a helper inside T3 Code still reads as T3 Code.
    static func appName(in path: String) -> String? {
        guard let part = path.split(separator: "/").first(where: { $0.hasSuffix(".app") }) else { return nil }
        let name = String(part.dropLast(4))
        if name == "claude" || name == "CodexCLI" { return nil }   // the tool's own wrapper, not a host
        return name.replacingOccurrences(of: " (Beta)", with: "")
    }

    /// What the owner would call the program doing the work. The ChatGPT app carries its own copy of Codex, which is the Codex Mac app.
    /// T3 Code and terminals start the Codex command line instead.
    static func product(tool: String, host: String) -> String? {
        switch tool {
        case "claude": "Claude Code"
        case "codex": host == "ChatGPT" || host == "Codex" ? "Codex app" : "Codex CLI"
        case "antigravity": "Antigravity"
        case "grok": "Grok Build"
        case "devin": "Devin CLI"
        default: nil
        }
    }

    static let recent: TimeInterval = 90
    static let stillOpen: TimeInterval = 30 * 60
    /// Working means: the chat file is being written, or something the agent started is really using the processor
    /// and the chat was active in the last half hour. A quiet open window is neither.
    /// Without a write there is only the processor. Having just started is not work, and a date in the future is no date.
    static func busy(lastWrite: Date?, started: Date? = nil, treeCPU: Double, now: Date) -> Bool {
        guard let lastWrite, now.timeIntervalSince(lastWrite) >= -60 else { return treeCPU >= (started.map { now.timeIntervalSince($0) < stillOpen } == true ? 20 : 40) }
        let age = now.timeIntervalSince(lastWrite)
        return age < recent || (age < stillOpen && treeCPU >= 20)
    }
    /// What Claude Code writes beside status "waiting" when it stops for a person: a tool or plan to approve, a question to answer, a sandbox or
    /// a worker's request to allow. Read from its own sessions file on 30 December 2026, version 2.1.358.
    static let claudeAsks: Set<String> = ["permission prompt", "input needed", "sandbox request", "worker request"]
    /// Whether a Claude Code session is asking the owner something now. The owner's rule, 30 December 2026: "i only want to see something here if
    /// there is a thread asking for a question or approval". So a dialog the owner opened, such as /usage, /config, /model or /resume
    /// ("dialog open"), is not asking, and nor is a session at its prompt or done with its turn. A wait for something not named here is not known to
    /// ask, so it is nil and is never shown as a question.
    static func claudeAsking(status: String?, waitingFor: String?) -> Bool? {
        guard let status else { return nil }
        guard status == "waiting" else { return false }
        guard let w = waitingFor?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        return claudeAsks.contains(w) ? true : w == "dialog open" ? false : nil
    }
    /// Claude Code says itself whether it is mid-turn, which covers a long quiet command. When it says it is done or waits for the owner, its chat being
    /// written just before that is not work any more. A sub-agent or a program it started still is.
    static func claudeBusy(status: String?, statusAt: Date?, own: Date?, children: Date?, started: Date, treeCPU: Double, now: Date) -> Bool {
        if status == "busy" { return true }
        if let c = children, busy(lastWrite: c, treeCPU: treeCPU, now: now) { return true }
        if status == "idle" || status == "waiting", let own, let at = statusAt, own <= at.addingTimeInterval(10) {
            return treeCPU >= 20 && (0..<stillOpen).contains(now.timeIntervalSince(own))
        }
        return busy(lastWrite: own, started: started, treeCPU: treeCPU, now: now)
    }
}

/// Walks a program's arguments as the kernel gives them: a count, the program's path, then each argument with a zero after it, then the environment.
/// Words are compared as bytes and never copied, and nothing past the last word asked for is looked at.
struct AgentWords {
    enum Word { case known, part, valued, option, other, end }
    private let b: UnsafeRawBufferPointer; private var at: Int, left: Int, last = 0..<0
    private(set) var seen = 0                 // how many words were looked at, for the tests
    init(_ b: UnsafeRawBufferPointer) {
        self.b = b; at = min(4, b.count); left = b.count >= 4 ? Int(b.loadUnaligned(as: Int32.self)) : 0
        while at < b.count, b[at] != 0 { at += 1 }
        while at < b.count, b[at] == 0 { at += 1 }
    }
    mutating func skip() { _ = step() }
    private mutating func step() -> Bool {
        guard left > 0, at < b.count else { return false }
        let end = memchr(b.baseAddress! + at, 0, b.count - at).map { b.baseAddress!.distance(to: UnsafeRawPointer($0)) } ?? b.count
        last = at..<end; at = end + 1; left -= 1; seen += 1; return true
    }
    func lastIs(_ s: String) -> Bool { var s = s; return s.withUTF8 { u in u.count == last.count && memcmp(u.baseAddress!, b.baseAddress! + last.lowerBound, u.count) == 0 } }
    func lastEnds(_ s: String) -> Bool { var s = s; return s.withUTF8 { u in u.count <= last.count && memcmp(u.baseAddress!, b.baseAddress! + last.upperBound - u.count, u.count) == 0 } }
    mutating func next(_ known: [String], valued: [String] = [], part: StaticString? = nil) -> Word {
        guard step() else { return .end }
        if known.contains(where: lastIs) { return .known }
        if valued.contains(where: lastIs) { return .valued }
        if !last.isEmpty, b[last.lowerBound] == 45 { return .option }
        if let part, memmem(b.baseAddress! + last.lowerBound, last.count, part.utf8Start, part.utf8CodeUnitCount) != nil { return .part }
        return .other
    }
}
