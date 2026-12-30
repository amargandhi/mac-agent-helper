import Darwin
import Foundation
import HelperCore

/// `MacAgentHelper open`: for the owner at a terminal it opens an account. For an agent it only says how, because a window nobody asked for is rude.
struct OpenCommand {
    static let help = """
    MacAgentHelper open ACCOUNT [--on MAC] [--in FOLDER] [--continue] [--app] [--here] [--try]
    ACCOUNT is the name shown in the menu, an email, an id, or claude, codex or antigravity when there is one account.
    For the owner in a terminal this opens a window with that account's tool. For an agent it prints the exact command and opens nothing.
      --on MAC      use the account on that Mac, over SSH    --in FOLDER    start in this folder
      --continue    go on with the last chat in that folder    --app    the maker's app, which keeps its own sign-in
      --here        use this window instead of a new one       --try    show the tool's version, not a chat
    The terminal is the one used most. To choose: MacAgentHelper setup set accounts.terminal=ghostty
    It never signs in or out, and never reads a login.
    """
    struct Asked: Equatable { var account = "", on: String?, folder: String?, carryOn = false, app = false, here = false, window = false, trial = false, id = "r_open"
        /// The same command once more, without the window: that has been opened.
        var again: [String] { ["open", account] + (here ? ["--here"] : []) + (on.map { ["--on", $0] } ?? []) + (folder.map { ["--in", $0] } ?? []) + (carryOn ? ["--continue"] : []) + (app ? ["--app"] : []) + (trial ? ["--try"] : []) + ["--id", id] }
    }

