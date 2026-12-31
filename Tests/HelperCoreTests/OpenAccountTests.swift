import Foundation
import Testing
@testable import HelperCore

/// Names that would run something if they ever reached a shell unquoted. Each tries to make a file called CANARY.
enum Nasty {
    static let names = ["it's", "a b", "$(touch CANARY)", "`touch CANARY`", "x'; touch CANARY; '", "x\"; touch CANARY; \"", "x & touch CANARY &", "x|touch CANARY", "-rf", "--", "~", "*", "!!", "a\\", "\\'; touch CANARY; \\'",
                        "'\u{301}; touch CANARY; '\u{301}", "=ls", "#x", "{a,b}", "%s%n", "café 日本", "${IFS}touch${IFS}CANARY", "a=b", "''", "x>CANARY"]
}

struct OpenAccountTests {
    let box: URL
    init() throws { box = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "open-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true) }
    private func done() { try? FileManager.default.removeItem(at: box) }
    /// Stands in for claude, ssh and MacAgentHelper: writes down exactly what it was given.
    private func program(_ name: String, _ body: String) throws -> String {
        let u = box.appending(path: name); try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: u); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path); return u.path
    }
    private func place(_ p: Provider = .claude, folder: String?, tool: String, host: String? = nil) -> OpenPlace {
        OpenPlace(account: "\(p.rawValue)/ab12cd34ef", provider: p, name: "Work", mac: OpenMac(id: "mini", title: "mini"), host: host, folder: folder, tool: tool, agentbar: "/Applications/Mac Agent Helper.app/Contents/MacOS/MacAgentHelper")
    }
    private var canary: Bool { FileManager.default.enumerator(atPath: box.path)?.contains { (($0 as? NSString)?.lastPathComponent) == "CANARY" } ?? false }

    @Test func nastyNamesStayNamesInEveryShell() async throws {
        defer { done() }
        for (n, name) in Nasty.names.enumerated() {
            let folder = box.appending(path: "settings \(name)").path, project = box.appending(path: "p\(n)").path + "/" + name
            try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
            let tool = try program("claude \(n)' $(touch CANARY)", #"printf '%s\n' "$CLAUDE_CONFIG_DIR" "$PWD" "$@""#)
            let line = try OpenAccount.command(place(folder: folder, tool: tool), project: project, carryOn: true)
            for shell in ["/bin/sh", "/bin/zsh", "/bin/bash"] {
                let r = await Shell.run(shell, ["-c", line], cwd: box.path)
                #expect(r.out == "\(folder)\n\(project)\n--continue\n", "\(shell) \(name): \(r.err)")
            }
        }
        #expect(!canary)
    }
    /// ssh joins its words and gives them to a shell on the other Mac, so names pass through two shells.
    @Test func nastyNamesStayNamesOverSSH() async throws {
        defer { done() }
        _ = try program("ssh", #"for a; do last=$a; done; exec /bin/zsh -c "$last""#)
        let tool = try program("codex", #"printf '%s\n' "$CODEX_HOME" "$PWD" "$@""#), path = ["PATH": box.path + ":/usr/bin:/bin"]
        for name in Nasty.names {
            let folder = "/far/" + name, project = box.path + "/w/" + name; try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
            let line = try OpenAccount.command(place(.codex, folder: folder, tool: tool, host: "mini"), project: project, carryOn: true)
            for shell in ["/bin/sh", "/bin/zsh", "/bin/bash"] { let r = await Shell.run(shell, ["-c", line], env: path, cwd: box.path); #expect(r.out == "\(folder)\n\(project)\nresume\n--last\n", "\(shell) \(name): \(r.err)") }
        }
        #expect(!canary)
    }
    @Test func theCommandFileIsPrivateRunsOneCommandAndRemovesItself() async throws {
        defer { done() }
        let bar = try program("agent's bar", #"printf '%s\n' "$@""#), dir = box.appending(path: "files")
        for name in Nasty.names {
            let words = try OpenAccount.windowWords(place(folder: "/s", tool: "/t"), OpenChoice(project: "/p/" + name, carryOn: true)), f = try OpenAccount.file(agentbar: bar, words: words, in: dir)
            let a = try FileManager.default.attributesOfItem(atPath: f.path), text = try String(contentsOf: f, encoding: .utf8)
            #expect((a[.posixPermissions] as? Int) == 0o700 && !text.contains("Work") && !text.contains("/s"))      // no account name, no settings folder
            let r = await Shell.run(f.path, [], cwd: box.path)
            #expect(r.out == "open\nclaude/ab12cd34ef\n--here\n--window\n--on\nmini\n--in\n/p/\(name)\n--continue\n", "\(name): \(r.err)")
            #expect(!FileManager.default.fileExists(atPath: f.path))
        }
        #expect((try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int) == 0o700 && !canary)
        #expect(throws: Failure.self) { try OpenAccount.file(agentbar: "/a\nb", words: [], in: dir) }
    }
    @Test func aFileNobodyRanIsSweptButANewOneIsNot() throws {
        defer { done() }
        let f = try OpenAccount.file(agentbar: "/a", words: ["open"], in: box), other = box.appending(path: "notes.command"); try Data().write(to: other)
        OpenAccount.sweep(box); #expect(FileManager.default.fileExists(atPath: f.path))
        OpenAccount.sweep(box, now: Date().addingTimeInterval(700)); #expect(!FileManager.default.fileExists(atPath: f.path) && FileManager.default.fileExists(atPath: other.path))
    }
    @Test func aLinkInPlaceOfTheFolderIsRefused() throws {
        defer { done() }
        let real = box.appending(path: "real"), link = box.appending(path: "link"); try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(throws: Failure.self) { try OpenAccount.file(agentbar: "/a", words: [], in: link) }
    }
    @Test func eachToolGetsItsOwnVariableAndTheNormalFolderNone() throws {
        #expect(try OpenAccount.command(place(folder: "/u/.claude-work", tool: "/b/claude")) == "CLAUDE_CONFIG_DIR=/u/.claude-work /b/claude")
        #expect(try OpenAccount.command(place(.codex, folder: "/u/.codex-2", tool: "/b/codex"), carryOn: true) == "CODEX_HOME=/u/.codex-2 /b/codex resume --last")
        #expect(try OpenAccount.command(place(folder: nil, tool: "/b/claude"), isSet: { _ in false }) == "/b/claude")
        #expect(try OpenAccount.command(place(.codex, folder: nil, tool: "/b/codex")) == "/usr/bin/env -u CODEX_HOME /b/codex")        // to paste: nobody knows what that shell has set
        #expect(try OpenAccount.command(place(folder: nil, tool: "/b/claude"), isSet: { $0 == "CLAUDE_CONFIG_DIR" }) == "/usr/bin/env -u CLAUDE_CONFIG_DIR /b/claude")
        #expect(try OpenAccount.command(place(.antigravity, folder: nil, tool: "/b/agy"), carryOn: true) == "/b/agy --continue")
        #expect(try OpenAccount.command(place(folder: nil, tool: "/b/claude", host: "mini")) == "ssh -t -o 'KexAlgorithms=^mlkem768x25519-sha256,sntrup761x25519-sha512' -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ForwardAgent=no -o ClearAllForwardings=yes -- mini '/usr/bin/env -u CLAUDE_CONFIG_DIR /b/claude'")
    }
    @Test func whatCannotBeUsedSafelyIsRefused() throws {
        for f in ["relative", "/a\nb", "/a\u{1B}[2J", "/a\u{202E}b", "/a\u{0}b", "/" + String(repeating: "a", count: 1001)] {
            #expect(throws: Failure.self) { try OpenAccount.command(place(folder: f, tool: "/b/claude")) }
            #expect(throws: Failure.self) { try OpenAccount.windowWords(place(folder: nil, tool: "/b/claude"), OpenChoice(project: f)) }
        }
        for h in ["-oProxyCommand=touch CANARY", "a b", "a;b", "$(x)", "", "a'b"] { #expect(throws: Failure.self) { try OpenAccount.command(place(folder: nil, tool: "/b/claude", host: h)) } }
        for id in ["claude/", "claude/a b", "claude/$(x)", "other/ab", "claude/a/b", "claude/A", "claude/'\u{301}"] { #expect(!OpenAccount.isAccount(id)) }
        #expect(OpenAccount.isAccount("codex/d37bbff67a"))
    }
    /// Signing in again is the maker's own command and nothing more. The file is made here and never run.
    @Test func signingInIsTheMakersOwnCommand() throws {
        #expect(try OpenAccount.signInLine(.claude, host: nil, shell: "/bin/zsh") == "/bin/zsh -l -i -c 'claude auth login'" && OpenAccount.signInLine(.codex, host: nil, shell: "/opt/fish").hasPrefix("/bin/zsh -l -i -c 'codex login'"))
        let far = try OpenAccount.signInLine(.codex, host: "mini"); #expect(far.contains("ssh") && far.contains("mini") && far.contains("--device-auth"))
        #expect(throws: Failure.self) { try OpenAccount.signInLine(.antigravity, host: nil) }
        for h in ["-oProxyCommand=touch CANARY", "a b", "a;b", "$(x)", ""] { #expect(throws: Failure.self) { try OpenAccount.signInLine(.claude, host: h) } }
        let box = FileManager.default.temporaryDirectory.appending(path: "signin-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: box) }
        let f = try OpenAccount.signInFile(.claude, host: nil, in: box), text = try String(contentsOf: f, encoding: .utf8); #expect(text.contains("/bin/rm -f -- ") && text.contains("auth login") && f.pathExtension == "command")
        #expect(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int == 0o700)
    }
}

struct TerminalsTests {
    private func app(_ d: URL, _ name: String, _ id: String, _ types: [[String: Any]]) throws {
        let c = d.appending(path: "\(name).app/Contents"); try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleDocumentTypes": types], format: .xml, options: 0).write(to: c.appending(path: "Info.plist"))
    }
    @Test func findsWhatSaysItRunsScriptsAndPicksTheOneUsedMost() throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "terms-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: d) }
        let shell: [String: Any] = ["CFBundleTypeRole": "Shell", "LSItemContentTypes": ["public.unix-executable"]]
        try app(d, "Terminal", "com.apple.Terminal", [shell]); try app(d, "Ghostty", "com.mitchellh.ghostty", []); try app(d, "Other Term", "org.example.term", [["CFBundleTypeRole": "Shell", "CFBundleTypeExtensions": ["command"]]])
        try app(d, "Editor", "org.example.editor", [["CFBundleTypeRole": "Editor", "LSItemContentTypes": ["public.unix-executable"], "CFBundleTypeExtensions": ["command"]]])
        let all = Terminals.installed(in: [d.path]) { $0.contains("Ghostty") ? 9 : 0 }
        #expect(all.map(\.word) == ["ghostty", "terminal", "org.example.term"])
        #expect(Terminals.pick(nil, from: all)?.word == "ghostty" && Terminals.pick("terminal", from: all)?.word == "terminal" && Terminals.pick("gone", from: all)?.word == "ghostty")
        #expect(Terminals.pick(nil, from: Terminals.installed(in: [d.path]) { _ in 0 })?.word == "terminal")
    }
    @Test func automaticTerminalUsesTheHandlerThenUptimeBeforeSpotlight() {
        let terminal = TerminalApp(id: "com.apple.Terminal", word: "terminal", title: "Terminal", path: "/Terminal.app", days: 2)
        let ghostty = TerminalApp(id: "com.mitchellh.ghostty", word: "ghostty", title: "Ghostty", path: "/Ghostty.app", days: 0)
        let now = Date(), earlier = now.addingTimeInterval(-3600)
        func pick(_ handlers: [String], _ running: [String: Date], choice: String? = nil) -> String? {
            let all = Terminals.preferred([terminal, ghostty], handlers: handlers, runningSince: running)
            return Terminals.pick(choice, from: all)?.word
        }
        #expect(pick([terminal.id, ghostty.id], [terminal.id: earlier]) == "ghostty")
        #expect(pick([terminal.id], [ghostty.id: now]) == "ghostty")
        #expect(pick(["editor"], [ghostty.id: earlier, terminal.id: now]) == "ghostty")
        #expect(pick([], [ghostty.id: now, terminal.id: earlier]) == "terminal")
        #expect(pick([ghostty.id], [ghostty.id: earlier], choice: "terminal") == "terminal")
        #expect(pick([], [:]) == "terminal")
        #expect(pick([], [ghostty.id: now, terminal.id: now]) == "terminal")
        #expect(pick(["missing"], [ghostty.id: now], choice: "gone") == "ghostty")
    }
    /// The file is always one whole argument, after anything the terminal could take for an option.
    @Test func theFileIsTheLastArgument() {
        for w in ["terminal", "ghostty", "iterm", "warp", "wezterm", "kitty", "org.example.term"] {
            let a = Terminals.arguments(TerminalApp(id: w, word: w, title: w, path: "/A/\(w).app"), file: "/t/open-1.command")
            #expect(a.last == "/t/open-1.command" && a.contains("/A/\(w).app"))
        }
    }
    @Test func appsNeverClaimToSwitchTheAccount() {
        func note(_ p: Provider, _ folder: String?, _ normal: String?, host: String? = nil) -> [String] { AccountApp.all(for: p, on: OpenPlace(account: "x", provider: p, name: "Work", mac: OpenMac(id: "a", title: "a"), host: host, folder: folder, normal: normal)) { "/" + $0 }.map { $0.note?.rawValue ?? "" } }
        func said(_ p: Provider, _ folder: String?, _ normal: String?, host: String? = nil) -> [String] { let place = OpenPlace(account: "x", provider: p, name: "Work", mac: OpenMac(id: "a", title: "a"), host: host, folder: folder, normal: normal); return AccountApp.all(for: p, on: place) { "/" + $0 }.map { $0.said(place) } }
        #expect(said(.codex, nil, "Work").first == "Normally the same account as this")
        #expect(said(.codex, "/x", "Home").first == "Normally on “Home”, not this account" && said(.codex, nil, "Home", host: "mini").first == "Normally on “Home”, not this account")
        // In the app's menu only what may go wrong, by a code, so that the words are the app's and in its language.
        #expect(note(.codex, nil, "Work").first == "" && note(.codex, "/x", "Home").first == "otherAccount" && note(.claude, nil, "Work") == ["", "otherAccount"])
        #expect(said(.claude, nil, "Work") == ["Keeps its own sign-in. Its account is not known here", "Has its own accounts. Choose this one there"])
    }
}
