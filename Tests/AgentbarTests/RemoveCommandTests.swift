import Foundation
import Testing
import HelperCore
@testable import agentbar

@Suite struct RemoveCommandTests {
    private final class Bench: @unchecked Sendable {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ah-remove-\(UUID().uuidString)"), app: URL
        var asked = 0, said = "", started: [[String]] = [], answer = Answer(req: "", text: "", data: .object(["allowed": true])), cutOff = false, typed: String? = "remove"
        init() throws {
            app = folder.appending(path: "Mac Agent Helper.app"); let f = app.appending(path: RemoveCommand.script)
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try Data().write(to: f)
        }
        func done() { try? FileManager.default.removeItem(at: folder) }
        func run(_ words: String..., atWindow: Bool = true, installed: Bool = true, environment: [String: String] = [:]) throws {
            try RemoveCommand.run(["uninstall"] + words, app: app, installed: installed ? [app] : [], environment: environment, atWindow: atWindow, wasCutOff: { self.cutOff }, ask: { self.asked += 1; return self.answer },
                                  say: { self.said += $0 }, read: { self.typed }, become: { self.started.append($0) })
        }
    }

    @Test func aPersonIsAskedOnceMoreAndToldWhatStays() throws {
        let b = try Bench(); defer { b.done() }
        try b.run()
        #expect(b.started == [["/bin/zsh", "-f", b.app.path + "/" + RemoveCommand.script]] && b.said.contains("Your chats and saved chats stay. Its settings and history stay too."))
        b.said = ""; try b.run("--settings-too", "--force")
        #expect(b.started.last == ["/bin/zsh", "-f", b.app.path + "/" + RemoveCommand.script, "--force", "--settings-too"] && b.said.contains("Its settings and history go to the Trash."))
        for no in [nil, "", "y", "yes"] as [String?] { b.typed = no; try b.run() }; #expect(b.started.count == 2)
    }
    /// An agent that says so, one that hides it but has no window, and one the helper sees through.
    @Test func anAgentRemovesNothing() throws {
        let b = try Bench(); defer { b.done() }
        for (env, window) in [(["CLAUDECODE": "1"], true), (["CODEX_THREAD_ID": "t"], true), ([:], false)] as [([String: String], Bool)] {
            #expect { try b.run("--owner", atWindow: window, environment: env) } throws: { ($0 as? Failure)?.code == .ownerOnly }
        }
        #expect(b.asked == 0)
        b.answer = Answer(req: "", error: Failure(.ownerOnly, "Only the owner can do this.")); #expect(throws: Failure.self) { try b.run() }
        b.answer = Answer(req: "", text: ""); #expect(throws: Failure.self) { try b.run() }
        #expect(b.started.isEmpty && b.said.isEmpty)
        #expect(throws: Failure.self) { try Command.parse(["raw"], environment: [:], input: { Data(#"{"schema":"agentbar/1","id":"r_1","verb":"uninstall","args":{},"caller":{"agent":"unknown","pid":1,"proof":"unknown","isApp":false}}"#.utf8) }) }
    }
    /// A removal that was cut off has stopped the helper. The remover starts it again and asks it, so the command goes on, and only for a person at a window.
    @Test func aRemovalThatWasCutOffCanBeFinished() throws {
        let b = try Bench(); defer { b.done() }; b.answer = Answer(req: "", error: Failure(.appDown, "No helper."))
        #expect(throws: Failure.self) { try b.run() }; #expect(b.started.isEmpty)
        b.cutOff = true; try b.run("--settings-too"); #expect(b.started.count == 1 && b.said.contains("Trash"))
        #expect(throws: Failure.self) { try b.run(environment: ["CLAUDECODE": "1"]) }
        b.answer = Answer(req: "", error: Failure(.ownerOnly, "Only the owner can do this.")); #expect(throws: Failure.self) { try b.run() }; #expect(b.started.count == 1)
    }
    @Test func onlyTheInstalledCopyOnThisMac() throws {
        let b = try Bench(); defer { b.done() }
        #expect(throws: Failure.self) { try b.run(installed: false) }
        for words in [["--on", "mini"], ["now"], ["--quietly"]] { #expect(throws: Failure.self) { try RemoveCommand.parse(["uninstall"] + words) } }
        #expect(b.asked == 0 && b.started.isEmpty)
    }

    /// Only the remover, from the app it has just taken away. What is not this app's own stays, and a failure puts everything back.
    @Test func settingsGoToTheTrashWholeOrNotAtAll() throws {
        let fm = FileManager.default, f = fm.temporaryDirectory.appending(path: "ah-clear-\(UUID().uuidString)"), base = f.appending(path: "AgentHelper"), bin = f.appending(path: "bin"); defer { try? fm.removeItem(at: f) }
        let stays = ["AgentHistory/chat.jsonl", "history/x", "history-waiting/y", "replaced/rules.md", "secrets/z", "something else", "logs/notes.txt", "icons/mine.png", "previous.app/x", "updates/was.app/y", "updates/ready/z"],
            goes = ["config.json", "helper.sqlite", "logs/helper.out.log", "logs/helper.err.log.1", "icons/claude.png", "signals/icon.json", "updates/state.json", "updates/put-back"]
        for n in stays + goes { let u = base.appending(path: n); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(n.utf8).write(to: u) }
        let gone = f.appending(path: ".agenthelper-done.abcdefgh/removed.app"), before = try fm.subpathsOfDirectory(atPath: base.path).sorted()
        func now() throws -> [String] { try fm.subpathsOfDirectory(atPath: base.path).sorted() }
        for app in [nil, URL(fileURLWithPath: "/Applications/Mac Agent Helper.app"), f.appending(path: "removed.app")] { #expect(RemoveCommand.clearSettings(app: app, environment: [:], base: base, trash: { _ in Issue.record("moved") }) == 3) }
        #expect(RemoveCommand.clearSettings(app: gone, environment: ["AGENTHELPER_HOME": "/x"], base: base, trash: { _ in Issue.record("moved") }) == 3)
        #expect(RemoveCommand.clearSettings(app: gone, environment: [:], base: base, trash: { _ in throw CocoaError(.fileWriteNoPermission) }) == 5); #expect(try now() == before)
        #expect(RemoveCommand.clearSettings(app: gone, environment: [:], base: base, trash: { try fm.moveItem(at: $0, to: bin) }) == 0)
        #expect(!fm.fileExists(atPath: base.appending(path: "signals").path) && !fm.fileExists(atPath: base.appending(path: RemoveCommand.mark).path))
        for n in stays { #expect(fm.fileExists(atPath: base.appending(path: n).path), "\(n)") }
        for n in goes { #expect(!fm.fileExists(atPath: base.appending(path: n).path) && fm.fileExists(atPath: bin.appending(path: n).path), "\(n)") }
    }
    /// A copy of the app goes only while it is as it was signed, and a link in a place of ours is somebody else's.
    @Test func onlyAWholeCopyOfTheAppGoes() throws {
        let fm = FileManager.default, base = fm.temporaryDirectory.appending(path: "ah-clear-\(UUID().uuidString)"); defer { try? fm.removeItem(at: base) }
        for n in ["previous.app/x", "updates/was.app/x", "updates/ready/Mac Agent Helper.app/x"] { let u = base.appending(path: n); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data().write(to: u) }
        try fm.createSymbolicLink(at: base.appending(path: "logs"), withDestinationURL: base.appending(path: "updates"))
        #expect(RemoveCommand.going(base) { _ in true } == ["previous.app", "updates"]); #expect(RemoveCommand.going(base) { _ in false } == [])
        #expect(RemoveCommand.going(base) { $0.lastPathComponent == "was.app" } == ["updates/was.app"]); #expect(!RemoveCommand.isWhole(base.appending(path: "previous.app")))
    }
    /// Until the settings are in the Trash, or back, their folder is written down for the next run.
    @Test func theFolderIsWrittenDownWhileTheyLeave() throws {
        let fm = FileManager.default, f = fm.temporaryDirectory.appending(path: "ah-clear-\(UUID().uuidString)"), base = f.appending(path: "AgentHelper"), mark = base.appending(path: RemoveCommand.mark); defer { try? fm.removeItem(at: f) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true); try Data("{}".utf8).write(to: base.appending(path: "config.json"))
        var held = "", folder = ""
        let code = RemoveCommand.clearSettings(app: f.appending(path: ".agenthelper-done.abcdefgh/removed.app"), environment: [:], base: base, trash: { held = try String(contentsOf: mark, encoding: .utf8); folder = $0.lastPathComponent; throw CocoaError(.fileWriteUnknown) })
        #expect(code == 5 && held == folder)
        #expect(held.wholeMatch(of: #/Mac Agent Helper settings [0-9A-F]{8}/#) != nil && !fm.fileExists(atPath: mark.path) && fm.fileExists(atPath: base.appending(path: "config.json").path))
    }
}
