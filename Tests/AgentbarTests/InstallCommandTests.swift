import Foundation
import Testing
import HelperCore
@testable import agentbar

@Suite struct InstallCommandTests {
    /// An app that carries an installer, a helper that answers, and the installer's exit code. Nothing is started.
    private final class Bench: @unchecked Sendable {
        let app = FileManager.default.temporaryDirectory.appending(path: "ah-install-\(UUID().uuidString)/Mac Agent Helper.app")
        var asked: [(String, Arguments)] = [], started: [[String]] = [], code: Int32 = 0
        var answers: [Answer] = []
        static let config: JSONValue = .object(["peers": .array([.object(["id": "mini", "hosts": .array(["mini.local", "mini-away"]), "uuid": "11111111-2222"])])])
        init() throws {
            let f = app.appending(path: InstallCommand.script)
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try Data().write(to: f)
        }
        func done() { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        func run(_ words: String..., installed: Bool? = nil) throws -> Int32 {
            try InstallCommand.run(["install"] + words, app: app, installed: installed ?? words.contains("--on") ? [app] : [], ask: { v, a in self.asked.append((v, a)); return v == "config" ? Answer(req: "", text: "", data: Self.config) : self.answers.removeFirst() },
                                   start: { self.started.append($0); return self.code })
        }
    }
    private let yes = Answer(req: "", text: "", data: .object(["allowed": true])), added = Answer(req: "", text: "mini was added.")

    @Test func itAsksThenInstallsThenSaysSo() throws {
        let b = try Bench(); defer { b.done() }; b.answers = [yes, added]
        #expect(try b.run("--on", "mini", "--owner-said", "put it on the mini", "--replace-newer", "--json") == 0)
        #expect(b.asked.map(\.0) == ["install", "config", "install"])
        #expect(b.asked[0].1 == ["on": "mini", "owner_said": "put it on the mini", "replace_newer": true])
        #expect(b.asked[2].1 == ["on": "mini", "owner_said": "put it on the mini", "installed": true])
        #expect(b.started == [[b.app.path + "/" + InstallCommand.script, b.app.path, "mini.local", "auto", "--mac", "mini", "--also", "mini-away", "--id", "11111111-2222", "--json", "--replace-newer"]])
    }
    /// The helper's yes is for the installed app. Another build that is started with the same words sends nothing.
    @Test func onlyTheInstalledAppIsSent() throws {
        let b = try Bench(); defer { b.done() }; b.answers = [yes]
        #expect(throws: Failure.self) { try b.run("--on", "mini", installed: false) }; #expect(b.asked.isEmpty && b.started.isEmpty)
    }
    @Test func aPlainSSHNameIsUsedAsItIs() throws {
        let b = try Bench(); defer { b.done() }; b.answers = [yes, added]
        #expect(try b.run("--on", "air", "--open") == 0); #expect(b.started == [[b.app.path + "/" + InstallCommand.script, b.app.path, "air", "yes", "--mac", "air"]])
    }
    /// Read only, Run tasks, no words from the owner: the helper says no, and nothing is sent.
    @Test func aRefusalSendsNothing() throws {
        let b = try Bench(); defer { b.done() }
        for no in [Answer(req: "", error: Failure(.ownerOnly, "Not allowed.")), Answer(req: "", text: "")] { b.answers = [no]; #expect(throws: Failure.self) { try b.run("--on", "mini") } }
        #expect(b.started.isEmpty)
    }
    @Test func theInstallersCodeIsPassedOn() throws {
        let b = try Bench(); defer { b.done() }
        for c in [3, 4, 5] as [Int32] { b.answers = [yes]; b.code = c; #expect(try b.run("--on", "mini") == c) }
        #expect(!b.asked.contains { $0.1["installed"] != nil })
    }
    @Test func installedButNotListedIsNotSuccess() throws {
        let b = try Bench(); defer { b.done() }; b.answers = [yes, Answer(req: "", error: Failure(.peerDown, "No answer."))]
        #expect(try b.run("--on", "mini") == 5)
        let line = try Wire.decoder().decode([String: JSONValue].self, from: Data(InstallCommand.line("mini", Failure(.peerDown, "No answer.")).utf8))
        #expect(line["schema"] == "agentbar-install/1" && line["stage"] == "add" && line["state"] == "failed" && line["reason"] == "other")
    }
    /// Without a name it only looks after the copy that is installed. Any other copy is for a person to open.
    @Test func thisMacIsOnlyRepaired() throws {
        let b = try Bench(); defer { b.done() }
        #expect(throws: Failure.self) { try b.run() }; #expect(b.started.isEmpty)
        #expect(try b.run("--json", installed: true) == 0); #expect(b.asked.isEmpty && b.started == [[b.app.path + "/Contents/Resources/install/deploy.sh", b.app.path, "no", "--json"]])
    }
    /// A downloaded copy may put itself in where there is none, when the owner asked. It never replaces an installed one: that needs its helper's yes.
    @Test func aFirstInstallNeedsTheOwnersWords() throws {
        let b = try Bench(); defer { b.done() }
        #expect(throws: Failure.self) { try b.run() }; #expect(b.started.isEmpty)
        #expect(throws: Failure.self) { try b.run("--owner") }; for no in ["", "  \n"] { #expect(throws: Failure.self) { try b.run("--owner-said", no) }; #expect(throws: Failure.self) { try b.run("--owner", "--owner-said", no) } }; #expect(b.started.isEmpty)      // nobody checks the flag here
        #expect(try b.run("--owner-said", "set this Mac up for me", "--json") == 0); #expect(b.asked.isEmpty && b.started == [[b.app.path + "/Contents/Resources/install/deploy.sh", b.app.path, "yes", "--json"]])
        let other = b.app.deletingLastPathComponent().appending(path: "there/Mac Agent Helper.app"); try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true); b.started = []
        #expect(throws: Failure.self) { try InstallCommand.run(["install", "--owner-said", "yes"], app: b.app, installed: [other], ask: { _, _ in Answer(req: "", text: "") }, start: { b.started.append($0); return 0 }) }; #expect(b.started.isEmpty)
    }
    @Test(arguments: [["--on"], ["--on", "-oProxyCommand=x"], ["--on", "a b"], ["--on", "a;b"], ["--polish"], ["--replace-newer"], ["mini"]]) func wrongWordsDoNothing(_ words: [String]) {
        #expect(throws: Failure.self) { try InstallCommand.parse(["install"] + words) }
    }
    @Test func anAppWithoutAnInstallerIsNotSent() throws {
        #expect(throws: Failure.self) { try InstallCommand.run(["install", "--on", "mini"], app: nil, ask: { _, _ in Issue.record("asked"); return Answer(req: "", text: "") }, start: { _ in 0 }) }
    }
}
