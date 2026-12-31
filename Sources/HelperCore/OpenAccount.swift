import Foundation

// Opening one account in the tool it belongs to: which folder, which Mac, and the exact command.
// Only the folder is chosen. No login is read, copied, printed or passed on. See "Open an account" in docs/CONTRACT.md.

public struct OpenProject: Codable, Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String, at: Date?
    public var chats: Bool               // this account's own folder holds a chat from here, so the last one can be carried on
    public init(path: String, at: Date?, chats: Bool) { self.path = path; self.at = at; self.chats = chats }
}
public struct OpenMac: Codable, Sendable, Hashable, Identifiable { public var id: String, title: String
    public init(id: String, title: String) { self.id = id; self.title = title } }

/// One account on one Mac, as that Mac's helper knows it.
public struct OpenPlace: Codable, Sendable, Equatable {
    public var account: String, provider: Provider, name: String
    public var mac: OpenMac, host: String?       // host: the SSH name that answers. nil: this Mac
    public var folder: String?                   // the tool's settings folder. nil: its normal one, which needs no variable
    public var tool: String?, agentbar: String?  // full paths there. nil: not installed there
    public var projects: [OpenProject]
    public var macs: [OpenMac]                   // every Mac the account is signed in on
    public var normal: String?                   // the name of the account in the tool's normal folder on this Mac
    public var asker: String?                    // who the helper says is asking: an agent's name, "owner" or "unknown"
    public init(account: String, provider: Provider, name: String, mac: OpenMac, host: String? = nil, folder: String? = nil, tool: String? = nil, agentbar: String? = nil, projects: [OpenProject] = [], macs: [OpenMac] = [], normal: String? = nil, asker: String? = nil) {
        self.account = account; self.provider = provider; self.name = name; self.mac = mac; self.host = host; self.folder = folder; self.tool = tool; self.agentbar = agentbar; self.projects = projects; self.macs = macs; self.normal = normal; self.asker = asker
    }
}
/// What the owner picked. Kept per account by the app.
public struct OpenChoice: Codable, Sendable, Equatable {
    public var mac: String?, project: String?, carryOn: Bool, app: String?
    public init(mac: String? = nil, project: String? = nil, carryOn: Bool = false, app: String? = nil) { self.mac = mac; self.project = project; self.carryOn = carryOn; self.app = app }
}