    static func parse(_ argv: [String]) throws -> Asked {
        var o = try Options(argv); _ = o.pop(); var a = Asked(); _ = try o.flag("json"); if let id = o.take("id") { a.id = id }
        a.account = try o.required("account", positional: true); a.on = o.take("on"); a.folder = o.take("in").map(full)
        a.carryOn = try o.flag("continue"); a.app = try o.flag("app"); a.here = try o.flag("here"); a.window = try o.flag("window"); a.trial = try o.flag("try"); try o.finish()
        if let m = a.on, !safeMac(m) { throw usage("Invalid Mac name.") }
        if let f = a.folder, !OpenAccount.isFolder(f) { throw usage("That folder's name cannot be used in a command.", "Give a full path without hidden characters.") }
        if a.app, a.on != nil || a.folder != nil || a.carryOn || a.here { throw usage("--app only opens the app on this Mac.", "Leave out the other options.") }
        if a.app, a.trial { throw usage("--try shows the version of the account's tool. The app has none to show here.", "Leave out --app or --try.") }
        return a
    }
    /// A full path, without following links: `cd` does that itself.
    static func full(_ s: String) -> String { s.hasPrefix("/") ? s : s.hasPrefix("~") ? (s as NSString).expandingTildeInPath : ((FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(s) as NSString).standardizingPath }

    static func answer(_ argv: [String]) throws -> Answer {
        let a = try parse(argv), env = ProcessInfo.processInfo.environment, caller = callerFrom(env)
        if a.window { Window.start(a) }               // does not come back
        let r = Command(request: Request(id: a.id, verb: "open-account", args: ["account": .string(a.account), "timeout_s": 25].merging(a.on.map { ["mac": .string($0)] } ?? [:]) { $1 }, caller: caller), json: false, requireLive: true).run()
        guard r.error == nil else { return r }
        guard let p = r.data.flatMap({ try? Wire.decode(OpenPlace.self, from: $0) }) else { throw Failure(.failed, "The helper sent an answer this command cannot read. Nothing was opened.", fix: "Install the same version of both.") }
        let person = isPerson(caller, asker: p.asker, terminal: isatty(0) == 1 && isatty(1) == 1)
        if a.here, person { try Here.run(p, a) }         // does not come back
        if a.app { return try app(p, open: person && env["SSH_CONNECTION"] == nil, a.id) }
        let line = try OpenAccount.command(p, project: a.folder, carryOn: a.carryOn, trial: a.trial) { env[$0] != nil }
        guard person, env["SSH_CONNECTION"] == nil else { return Answer(req: a.id, text: line, data: .object(["command": .string(line), "opened": false])) }
        guard let c = Command(request: Request(verb: "config", caller: caller), json: false, requireLive: true).run().data, let t = Terminals.pick(c["terminal"]?.string, from: Terminals.installed()) else { throw Failure(.failed, "No terminal was found. Nothing was opened.") }
        try waitFor { try await OpenAccount.openWindow(p, OpenChoice(mac: p.mac.id, project: a.folder, carryOn: a.carryOn), in: t, trial: a.trial) }
        return Answer(req: a.id, text: "Opened “\(p.name)” in \(t.title)\(p.host == nil ? "" : ", on \(quoted(p.mac.title))").", data: .object(["command": .string(line), "opened": true]))
    }
    /// The shell's own marks, then what the helper saw in the parent processes, then whether anyone is at the keyboard.
    static func isPerson(_ c: Caller, asker: String?, terminal: Bool) -> Bool { terminal && c.agent == "unknown" && ["owner", "unknown"].contains(asker) }

    private static func app(_ p: OpenPlace, open: Bool, _ id: String) throws -> Answer {
        let all = AccountApp.all(for: p.provider, on: p); guard let app = all.first else { throw Failure(.notFound, "\(p.provider.title) is not installed as an app on this Mac. Nothing was opened.") }
        let line = OpenAccount.line(["open", "-a", app.path])
        guard open else { return Answer(req: id, text: line + "\n# \(app.title): \(app.said(p)).", data: .object(["command": .string(line), "opened": false])) }
        try waitFor { try await app.open() }
        return Answer(req: id, text: "Opened \(app.title). \(app.said(p)).", data: .object(["command": .string(line), "opened": true]))
    }
    private static func waitFor(_ f: @escaping @Sendable () async throws -> Void) throws {
        let s = DispatchSemaphore(value: 0), box = Box(); Task.detached { do { try await f() } catch { box.error = error }; s.signal() }; s.wait()
        if let e = box.error { throw e }
    }
    private final class Box: @unchecked Sendable { var error: Error? }
}

/// The window's first step: start the owner's own login shell, so the tool gets the same PATH as when they type its name.
enum Window {
    static func words(_ a: OpenCommand.Asked, shell: String?, me: String) -> [String] {
        let sh = shell.flatMap { ["zsh", "bash"].contains(($0 as NSString).lastPathComponent) && $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        // The command arrives as separate words. The shell reads only the fixed text.
        return [sh, "-l", "-i", "-c", #"exec "$0" "$@""#, me] + a.again
    }
    static func start(_ a: OpenCommand.Asked) -> Never {
        setenv(Here.mark, "1", 1); let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
        Here.exec(words(a, shell: ProcessInfo.processInfo.environment["SHELL"], me: me))
    }
}

/// Turns this process into the account's tool.
enum Here {
    static let mark = "AGENTHELPER_WINDOW"        // set in a window this app opened, so a message can be read before it closes

    static func run(_ p: OpenPlace, _ a: OpenCommand.Asked) throws -> Never {
        do { try go(p, a) } catch {
            let f = error as? Failure ?? Failure(.failed, "\(error)")
            if getenv(mark) == nil { throw f }
            say("\(f.message)\(f.fix.map { "\n\($0)" } ?? "")"); pause("Press Return to close."); exit(f.code.exit)
        }
    }
    private static func go(_ p: OpenPlace, _ a: OpenCommand.Asked) throws -> Never {
        if p.host != nil {
            guard p.tool != nil else { throw OpenAccount.missing(p) }
            say("\(p.provider.commandTitle), “\(p.name)”, on “\(Text.safe(p.mac.title, max: 30))”. Connecting…")
            let words = try far(p, a); if getenv(mark) == nil { exec(words) }
            // Waited for, so that a failed connection can be read before the window goes. 255 is ssh's own word for that.
            let code = spawn(words); if code == 255 { say("The connection to “\(Text.safe(p.mac.title, max: 30))” failed or was lost."); pause("Press Return to close.") }; exit(code)
        }
        guard let tool = p.tool else { throw OpenAccount.missing(p) }
        for (k, v) in try changes(p) { if let v { setenv(k, v, 1) } else { unsetenv(k) } }
        if let f = a.folder, chdir(f) != 0 { throw Failure(.notFound, "The folder “\(Text.safe(f, max: 120))” could not be opened. Nothing was started.") }
        if a.folder == nil, a.window || getenv(mark) != nil { chdir(NSHomeDirectory()) }
        for v in p.provider.overrides where getenv(v) != nil { say("\(v) is set in this shell, so \(p.provider.commandTitle) may use that instead of this account.") }
        if a.trial {
            say("\(p.provider.commandTitle), “\(p.name)”, \(p.folder.map { "folder “\(Text.safe($0, max: 120))”" } ?? "its normal folder"), in “\(Text.safe(FileManager.default.currentDirectoryPath, max: 120))”.")
            _ = spawn([tool, "--version"]); if getenv(mark) != nil { pause("Press Return to close.") }; exit(0)
        }
        if ProcessInfo.processInfo.environment["SSH_CONNECTION"] != nil { try unlock(p, tool) }
        unsetenv(mark); exec([tool] + (a.carryOn ? p.provider.carryOn : []))
    }
    /// The folder's variable set, or taken away for the normal folder in case the shell sets one.
    static func changes(_ p: OpenPlace) throws -> [(String, String?)] {
        guard let v = p.provider.folderVariable else { return [] }
        if let f = p.folder { guard OpenAccount.isFolder(f) else { throw Failure(.failed, "The name of this account's folder cannot be used. Nothing was started.") } }
        return [(v, p.folder)]
    }
    /// The same command again on the other Mac, by its full path. Its own helper says which folder the account has there.
    static func far(_ p: OpenPlace, _ a: OpenCommand.Asked) throws -> [String] {
        guard let h = p.host, OpenAccount.isHost(h), OpenAccount.isAccount(p.account) else { throw Failure(.failed, "The SSH name of that Mac cannot be used. Nothing was opened.") }
        guard let bar = p.agentbar, OpenAccount.isFolder(bar) else { throw Failure(.failed, "“\(Text.safe(p.mac.title, max: 30))” did not say where its MacAgentHelper is. Nothing was opened.", fix: "Install the same version on both Macs.") }
        let words = [bar, "open", p.account, "--here", "--window"] + (a.folder.map { ["--in", $0] } ?? []) + (a.carryOn ? ["--continue"] : []) + (a.trial ? ["--try"] : [])
        return OpenAccount.ssh(h, OpenAccount.line(words))
    }

    /// Over SSH macOS keeps the keychain locked, so Claude Code would show its sign-in page although it is signed in. Its maker's fix is to unlock
    /// the keychain for that session. macOS asks for the password itself, only after the owner presses Return, and this program never sees it.
    private static func unlock(_ p: OpenPlace, _ tool: String) throws {
        guard let check = p.provider.signInCheck, spawn([tool] + check, quiet: true) == 1 else { return }
        let name = p.provider.commandTitle, no = Failure(.notMet, "\(name) cannot see its sign-in over SSH. Nothing was started.", fix: "Open it on that Mac's own screen.")
        guard p.provider == .claude, isatty(0) == 1 else { throw no }
        say("\(name) is signed in on this Mac, but macOS locks the keychain for SSH.\n\(OpenAccount.unlockNote)")
        guard pause("Press Return to go on, or Control-C to stop.") else { throw no }
        guard spawn(["/usr/bin/security", "unlock-keychain", NSHomeDirectory() + "/Library/Keychains/login.keychain-db"]) == 0, spawn([tool] + check, quiet: true) == 0 else { throw no }
    }

    private static func say(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
    /// False when nobody can answer, because the window has gone.
    @discardableResult private static func pause(_ s: String) -> Bool { say(s); return readLine() != nil }

    /// This program ignores broken pipes and what it starts would inherit that, so the owner's `yes | head` would never end quietly.
    static func exec(_ words: [String]) -> Never {
        signal(SIGPIPE, SIG_DFL)
        var c = words.map { strdup($0) } + [nil]; execv(words[0], &c)
        say("\(Text.safe(words[0], max: 200)) could not be started: \(String(cString: strerror(errno)))."); if getenv(mark) != nil { pause("Press Return to close.") }; Darwin.exit(127)
    }
    /// Runs one program in this window and waits for it.
    private static func spawn(_ words: [String], quiet: Bool = false) -> Int32 {
        signal(SIGPIPE, SIG_DFL)
        var c = words.map { strdup($0) } + [nil]; defer { c.forEach { free($0) } }
        var files: posix_spawn_file_actions_t?; posix_spawn_file_actions_init(&files); defer { posix_spawn_file_actions_destroy(&files) }
        if quiet { posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0); for f: Int32 in [1, 2] { posix_spawn_file_actions_addopen(&files, f, "/dev/null", O_WRONLY, 0) } }
        var pid: pid_t = 0, status: Int32 = 0; guard posix_spawn(&pid, words[0], &files, nil, &c, environ) == 0 else { return -1 }
        while waitpid(pid, &status, 0) < 0 { if errno != EINTR { return -1 } }
        return status & 0x7f == 0 ? (status >> 8) & 0xff : -1
    }
}
