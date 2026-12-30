import BackupKit
import Foundation
import HistoryKit
import Testing
@testable import HelperServer
import HelperCore

/// The built MacAgentHelper, over the real socket, with the real copier and the real search. The home, the chats and the secrets are made up.
@Suite struct AgentHistoryWholeTests {
    private static let secrets = ["sk-ant-api03-" + String(repeating: "dummy", count: 12), "ghp_" + String(repeating: "dummyDUMMY", count: 4)]
    private static func line(_ said: String, _ user: Bool, chat: String) -> String { #"{"type":"\#(user ? "user" : "assistant")","sessionId":"\#(chat)","entrypoint":"cli","cwd":"/work/film","timestamp":"2026-12-20T10:00:00Z","message":{"role":"\#(user ? "user" : "assistant")",\#(user ? "" : #""stop_reason":"end_turn","#)"content":[{"type":"text","text":"\#(said)"}]}}"# + "\n" }

    @Test func fromNothingToARestoredChat() async throws {
        let tool = Bundle(for: World.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar"), fm = FileManager.default; try #require(fm.isExecutableFile(atPath: tool.path))
        let top = URL(fileURLWithPath: "/private/tmp/ahw-" + UUID().uuidString.prefix(8)), home = top.appending(path: "home"), base = top.appending(path: "b"), drive = top.appending(path: "drive"); defer { try? fm.removeItem(at: top) }
        for d in [base, drive, home.appending(path: ".claude/projects/-work-film"), home.appending(path: ".claude/skills/cut"), home.appending(path: ".codex/sessions/2026/12/20")] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        func write(_ p: String, _ t: String) throws { try Data(t.utf8).write(to: home.appending(path: p)) }
        try write(".claude/projects/-work-film/orchard.jsonl", Self.line("Match the orchard clip. The key is \(Self.secrets[0])", true, chat: "orchard") + Self.line("The waterfall shot matches now.", false, chat: "orchard")); try write(".claude/projects/-work-film/kite.jsonl", Self.line("Name the kite scenes.", true, chat: "kite"))
        try write(".claude/.credentials.json", Self.secrets[1]); try write(".codex/auth.json", Self.secrets[1]); try write(".claude/skills/cut/SKILL.md", "# Cut\nTrim the start."); try write(".claude/settings.json", #"{"model":"amber","env":{"KEY":"\#(Self.secrets[1])"}}"#)
        let k = try ConfigStore(url: base.appending(path: "config.json")); try await k.update { $0.macID = "pro"; $0.macTitle = "Pro"; $0.defaultKeepFreeGB = 0.001; $0.roots = [StorageRoot(id: "ssd", title: "Film SSD", kind: .local, driveID: nil, path: drive.path)] }
        let w = World(), ctx = HelperContext(config: k, db: try Database(path: base.appending(path: "h.sqlite").path)), copies = CopiesEngine(context: ctx, home: home, base: base, writer: "made-up-mac", isBusy: { false }), history = HistoryEngine(ctx, roots: [home.appending(path: ".claude/projects")])
        let server = try await HelperServer(ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: history, proxy: FakeProxy(w: w), copies: copies), socket: base.appending(path: "s").path, facts: base.appending(path: "facts.json"), peers: FakePeers(info: Rig.agent))
        try server.start(); defer { server.stop() }
        let up = await server.router.answer(Request(id: "r_level", verb: "setup-set", args: ["action": "set", "values": .object(["access.level": "manage"])], caller: Caller(agent: "owner", pid: 1)), peer: Rig.app); #expect(up.error == nil)
        func run(_ a: String...) async throws -> (code: Int32, text: String) {
            let p = Process(), out = Pipe(); p.executableURL = tool; p.arguments = a; p.environment = ["AGENTHELPER_HOME": base.path, "CLAUDE_CODE_SESSION_ID": "s1"]; p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
            let (ends, ended) = AsyncStream.makeStream(of: Void.self); p.terminationHandler = { _ in ended.finish() }; try p.run(); let h = out.fileHandleForReading, d = await Task.detached { h.readDataToEndOfFile() }.value; for await _ in ends {}
            let t = String(decoding: d, as: UTF8.self); print("$ MacAgentHelper \(a.joined(separator: " "))\n\(t)"); return (p.terminationStatus, t)
        }
        func settled() async throws { for _ in 0..<600 { if await !server.hub.running("backup"), await copies.status().progress == nil { return }; try await Task.sleep(for: .milliseconds(50)) }; Issue.record("still copying") }
        #expect(try await run("history").text.contains("Chats aren’t being saved.")); #expect(try await run("backup").code != 0)
        #expect(try await run("history", "set", #"{"enabled":true,"to":"ssd","keep":{"all":["chats","children"],"claude":["chats","skills","settings"]},"hours":6,"from":"02:00","afterEnd":true}"#, "--owner-said", "Keep my chats on the film SSD").code == 0)
        #expect(try await run("backup").text.contains("Saving started")); try await settled(); let now = try await run("history").text; #expect(now.contains("4 files saved.") && now.contains("Every 6 hours from 02:00, and after a chat ends."), "\(now)")
        // The words are read just after the copying ends. The drive must not go before that.
        #expect(await history.index(copies: copies, deadline: 20))
        // Both the original and the drive go. What was said is still found, and says where it is.
        try fm.removeItem(at: home.appending(path: ".claude/projects/-work-film/orchard.jsonl")); let away = top.appending(path: "away"); try fm.moveItem(at: drive, to: away)
        let found = try await run("find", "waterfall", "--saved", "--provider", "claude").text; #expect(found.contains("v_") && found.contains("This saved chat is on a drive that is away. Reconnect \"Film SSD\""), "\(found)")
        #expect(try await run("restore", "orchard", "--to", top.appending(path: "back").path).code != 0); try fm.moveItem(at: away, to: drive); _ = await copies.look(); #expect(await history.index(copies: copies, deadline: 20))
        let again = try await run("find", "waterfall", "--saved").text, id = try #require(again.split(separator: " ").first.map(String.init)); #expect(id.hasPrefix("v_") && !again.contains("offline"), "\(again)")
        let back = top.appending(path: "back"); #expect(try await run("restore", id, "--to", back.path).text.contains("Existing files unchanged.")); #expect(try await run("restore", id, "--to", back.path).code != 0, "never over anything")
        let chat = try String(contentsOf: back.appending(path: "orchard.jsonl"), encoding: .utf8); #expect(chat.contains("The waterfall shot matches now.") && !chat.contains("dummy"))
        #expect(try await run("history", "ended", "claude").text.contains("saved soon")); #expect(try await run("backup", "--pause").code == 0); #expect(try await run("history").text.contains("Saving paused.")); #expect(try await run("backup", "--resume").code == 0); try await settled()
        #expect(try await run("history", "set", #"{"days":30}"#).code == 3); #expect(try await run("history", "undo").code == 0)
        // The chat that ended above may be being saved just then, and that is what is said until it is done.
        try await settled(); let off = try await run("history").text; #expect(off.contains("Chats aren’t being saved now. What is saved stays."), "\(off)")
        // No made-up secret is in any copy, list or answer kept, packed or not.
        for f in fm.enumerator(at: drive, includingPropertiesForKeys: nil)! { guard let u = f as? URL, var d = try? Data(contentsOf: u) else { continue }; if u.pathExtension == "lzfse" { d = try (d as NSData).decompressed(using: .lzfse) as Data }; #expect(!String(decoding: d, as: UTF8.self).contains("dummy"), "\(u.lastPathComponent)") }
    }
}