extension Provider {
    /// The variable each maker documents for a second settings folder. Antigravity's command has none.
    public var folderVariable: String? { switch self { case .claude: "CLAUDE_CONFIG_DIR"; case .codex: "CODEX_HOME"; default: nil } }
    public var command: String { switch self { case .claude: "claude"; case .codex: "codex"; case .antigravity: "agy"; case .grok: "grok"; case .gemini: "gemini"; case .opencode: "opencode"; case .copilot: "copilot"; case .muse: "muse" } }
    /// Every copy of the command on this Mac, the owner's own first. The Gemini app brings Antigravity's with it, signed in as the app is.
    public func commands(home: String = NSHomeDirectory()) -> [String] {
        let more = self == .antigravity ? ["/Applications", home + "/Applications"].map { $0 + "/Gemini.app/Contents/Helpers/agy" } : []
        return ([Shell.find(command)].compactMap { $0 } + more).filter { FileManager.default.isExecutableFile(atPath: $0) }
    }
    public var commandTitle: String { switch self { case .claude: "Claude Code"; case .codex: "Codex"; default: title } }
    /// The tool's own way to go on with the last chat in the folder it is started in.
    public var carryOn: [String] { switch self { case .claude, .antigravity: ["--continue"]; case .codex: ["resume", "--last"]; default: [] } }      // newer tools: not known, so nothing is guessed
    /// Variables that make the tool use something other than the account in its folder. Looked for by name, never read.
    public var overrides: [String] { switch self { case .claude: ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN"]; case .codex: ["CODEX_ACCESS_TOKEN"]; case .antigravity: []; default: [] } }
    /// The maker's own way to sign in. This app only starts it, and only when the person asks. Over SSH there is no browser of its own, so Codex gives a code to type in on any Mac.
    public func signIn(far: Bool) -> [String]? { switch self { case .claude: ["auth", "login"]; case .codex: far ? ["login", "--device-auth"] : ["login"]; case .antigravity: nil; default: nil } }
    /// Asks the tool itself whether it can see a sign-in: 0 is yes, 1 is no.
    public var signInCheck: [String]? { switch self { case .claude: ["auth", "status", "--json"]; case .codex: ["login", "status"]; default: nil } }
}

/// Put the hybrids ahead of macOS's system preference. The caret keeps OpenSSH's fallback list.
package enum SSHDefaults {
    package static let keyExchange = ["-o", "KexAlgorithms=^mlkem768x25519-sha256,sntrup761x25519-sha512"]
}

public enum OpenAccount {
    /// Ids are made by the app: a provider, a slash, and letters, digits or dashes. Nothing else reaches a command.
    public static func isAccount(_ s: String) -> Bool {
        let p = s.split(separator: "/", omittingEmptySubsequences: false); guard p.count == 2, Provider(rawValue: String(p[0])) != nil, (1...80).contains(p[1].utf8.count) else { return false }
        return p[1].utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
    /// A complete path with nothing hidden in it. Quoting keeps every other character harmless, but a terminal acts on control characters.
    public static func isFolder(_ s: String) -> Bool {
        s.hasPrefix("/") && s.utf8.count <= 1000 && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) }
    }
    /// ssh reads a host that starts with "-" as an option.
    public static func isHost(_ s: String) -> Bool {
        guard let f = s.utf8.first, f != 45, s.utf8.count < 200 else { return false }
        return s.utf8.allSatisfy { (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || [46, 95, 45, 64, 58].contains($0) }
    }
    static func check(_ p: OpenPlace, project: String?) throws {
        func no(_ what: String) -> Failure { Failure(.failed, "\(what) cannot be used in a command. Nothing was opened.", fix: "Rename it, or open the account yourself.") }
        guard isAccount(p.account), p.account.hasPrefix(p.provider.rawValue + "/") else { throw no("This account's id") }
        guard p.folder.map(isFolder) ?? true, p.folder == nil || p.provider.folderVariable != nil else { throw no("The name of this account's folder") }
        guard p.tool.map(isFolder) ?? true, p.agentbar.map(isFolder) ?? true else { throw no("The path of a command") }
        guard project.map(isFolder) ?? true else { throw no("The name of that project folder") }
        guard p.host.map(isHost) ?? true else { throw no("The SSH name of that Mac") }
    }

    // MARK: Words for a shell
    /// One word for sh, bash or zsh. Everything but plain letters goes in single quotes, where nothing is special but the quote itself.
    public static func word(_ s: String) -> String {
        let plain = !s.isEmpty && s.utf8.first != 61 && s.utf8.allSatisfy { (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || [47, 46, 95, 45, 58, 44, 61, 64].contains($0) }
        if plain { return s }
        // Byte by byte: searching a String for ' misses one that is followed by a combining accent.
        var out: [UInt8] = [39]; for b in s.utf8 { if b == 39 { out += [39, 92, 39, 39] } else { out.append(b) } }; out.append(39)
        return String(decoding: out, as: UTF8.self)
    }
    public static func line(_ words: [String]) -> String { words.map(word).joined(separator: " ") }

    static let sshOptions = SSHDefaults.keyExchange + ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15", "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes"]
    /// For another Mac: ssh with one command, quoted again for the shell at the far end. Keys and host checks are the owner's own.
    public static func ssh(_ host: String, _ remote: String) -> [String] { ["/usr/bin/ssh", "-t"] + sshOptions + ["--", host, remote] }

    /// The command to paste, or for an agent to run. `isSet`: whether the shell it runs in has a variable that would point the tool elsewhere. Not known for text to paste or on another Mac, so it is taken away there.
    public static func command(_ p: OpenPlace, project: String? = nil, carryOn: Bool = false, trial: Bool = false, isSet: (String) -> Bool = { _ in true }) throws -> String {
        try check(p, project: project)
        guard let tool = p.tool else { throw missing(p) }
        var s = project.map { "cd " + word($0) + " && " } ?? ""
        if let v = p.provider.folderVariable {
            if let f = p.folder { s += v + "=" + word(f) + " " } else if p.host != nil || isSet(v) { s += "/usr/bin/env -u \(v) " }
        }
        s += line([tool] + (trial ? ["--version"] : carryOn ? p.provider.carryOn : []))        // a trial never goes on with a chat
        guard let h = p.host else { return s }
        return line(["ssh", "-t"] + sshOptions + ["--", h, s])
    }
    public static func missing(_ p: OpenPlace) -> Failure {
        Failure(.notFound, "The \(p.provider.command) command was not found on “\(Text.safe(p.mac.title, max: 30))”. Nothing was opened.", fix: "Install \(p.provider.commandTitle) there, or open the app.")
    }

    // MARK: A terminal window
    /// The words after `MacAgentHelper` for a window. The window runs our own command, which then asks the helper for the folder,
    /// so no folder or account name is written into the file unless the owner picked a project.
    public static func windowWords(_ p: OpenPlace, _ c: OpenChoice, trial: Bool = false) throws -> [String] {
        try check(p, project: c.project)
        if p.host != nil, !isMac(p.mac.id) { throw Failure(.failed, "The id of that Mac cannot be used in a command. Nothing was opened.") }
        return ["open", p.account, "--here", "--window"] + (p.host == nil && !isMac(p.mac.id) ? [] : ["--on", p.mac.id]) + (c.project.map { ["--in", $0] } ?? []) + (c.carryOn ? ["--continue"] : []) + (trial ? ["--try"] : [])
    }
    static func isMac(_ s: String) -> Bool { !s.hasPrefix("-") && isHost(s) }

    /// The `MacAgentHelper` beside whichever of our programs is running.
    public static var agentbar: String? {
        Bundle.main.executableURL.flatMap { CommandName.inside($0.deletingLastPathComponent()) }
    }

    /// Only the owner can read it, it holds no login, and the first thing it does is remove itself.
    public static func file(agentbar: String, words: [String], in folder: URL = folder) throws -> URL {
        guard isFolder(agentbar) else { throw Failure(.failed, "The path of MacAgentHelper cannot be used in a command. Nothing was opened.") }
        return try file("open one account", "exec \(line([agentbar] + words))", in: folder)
    }
    private static func file(_ what: String, _ run: String, in folder: URL) throws -> URL {
        try prepare(folder); sweep(folder)
        let u = folder.appending(path: "open-\(UUID().uuidString.lowercased()).command")
        let text = "#!/bin/zsh -f\n# Made by Mac Agent Helper to \(what). It holds no login and removes itself.\n/bin/rm -f -- \(word(u.path))\n\(run)\n"
        // Made new, never through a link, and private from the first byte.
        let fd = Darwin.open(u.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o700); guard fd >= 0 else { throw notWritten }
        defer { close(fd) }; let d = Array(text.utf8)
        guard fchmod(fd, 0o700) == 0, write(fd, d, d.count) == d.count else { unlink(u.path); throw notWritten }
        return u
    }
    // MARK: Signing in again
    public static let unlockNote = "To unlock it for this window, macOS asks for this Mac's login password. Mac Agent Helper never sees it."
    /// The maker's own command in the person's own login shell, as when they type it. `host`: the SSH name of another Mac. There macOS keeps the keychain locked, where Claude Code puts its sign-in, so macOS asks for it first.
    public static func signInLine(_ p: Provider, host: String?, shell: String? = ProcessInfo.processInfo.environment["SHELL"]) throws -> String {
        guard let words = p.signIn(far: host != nil) else { throw Failure(.failed, "\(p.title) has no command for signing in. Nothing was opened.", fix: "Open \(p.title) yourself.") }
        let run = line([p.command] + words)
        guard let host else {
            let own = shell.flatMap { ["zsh", "bash"].contains(($0 as NSString).lastPathComponent) && isFolder($0) ? $0 : nil } ?? "/bin/zsh"
            return line([own, "-l", "-i", "-c", run])
        }
        guard isHost(host) else { throw Failure(.failed, "The SSH name of that Mac cannot be used in a command. Nothing was opened.") }
        let open = p == .claude ? "echo \(word(unlockNote)); /usr/bin/security unlock-keychain && " : ""
        return line(ssh(host, open + line(["/bin/zsh", "-l", "-i", "-c", run])))
    }
    public static func signInFile(_ p: Provider, host: String?, in folder: URL = folder) throws -> URL {
        try file("sign in to \(p.commandTitle)", "\(try signInLine(p, host: host)) || { print -r -- 'Press Return to close.'; read }", in: folder)
    }
    /// Opens a window in which the person signs in. The caller has checked that a person asked.
    public static func openSignIn(_ p: Provider, host: String?, in t: TerminalApp) async throws { try await open(try signInFile(p, host: host), in: t) }
    private static func open(_ f: URL, in t: TerminalApp) async throws {
        let r = await Shell.run("/usr/bin/open", Terminals.arguments(t, file: f.path), timeout: 20)
        guard r.ok else { try? FileManager.default.removeItem(at: f); throw Failure(.failed, "\(t.title) did not open: “\(Text.safe(r.err, max: 120))”.", fix: "Choose another terminal.") }
    }

    static let notWritten = Failure(.failed, "The command file could not be written. Nothing was opened.", fix: "Check the free space on this Mac.")
    /// macOS keeps this folder for one user. It has no spaces, which some terminals cannot take.
    public static var folder: URL { FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "agenthelper-open", directoryHint: .isDirectory) }
    private static func prepare(_ f: URL) throws {
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var s = stat(); guard lstat(f.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, s.st_uid == getuid(), chmod(f.path, 0o700) == 0 else { throw notWritten }
    }
    /// A window that never ran leaves its file. Ten minutes covers a terminal that stops to ask first.
    public static func sweep(_ f: URL = folder, now: Date = Date()) {
        for n in (try? FileManager.default.contentsOfDirectory(atPath: f.path)) ?? [] where n.hasPrefix("open-") && n.hasSuffix(".command") {
            let u = f.appending(path: n); if let d = try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date, now.timeIntervalSince(d) > 600 { try? FileManager.default.removeItem(at: u) }
        }
    }

    /// Opens the window. The caller has checked that a person asked.
    public static func openWindow(_ p: OpenPlace, _ c: OpenChoice, in t: TerminalApp, trial: Bool = false) async throws {
        guard p.tool != nil else { throw missing(p) }
        guard let bar = agentbar else { throw Failure(.failed, "The MacAgentHelper command is missing from the app. Nothing was opened.", fix: "Install Mac Agent Helper again.") }
        try await open(try file(agentbar: bar, words: try windowWords(p, c, trial: trial)), in: t)
    }
}
