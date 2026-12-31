import Foundation
import HelperCore
import Testing
@testable import BackupKit

@Suite struct CopiesKindsTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + (0..<400).map { UInt8($0 % 251) })
    private static let codexID = "0199aaaa-0000-7000-8000-000000000001", childID = "0199aaaa-0000-7000-8000-000000000002", oldID = "0199aaaa-0000-7000-8000-000000000003"

    private func seed(_ r: CopyRig) throws {
        let s = CopyRig.secrets, png = Self.png.base64EncodedString()
        // Claude Code
        try r.write(r.chat, CopyRig.said("Repair audio drift")
            + CopyRig.said("My key is \(s[0]) and password: \(s[2])")
            + #"{"type":"assistant","sessionId":"s1","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"curl -H 'Authorization: Bearer \#(s[3])' https://bob:\#(s[5])@example.com"}},{"type":"thinking","thinking":"hm","signature":"\#(s[3])"}]}}"# + "\n"
            + #"{"type":"user","sessionId":"s1","toolUseResult":{"stdout":"TOOLSAID \#(s[1])"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"TOOLSAID \#(s[4])"}]}}"# + "\n"
            + #"{"type":"user","sessionId":"s1","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(png)"}}]}}"# + "\n"
            + #"{"type":"system","env":{"HOME_KEY":"\#(s[2])"},"mcpServers":{"x":{"headers":{"k":"\#(s[2])"}}}}"# + "\n" + "not json \(s[0])\n")
        try r.write(".claude/projects/-work-film/s1/subagents/agent-a1.jsonl", CopyRig.said("Look for the clip", extra: #","isSidechain":true,"agentId":"a1""#))
        try r.write(".claude/projects/-work-film/s1/tool-results/out.txt", "TOOLSAID \(s[0])")
        try r.write(".claude/projects/-work-film/memory/notes.md", "Prefers short cuts.\n"); try r.write(".claude/projects/-work-film/memory/server.md", "password = \(s[2])\n")
        try r.write(".claude/file-history/s1/abc@v1", "let a = 1\n"); try r.write(".claude/file-history/s1/def@v1", "api_key = \"\(s[0])\"\n"); try r.write(".claude/file-history/s1/.env", "K=\(s[2])")
        try r.write(".claude/plans/plan.md", "1. Cut\n"); try r.write(".claude/image-cache/s1/1.png", Self.png + Data([1])); try r.write(".claude/image-cache/s1/screenshot.png", Self.png)
        try r.write(".claude/settings.json", #"{"model":"opus","env":{"TOKEN":"\#(s[2])"},"mcpServers":{"a":{"env":{"K":"\#(s[1])"}}},"apiKeyHelper":"\#(s[2])"}"#)
        try r.write(".claude/skills/cut/SKILL.md", "---\nname: cut\n---\nCut tight.\n"); try r.write(".claude/skills/cut/run.sh", "echo \(s[0])")
        // Codex
        try r.write(".codex/sessions/2026/12/20/rollout-2026-12-20T10-00-00-\(Self.codexID).jsonl", CopyRig.codex(Self.codexID, "Grade the sunset")
            + #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"<proposed_plan>\n1. Grade\n</proposed_plan>"}]}}"# + "\n"
            + #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":"TOOLSAID \#(s[1])"}}"# + "\n"
            + #"{"type":"response_item","payload":{"type":"reasoning","encrypted_content":"\#(s[3])"}}"# + "\n"
            + #"{"type":"event_msg","payload":{"type":"exec_command_end","stdout":"TOOLSAID","aggregated_output":"TOOLSAID"}}"# + "\n"
            + #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_image","image_url":"data:image/png;base64,\#(png)"}]}}"# + "\n")
        try r.write(".codex/sessions/2026/12/20/rollout-2026-12-20T10-00-02-\(Self.childID).jsonl", CopyRig.codex(Self.childID, "Child looks", child: true))
        try r.write(".codex/archived_sessions/rollout-2026-12-01T10-00-00-\(Self.oldID).jsonl", CopyRig.codex(Self.oldID, "Old grade"))
        try r.write(".codex/generated_images/\(Self.codexID)/ig_1.png", Self.png + Data([2])); try r.write(".codex/memories/MEMORY.md", "Likes teal.\n"); try r.write(".codex/config.toml", "model = \"gpt\"\n[mcp_servers.a.env]\nK = \"\(s[2])\"\n")
        try r.write(".codex/skills/look/SKILL.md", "Look twice.\n"); try r.write(".agents/skills/shared/SKILL.md", "Shared skill.\n")
        // Antigravity
        try r.write(".gemini/antigravity/brain/b1/.system_generated/logs/transcript.jsonl", #"{"type":"USER_INPUT","created_at":"2026-12-20T10:00:00Z","content":"Plan the shoot"}"# + "\n" + #"{"type":"RUN_COMMAND","content":"TOOLSAID \#(s[1])"}"# + "\n")
        try r.write(".gemini/antigravity/brain/b2/.system_generated/logs/transcript.jsonl", #"{"type":"USER_INPUT","rootConversationId":"b1","content":"Child scouts"}"# + "\n")
        try r.write(".gemini/antigravity/brain/b1/implementation_plan.md", "Go early.\n"); try r.write(".gemini/antigravity/brain/b1/map.png", Self.png + Data([3])); try r.write(".gemini/antigravity/brain/b1/recording.webm", Data("video".utf8))
        try r.write(".gemini/antigravity/knowledge/k1/artifacts/note.md", "Bring lights.\n"); try r.write(".gemini/antigravity-cli/settings.json", #"{"model":"g","apiKey":"\#(s[0])"}"#); try r.write(".gemini/config/skills/scout/SKILL.md", "Scout first.\n")
        // Never opened at all
        for p in [".claude/.credentials.json", ".codex/auth.json", ".claude/projects/-work-film/secrets/a.jsonl", ".gemini/antigravity/brain/b1/token.pem", ".gemini/oauth_creds.json", ".codex/state_5.sqlite", ".codex/state_5.sqlite-wal", ".gemini/antigravity/conversations/b1.db"] { try r.write(p, "NEVEROPEN \(s.joined(separator: " "))") }
    }

    @Test func everyKindIsCopiedAndNoSecretIs() async throws {
        let r = try await CopyRig(); try seed(r); try await r.on(["history.data": .array(HistoryKind.allCases.map { .string($0.rawValue) })])
        // Files that must not be opened cannot be: any try would be counted as unreadable.
        for p in [".claude/.credentials.json", ".codex/auth.json", ".codex/state_5.sqlite", ".gemini/antigravity/conversations/b1.db", ".gemini/antigravity/brain/b1/token.pem"] { chmod(r.home.appending(path: p).path, 0) }
        // T3 Code's drivers, the newer ones as AllowanceParser.t3Accounts reads them.
        let t = try await T3(r); for (i, w) in ["claudeAgent", "codex", "antigravity", "cursor", "opencode", "githubCopilot", "muse"].enumerated() { try await t.thread("t\(i)", "Said there", w); try await t.say("m\(i)", "x", "Asked in T3 with \(w), key \(CopyRig.secrets[0])", in: "t\(i)") }
        let s = await r.engine().run("asked"); #expect(quiet(s), "\(s.problems) \(String(describing: s.waitingFor))"); #expect(!s.leftOut.contains { $0.why == "unreadable" }, "\(s.leftOut)")
        let all = try await r.copies(), got = Set(all.map { "\($0.provider.rawValue)/\($0.kind.rawValue)" })
        // The first three, as 1.0.1 copied them.
        for p in Provider.first { for k in HistoryKind.kept(by: p) { #expect(got.contains("\(p.rawValue)/\(k.rawValue)"), "\(p) \(k)") } }
        #expect(got.filter { g in Provider.first.contains { g.hasPrefix($0.rawValue + "/") } }.count == 26)
        // A chat run in T3 Code with a newer provider is that provider's, not Codex's.
        let newer = Provider.allCases.filter { !Provider.first.contains($0) }, t3 = Set(newer.filter { $0 != .gemini })
        for p in t3 { #expect(got.contains("\(p.rawValue)/t3"), "\(p)") }
        #expect(got.count == 26 + t3.count)
        // Kept by them, and not copied yet: CopyScan has no reader for their own chat folders, and no T3 Code driver is known for Gemini CLI.
        // When one is added, this fails and wants moving up.
        withKnownIssue("Newer providers' own chats are not copied yet") {
            for p in newer { for k in HistoryKind.kept(by: p) where k != .t3 || !t3.contains(p) { #expect(got.contains("\(p.rawValue)/\(k.rawValue)"), "\(p) \(k)") } }
        }
        let text = try await r.everything()
        for x in CopyRig.secrets + ["TOOLSAID", "NEVEROPEN", "not json"] { #expect(!text.contains(x), "\(x.prefix(6))… is in a copy") }
        for x in ["Repair audio drift", "Look for the clip", "Prefers short cuts", "let a = 1", "1. Cut", "Cut tight", "Grade the sunset", "Child looks", "Old grade", "1. Grade", "Likes teal", "Look twice", "Shared skill", "Plan the shoot", "Child scouts", "Go early", "Bring lights", "Scout first", "Asked in T3 with codex", #""model":"opus""#] { #expect(text.contains(x), "\(x) is missing") }
        #expect(s.leftOut.first { $0.why == "private" }?.text.contains("may contain private details") == true, "\(s.leftOut)")
        #expect(all.filter { $0.kind == .pictures && $0.provider != .antigravity }.count == 4)     // one in each chat, one in each folder of pictures
        let chat = try #require(all.first { $0.chat == "s1" && $0.kind == .chats }); #expect(chat.title == "Repair audio drift" && chat.project == "film")
        #expect(try await r.engine().run("asked").counts.versions == s.counts.versions)               // nothing changed, nothing new
    }
    /// A login is not a chat because it ends in .jsonl, however its name is written. A project about tokens is an ordinary project.
    @Test func aChatEndingDoesNotOpenALogin() async throws {
        let r = try await CopyRig(), bad = [".claude/projects/-work-a/token.jsonl", ".claude/projects/-work-a/My-Token.jsonl", ".claude/projects/Secrets/a.jsonl", ".codex/sessions/2026/12/20/Auth.json", ".codex/sessions/.Credentials/a.jsonl"]
        for p in bad { try r.write(p, CopyRig.said("NEVEROPEN")); chmod(r.home.appending(path: p).path, 0) }; try r.write(".claude/projects/token-meter/k1.jsonl", CopyRig.said("Count them")); try await r.on([:])
        let s = await r.engine().run("asked"); #expect(!s.leftOut.contains { $0.why == "unreadable" }, "\(s.leftOut)"); #expect(try await r.copies().map(\.chat) == ["k1"]); let t = try await r.everything(); #expect(t.contains("Count them") && !t.contains("NEVEROPEN"))
    }
    @Test func onlyWhatWasChosenIsRead() async throws {
        let r = try await CopyRig(); try seed(r); try await r.on(["history.data": .array(["chats", "subagents"]), "history.data_codex": .array(["archived"]), "history.data_antigravity": "none"])
        chmod(r.home.appending(path: ".claude/plans/plan.md").path, 0); chmod(r.home.appending(path: ".gemini/antigravity/brain/b1/map.png").path, 0)
        let s = await r.engine().run("asked"); #expect(quiet(s), "\(s)")
        #expect(Set(try await r.copies().map { "\($0.provider.rawValue)/\($0.kind.rawValue)" }) == ["claude/chats", "claude/subagents", "codex/archived"])
        // Wanted after all: what was passed over is copied now.
        try await r.choose(["history.data_codex": "same"]); _ = await r.engine().run("asked")
        #expect(Set(try await r.copies().filter { $0.provider == .codex }.map(\.kind)) == [.chats, .subagents, .archived])
        let k = await r.engine().status().kinds; #expect(k.first { $0.provider == .codex && $0.kind == .fileHistory }?.can == false); #expect(k.first { $0.provider == .antigravity && $0.kind == .chats }?.kept == false)
    }
    @Test func aChatThatIsArchivedIsTheSameChat() async throws {
        let r = try await CopyRig(), live = ".codex/sessions/2026/12/20/rollout-2026-12-20T10-00-00-\(Self.codexID).jsonl", old = ".codex/archived_sessions/rollout-2026-12-20T10-00-00-\(Self.codexID).jsonl"
        try r.write(live, CopyRig.codex(Self.codexID, "Grade the sunset")); try await r.on(["history.data": .array(["chats", "archived"])]); _ = await r.engine().run("asked")
        try FileManager.default.createDirectory(at: r.home.appending(path: old).deletingLastPathComponent(), withIntermediateDirectories: true); try FileManager.default.moveItem(at: r.home.appending(path: live), to: r.home.appending(path: old))
        let s = await r.engine().run("asked"); #expect(s.counts.items == 1 && s.counts.versions == 1 && s.counts.gone == 0, "\(s.counts)")
    }
    @Test func compressedCodexChats() async throws {
        guard let z = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: FileManager.default.isExecutableFile) else { return }
        let r = try await CopyRig(), u = try r.write(".codex/sessions/2026/12/20/rollout-2026-12-20T10-00-00-\(Self.codexID).jsonl", CopyRig.codex(Self.codexID, "Squeezed \(CopyRig.secrets[0])"))
        let p = Process(); p.executableURL = URL(fileURLWithPath: z); p.arguments = ["-q", "--rm", u.path]; try p.run(); p.waitUntilExit()
        try await r.on(); #expect(quiet(await r.engine().run("asked"))); let t = try await r.everything(); #expect(t.contains("Squeezed") && !t.contains(CopyRig.secrets[0]))
    }
    /// A number is as private as a word. Under a private name, or in what a tool gave back, nothing stays. A count anywhere else does.
    @Test func noPrivateValueStaysWhateverItIsMadeOf() async throws {
        let r = try await CopyRig(); var id: String?
        try r.write(r.chat, CopyRig.said("Safe words") + #"{"type":"system","env":{"PIN":123456},"mcpServers":{"demo":{"password":654321,"on":true}},"usage":{"input_tokens":4711}}"# + "\n" + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":975310}]},"toolUseResult":864209}"# + "\n")
        try r.write(".codex/sessions/2026/12/20/rollout-2026-12-20T10-00-00-\(Self.codexID).jsonl", CopyRig.codex(Self.codexID, "Codex words") + #"{"type":"response_item","payload":{"type":"function_call_output","output":246810}}"# + "\n" + #"{"type":"response_item","payload":{"type":"function_call","name":"run","arguments":"{\"cmd\":\"ls\",\"env\":{\"PIN\":135791}}"}}"# + "\n")
        let bad = [#"{"env":{"PIN":"violet"}}"#, #"{"\u0065nv":{"PIN":"violet"}}"#, "{\n // mine\n \"model\": \"violet\",\n}", "[mcp_servers.a]\nurl = \"violet\"\n", "[shell]\nenv = { PIN = \"violet\" }\n", "services:\n  a:\n    environment:\n      PIN: violet\n", "PIN=violet\nexport B=2\n", #"{"a":[{"password":808080}]}"#]
        for (i, t) in bad.enumerated() { try r.write(".claude/file-history/s1/bad\(i)@v1", t) }
        let good = ["let env = 1\nprint(env)\n", #"{"name":"plain","count":3}"#, "[tool]\nname = \"plain\"\n", "import os\nPLAIN = 3\n"]; for (i, t) in good.enumerated() { try r.write(".claude/file-history/s1/good\(i)@v1", t) }
        try await r.on(["history.data": .array(["chats", "file-history"]), "history.away": "stage"]); let away = r.top.appending(path: "gone"); try FileManager.default.moveItem(at: r.place, to: away)
        for turn in 0..<2 {
            if turn == 1 { try FileManager.default.moveItem(at: away, to: r.place) }; let s = await r.engine().run("asked"), all = try await turn == 1 ? r.everything() : r.copies().map { try r.text($0, r.base.appending(path: "history-waiting/\(Text.shortHash("ssd"))/copies")) }.joined() + r.db.run("SELECT record FROM copies_version").compactMap { $0["record"]?.string }.joined(); id = try await r.copies().first { $0.chat == "s1" && $0.kind == .chats }?.id
            for x in ["123456", "654321", "975310", "864209", "246810", "135791", "violet", "808080"] { #expect(!all.contains(x), "\(x), turn \(turn)") }; for x in ["Safe words", "Codex words", "4711", "print(env)", "PLAIN = 3"] { #expect(all.contains(x), "\(x), turn \(turn)") }
            #expect(try await r.copies().count { $0.kind == .fileHistory } == good.count); #expect(s.leftOut.first { $0.why == "private" }.map { $0.count >= bad.count } == true, "\(s.leftOut)")
        }
        let c = try #require(try await r.copies().first { $0.id == id }); #expect((c.left["private"] ?? 0) >= 2 && (c.left["tools"] ?? 0) >= 2, "\(c.left)")
        let out = try await r.engine().restore(c.id, to: r.top.appending(path: "back")); for n in try FileManager.default.contentsOfDirectory(atPath: out.path) { let t = try String(contentsOf: out.appending(path: n), encoding: .utf8); for x in ["123456", "654321", "975310", "864209"] { #expect(!t.contains(x)) } }
    }
    @Test func aSecondLabelCannotHideTheValueFromTheCopyFilter() async throws {
        let r = try await CopyRig()
        let lines = ["Authorization: Basic Bearer Orchard/Lamp9", "token=secret: Orchard/Lamp9",
                     "token=secret is Orchard/Lamp9", "token=Bearer Orchard/Lamp9", "password=secret: \"Orchard/Lamp9\""]
        for line in lines {
            let clean = Redact.text("Start \(line) Finish")
            #expect(!clean.contains("Orchard") && clean.hasPrefix("Start ") && clean.hasSuffix(" Finish"))
            #expect(Redact.text(clean) == clean)
        }
        for short in ["pwd", "psk"] {
            #expect(Redact.text("token=\(short) is Orchard/Lamp9 end") == "token=[removed] end")
        }
        #expect(Redact.text("token=Bearer Elm7 end") == "token=[removed] end")
        let message = "Keep this sentence. " + lines.joined(separator: " and ") + " End of note."
        try r.write(r.chat, CopyRig.said(message.replacingOccurrences(of: "\"", with: "\\\"")))
        try await r.on()
        #expect(quiet(await r.engine().run("asked")))
        let saved = try await r.everything()
        #expect(saved.contains("Keep this sentence.") && saved.contains("End of note.") && !saved.contains("Orchard"))
        let copy = try #require(try await r.copies().first)
        let out = try await r.engine().restore(copy.id, to: r.top.appending(path: "back"))
        let restored = try FileManager.default.contentsOfDirectory(atPath: out.path)
            .map { try String(contentsOf: out.appending(path: $0), encoding: .utf8) }.joined()
        #expect(restored.contains("Keep this sentence.") && restored.contains("End of note.") && !restored.contains("Orchard"))
    }
    /// A copy from before the stricter check is made again, and the one that may hold too much is named.
    @Test(arguments: [1, 2]) func copiesFromAnEarlierCheckAreMadeAgainAndSaid(previous: Int64) async throws {
        let r = try await CopyRig(); try r.write(r.chat, CopyRig.said("one")); try await r.on(); #expect(quiet(await r.engine().run("asked"))); let old = try #require(try await r.copies().first)
        try await r.db.run("UPDATE copies_version SET record=json_set(record,'$.rules',?)", [.int(previous)]); try await r.db.run("UPDATE copies_seen SET rules=?", [.int(previous)]); #expect(await r.engine().status().leftOut.contains { $0.why == "older_check" && $0.count == 1 })
        #expect(quiet(await r.engine().run("asked"))); #expect(try await r.db.run("SELECT rules FROM copies_seen").allSatisfy { $0["rules"]?.int == 3 }); #expect(try await r.copies().contains { $0.id == old.id })
    }
    @Test func linksInsideAreNotFollowed() async throws {
        let r = try await CopyRig(); try r.write(r.chat, CopyRig.said("Real")); let far = try r.write("private/x.jsonl", CopyRig.said("ELSEWHERE"))
        try FileManager.default.createSymbolicLink(at: r.home.appending(path: ".claude/projects/-work-film/link.jsonl"), withDestinationURL: far); try FileManager.default.createSymbolicLink(at: r.home.appending(path: ".claude/projects/away"), withDestinationURL: far.deletingLastPathComponent())
        try await r.on(); _ = await r.engine().run("asked"); #expect(try await !r.everything().contains("ELSEWHERE")); #expect(try await r.copies().count == 1)
    }
    /// Wherever it stands in a long text, and whatever is around it.
    @Test func aSecretInALongText() {
        for pad in [0, 7, 299, 301, 650, 5000, 70000] { for gap in [" ", "\n", "é "] { for x in ["password: \(CopyRig.secrets[2])", "key \(CopyRig.secrets[1])", CopyRig.secrets[3], "Cookie: " + String(repeating: "dummydummy", count: 200), "password:\n  \(CopyRig.secrets[2])"] {
            let fill = String(String(repeating: "some wörds here\u{2019}s token use, ", count: pad / 30 + 1).prefix(pad)), t = Redact.text(fill + gap + x + gap + fill)
            #expect(!t.lowercased().contains("dummy"), "\(pad) \(x.prefix(12))"); #expect(t.hasPrefix(fill) && t.hasSuffix(fill))
        } } }
    }
    /// `head -20` of a key file, and much more after it: the end of the key never comes.
    @Test func aKeyThatWasCutOffGoesToo() {
        let body = (0..<19).map { _ in String(repeating: "Dum+my/8", count: 8) }, rest = String(repeating: " Then the build went on.", count: 2000)
        for gap in ["\n", "\\n"] { for kind in ["RSA PRIVATE KEY", "OPENSSH PRIVATE KEY", "PGP PRIVATE KEY BLOCK"] {
            let t = Redact.text("cat it" + gap + (["-----BEGIN \(kind)-----"] + body).joined(separator: gap) + gap + "\"" + rest); #expect(!t.contains("Dum+my")); #expect(t.hasPrefix("cat it") && t.hasSuffix(rest))
        } }
        let t = ContinuousClock().measure { _ = Redact.text(String(repeating: "-----BEGIN PRIVATE KEY-----", count: 40_000)) }; #expect(t < .seconds(5), "\(t)")
    }
    @Test func ordinaryWritingStays() {
        for s in ["Use the token bucket algorithm", "The password field is too narrow", "secret garden", "input_tokens 120", "commit 3f2a9c1d7e5b4a6c8d0e1f2a3b4c5d6e7f8a9b0c", "0199aaaa-0000-7000-8000-000000000001", "https://example.com/a/b?c=d", "basic idea: cut first"] { #expect(Redact.text(s) == s, "\(Redact.text(s))") }
        for s in CopyRig.secrets.prefix(2) + [CopyRig.secrets[3], CopyRig.secrets[4]] { #expect(Redact.text("here \(s) there") == "here [removed] there", "\(s.prefix(5))") }
        for s in ["password: \(CopyRig.secrets[2])", "PASSWORD=\(CopyRig.secrets[2])", #"{"api_key": "\#(CopyRig.secrets[2])"}"#, "Cookie: a=\(CopyRig.secrets[2])", "postgres://u:\(CopyRig.secrets[2])@h/db", "-----BEGIN RSA PRIVATE KEY-----\n\(CopyRig.secrets[2])\n-----END RSA PRIVATE KEY-----", "the password is \(CopyRig.secrets[2])", "s\u{200B}k-ant-dummy0000000000000000"] { #expect(!Redact.text(s).contains("dummy"), "\(Redact.text(s))") }
    }
}

/// Cowork: a home of its own for each session, made up here. What the person gave it lies beside its chats.
@Suite struct CoworkCopiesTests {
    static let way = "Library/Application Support/Claude/local-agent-mode-sessions/acc/org/", session = way + "local_1/", chats = session + ".claude/projects/-sessions-made-up/"
    static func seed(_ r: CopyRig) throws {
        try r.write(chats + "w1.jsonl", CopyRig.said("Plan the party")); try r.write(chats + "w1/subagents/agent-k1.jsonl", CopyRig.said("Count the chairs")); try r.write(chats + "w1/tool-results/a.txt", "twelve chairs\n")
        try r.write(way + "agent/local_2/.claude/projects/-sessions-other/w2.jsonl", CopyRig.said("Write the cards"))
        // None of these is a chat, or may ever be opened.
        for f in [chats + "audit.jsonl", chats + "audit.jsonl.zst", session + "audit.jsonl", session + "uploads/letter.txt", session + "outputs/list.jsonl", session + ".claude/settings.json", session + ".claude/.credentials.json", session + ".claude/history.jsonl", way + "local_1.json", way + "skills/x.jsonl"] { chmod(try r.write(f, "{\"private\":\"kingfisher\"}\n").path, 0) }
        chmod(r.home.appending(path: session + "uploads").path, 0)
    }
    static func open(_ r: CopyRig) { chmod(r.home.appending(path: session + "uploads").path, 0o700) }
    @Test func itsChatsAreCopiedAndNothingBesideThem() async throws {
        let r = try await CopyRig(); try Self.seed(r); defer { Self.open(r) }; try await r.on(["history.data": .array(["chats", "subagents"])])
        let s = await r.engine().run("asked"); #expect(quiet(s), "\(s)"); let c = try await r.copies()
        #expect(Set(c.map(\.name)) == ["cowork/local_1/-sessions-made-up/w1.jsonl", "cowork/local_1/-sessions-made-up/w1/subagents/agent-k1.jsonl", "cowork/local_2/-sessions-other/w2.jsonl"], "\(c.map(\.name))")
        #expect(Set(c.map { "\($0.provider.rawValue)/\($0.kind.rawValue)" }) == ["claude/chats", "claude/subagents"] && c.allSatisfy { $0.project == "film" }, "the project is what the chat says"); #expect(try await !r.everything().contains("kingfisher"))
        // It goes on from there, and one that went is known to have gone.
        try r.append(Self.chats + "w1.jsonl", CopyRig.said("And the cake")); r.clock += 60; _ = await r.engine().run("asked"); #expect(try await r.copies().contains { try r.text($0).contains("cake") })
        try FileManager.default.removeItem(at: r.home.appending(path: Self.way + "agent")); r.clock += 60; let gone = await r.engine().run("asked"); #expect(gone.counts.gone == 1 && quiet(gone), "\(gone.counts)")
    }
    @Test(arguments: ["core", "all"]) func theReadableFoldersHaveThemToo(_ level: String) async throws {
        let r = try await CopyRig(); try Self.seed(r); defer { Self.open(r) }; try await r.on(["history.level": .string(level)]); let s = await r.engine().run("asked"); #expect(quiet(s), "\(s)")
        let t = r.place.appending(path: level == "all" ? "originals/pro" : "core/pro"), names = (FileManager.default.enumerator(atPath: t.path)?.allObjects as? [String] ?? []).filter { $0.hasPrefix("claude-cowork/") && ($0 as NSString).pathExtension.count > 0 && !($0 as NSString).lastPathComponent.hasPrefix(".") }.map { ($0 as NSString).lastPathComponent }
        #expect(Set((FileManager.default.enumerator(atPath: t.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix("w1.jsonl") || $0.hasSuffix("a.txt") }.map { KeptClear.chat($0) }) == ["w1"], "clearing a chat takes all of it")
        #expect(names.sorted() == ["a.txt", "agent-k1.jsonl", "w1.jsonl", "w2.jsonl"], "\(names)"); #expect(s.originals?.tools.first { $0.id == "claude-cowork" }?.saved == 4, "\(String(describing: s.originals?.tools))")
    }
    /// Off: no new ones, and what was saved stays and is not said to have gone.
    @Test func itsSwitchTurnsItOffAlone() async throws {
        let r = try await CopyRig(); try Self.seed(r); defer { Self.open(r) }; try r.write(".claude/projects/-work-film/s1.jsonl", CopyRig.said("Hello")); try await r.on(["history.level": "core"]); #expect(quiet(await r.engine().run("asked"))); let had = try await r.copies().filter { $0.name.hasPrefix("cowork/") }.count; #expect(had == 3)
        try await r.choose(["history.cowork": false]); try r.append(Self.chats + "w1.jsonl", CopyRig.said("And the cake")); r.clock += 60; let s = await r.engine().run("asked")
        #expect(quiet(s) && s.counts.gone == 0 && s.originals?.tools.contains { $0.id == "claude-cowork" } == false && s.originals?.tools.contains { $0.id == "claude" } == true, "\(s)")
        let c = try await r.copies(); #expect(c.filter { $0.name.hasPrefix("cowork/") }.count == had && !c.contains { (try? r.text($0).contains("cake")) == true } && c.contains { !$0.name.hasPrefix("cowork/") })
        #expect(HistoryPlan([:]).cowork && !HistoryPlan(["history.cowork": false]).cowork && !HistoryPlan([:]).savesSame(as: HistoryPlan(["history.cowork": false])))
    }
    @Test func theOnlyWayIn() {
        for p in ["a/o", "a/o/agent", "a/o/local_1", "a/o/local_1/.claude", "a/o/local_1/.claude/projects", "a/o/agent/local_1/.claude/projects/f/s/subagents"] { #expect(CoworkPlace.allows(p.split(separator: "/").map(String.init), directory: true), "\(p)") }
        for p in ["a/o/skills", "a/o/local_1/uploads", "a/o/local_1/.claude/plugins", "a/o/local_1/../x", "a/o/agent/other"] { #expect(!CoworkPlace.allows(p.split(separator: "/").map(String.init), directory: true), "\(p)") }
        #expect(!CoworkPlace.allows(["a", "o", "local_1", "audit.jsonl"], directory: false) && CoworkPlace.inside(["a", "o", "local_1", ".claude", "projects", "f", "s.jsonl"])?.parts == ["f", "s.jsonl"] && CoworkPlace.inside(["a", "o", "local_1", ".claude", "projects"]) == nil)
    }
}
