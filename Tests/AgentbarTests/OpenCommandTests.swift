import Foundation
import HelperCore
import Testing
@testable import agentbar

struct OpenCommandTests {
    @Test func readsItsOptions() throws {
        let a = try OpenCommand.parse(["open", "Work", "--on", "mini", "--in", "/p/it's", "--continue", "--here", "--window", "--try"])
        #expect(a == .init(account: "Work", on: "mini", folder: "/p/it's", carryOn: true, here: true, window: true, trial: true))
        #expect(try OpenCommand.parse(["open", "Work", "--in", "sub"]).folder?.hasSuffix("/sub") == true)
        for bad in [["open"], ["open", "Work", "--app", "--on", "mini"], ["open", "Work", "--app", "--try"], ["open", "Work", "--on", "-x"], ["open", "Work", "--in", "/a\u{1B}b"], ["open", "Work", "extra"]] { #expect(throws: Failure.self) { try OpenCommand.parse(bad) } }
    }
    @Test func onlyAPersonAtATerminalGetsAWindow() {
        let me = Caller(agent: "unknown", pid: 1)
        #expect(OpenCommand.isPerson(me, asker: "unknown", terminal: true) && OpenCommand.isPerson(me, asker: "owner", terminal: true))
        #expect(!OpenCommand.isPerson(me, asker: "unknown", terminal: false) && !OpenCommand.isPerson(me, asker: "antigravity", terminal: true) && !OpenCommand.isPerson(me, asker: nil, terminal: true))
        #expect(!OpenCommand.isPerson(callerFrom(["CLAUDECODE": "1"]), asker: "unknown", terminal: true) && !OpenCommand.isPerson(callerFrom(["CODEX_THREAD_ID": "t"]), asker: "unknown", terminal: true))
    }
    /// The whole way a window takes: the login shell, then for another Mac ssh and the shell there.
    @Test func nastyFoldersSurviveTheLoginShellAndSSH() async throws {
        let box = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "oc-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: box) }
        let bar = box.appending(path: "agent bar's").path; try Data("#!/bin/sh\nprintf '%s\\n' \"$@\"\n".utf8).write(to: URL(fileURLWithPath: bar)); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bar)
        for name in ["it's", "$(touch CANARY)", "`touch CANARY`", "'; touch CANARY; '", "'\u{301}; touch CANARY; '\u{301}", "\"; touch CANARY; \"", "a\\", "*", "~", "!!"] {
            let argv = ["open", "claude/ab12", "--here", "--window", "--in", "/p/" + name]
            for shell in ["/bin/zsh", "/bin/bash", "/opt/fish", nil] {
                var w = Window.words(try OpenCommand.parse(argv), shell: shell, me: bar); #expect(["/bin/zsh", "/bin/bash"].contains(w[0]))
                w.removeAll { $0 == "-l" || $0 == "-i" }                              // the tester's own start-up files are not part of this
                let r = await Shell.run(w[0], Array(w.dropFirst()), cwd: box.path); #expect(r.out == "open\nclaude/ab12\n--here\n--in\n/p/\(name)\n--id\nr_open\n", "\(name): \(r.err)")
            }
            let p = OpenPlace(account: "claude/ab12", provider: .claude, name: "W", mac: OpenMac(id: "mini", title: "mini"), host: "mini", tool: "/t", agentbar: bar)
            let ssh = try Here.far(p, OpenCommand.parse(argv + ["--on", "mini", "--continue"])); #expect(ssh.contains("BatchMode=yes") && ssh[ssh.count - 3] == "--" && ssh[ssh.count - 2] == "mini")
            let r = await Shell.run("/bin/zsh", ["-c", ssh.last!], cwd: box.path); #expect(r.out == "open\nclaude/ab12\n--here\n--window\n--in\n/p/\(name)\n--continue\n", "\(name): \(r.err)")
        }
        #expect(!FileManager.default.fileExists(atPath: box.path + "/CANARY"))
    }
    // late-answers 18
    @Test func theWindowIsOpenedOnceAndATrialStaysATrial() throws {
        for w in ["--window", "--window=true"] {
            let words = Window.words(try OpenCommand.parse(["open", "Work", w, "--here", "--in", "/p/a b", "--continue", "--try"]), shell: "/bin/zsh", me: "/x/MacAgentHelper"), at = try #require(words.firstIndex(of: "/x/MacAgentHelper"))
            #expect(try OpenCommand.parse(Array(words[(at + 1)...])) == .init(account: "Work", folder: "/p/a b", carryOn: true, here: true, window: false, trial: true), "\(w)")
        }
        var p = OpenPlace(account: "claude/ab12", provider: .claude, name: "W", mac: OpenMac(id: "mini", title: "mini"), tool: "/b/claude")
        #expect(try OpenAccount.command(p, carryOn: true, trial: true).hasSuffix("/b/claude --version")); p.host = "mini"; let far = try OpenAccount.command(p, carryOn: true, trial: true); #expect(far.contains("--version") && !far.contains("--continue"), "\(far)")
    }
    @Test func theNormalFolderClearsAVariableTheShellSet() throws {
        func p(_ v: Provider, _ f: String?) -> OpenPlace { OpenPlace(account: "\(v.rawValue)/a", provider: v, name: "", mac: OpenMac(id: "a", title: "a"), folder: f) }
        #expect(try Here.changes(p(.claude, nil)).map(\.0) == ["CLAUDE_CONFIG_DIR"] && Here.changes(p(.claude, nil))[0].1 == nil)
        #expect(try Here.changes(p(.codex, "/x"))[0] == ("CODEX_HOME", "/x") && Here.changes(p(.antigravity, nil)).isEmpty)
        #expect(throws: Failure.self) { try Here.changes(p(.claude, "/x\n")) }
    }
}
