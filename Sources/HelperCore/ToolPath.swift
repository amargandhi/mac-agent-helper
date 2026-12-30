import Foundation

/// What version a command is, told by where it is or by a file beside it. Nothing is started.
public enum ToolPath {
    /// `real`: the program itself, with every link followed.
    public static func version(of real: String, command: String) -> String? {
        let parts = real.split(separator: "/").map(String.init)
        // Homebrew's own folder: Cellar/tmux/3.5a/bin/tmux, Cellar/node/26.13.1_4/bin/node.
        if let i = parts.firstIndex(of: "Cellar"), parts.count > i + 2, parts[i + 2].first?.isNumber == true { return clean(String(parts[i + 2].prefix { $0 != "_" })) }
        for n in stride(from: parts.count, to: 0, by: -1) {
            if let v = name(parts[n - 1], command) { return v }
            let d = "/" + parts[..<n].joined(separator: "/")
            // A package file counts only when it is this tool's own. One higher up can belong to anything.
            if let j = json(d + "/package.json"), let v = j["version"] as? String, (j["name"] as? String)?.contains(command) == true { return clean(v) }
            if command == "codex", let v = json(d + "/codex-package.json")?["version"] as? String { return clean(v) }
            if CommandName.all.contains(command), d.hasSuffix(".app") { return (NSDictionary(contentsOfFile: d + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String).flatMap(clean) }
        }
        return nil
    }
    /// "2.1.358", "2.1.358@2e91923b", "v24.13.0" and "node-v24.22.2-darwin-arm64".
    static func name(_ s: String, _ command: String) -> String? {
        guard s.contains("."), let m = s.wholeMatch(of: #/(?:([a-z0-9]+)-)?v?([0-9]+\.[0-9]+\.[0-9]+(?:-(?:alpha|beta|rc)[0-9A-Za-z.]*)?)(?:[@+].*|-(?:darwin|macos)[a-z0-9_-]*)?/#), m.1 == nil || String(m.1!) == command else { return nil }
        return String(m.2)
    }
    /// Only what a version looks like is ever kept.
    public static func clean(_ s: String) -> String? {
        (1...40).contains(s.utf8.count) && s.first?.isNumber == true && s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "._-+".utf8.contains($0) } && !SecretText.found(in: s) ? s : nil
    }
    private static func json(_ p: String) -> [String: Any]? {
        var s = stat(); guard stat(p, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size < 1_000_000, let d = try? Data(contentsOf: URL(fileURLWithPath: p)) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }
}

/// Which commands a shell finds when it is started the way SSH starts it: no window, nobody typing, and none of the caller's settings.
/// The shell reads the person's own start-up files, as it does for every SSH command. Nothing is changed, and none of the commands is started.
public enum SSHFinds {
    /// The three ways an app or an agent starts a command on another Mac.
    public enum Way: String, Sendable, CaseIterable { case plain, sh, login }
    /// The person's own shell, from the account and not from this process.
    public static func shell() -> String { getpwuid(getuid()).flatMap { p in p.pointee.pw_shell.map { String(cString: $0) } }.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh" }
    public static func program(_ w: Way, shell: String) -> (path: String, args: [String]) { switch w { case .plain: (shell, ["-c"]); case .sh: ("/bin/sh", ["-lc"]); case .login: (shell, ["-lc"]) } }
    /// Command: where it was found. One that is not in the answer was not found. nil: the shell did not finish, so nothing is known.
    public static func look(_ way: Way = .plain, shell: String = shell(), home: String = NSHomeDirectory(), limit: TimeInterval = 5, commands: [String] = AgentTools.commands.map(\.id)) -> [String: String]? {
        // Marks around each answer, because a start-up file can print things of its own. This form also works in fish, and zsh gives = a meaning of its own.
        let ask = commands.map { "echo @\($0)@; command -v \($0)" }.joined(separator: "; ") + "; echo @end@", (p, a) = program(way, shell: shell), me = NSUserName()
        // The folders and names sshd gives.
        return read(Abandon.run(p, a + [ask], limit: limit, group: true, env: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "USER": me, "LOGNAME": me, "SHELL": shell], enough: { $0.contains("\n@end@\n") }).out)
    }
    static func read(_ out: String) -> [String: String]? {
        var found: [String: String] = [:], at: String?, ended = false
        for l in out.split(separator: "\n") {
            if l == "@end@" { ended = true; break }
            if l.count > 2, l.hasPrefix("@"), l.hasSuffix("@") { at = String(l.dropFirst().dropLast()) } else if let c = at, l.hasPrefix("/"), found[c] == nil { found[c] = String(l) }
        }
        return ended ? found : nil
    }
}
