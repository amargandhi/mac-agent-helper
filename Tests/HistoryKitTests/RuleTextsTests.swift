import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private func quoted(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
/// What Claude Code writes at the start of a chat.
private func given(_ session: String, _ time: String, _ files: [(type: String, path: String, text: String)]) -> String {
    #"{"type":"attachment","sessionId":"\#(session)","timestamp":"\#(time)","attachment":{"type":"instructions","files":[\#(files.map { #"{"type":"\#($0.type)","path":"\#($0.path)","content":\#(quoted($0.text))}"# }.joined(separator: ","))]}}"#
}
private func codexGiven(_ text: String, _ time: String) -> String { #"{"timestamp":"\#(time)","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":\#(quoted(text))}]}}"# }
private func skillGiven(_ session: String, _ time: String, _ folder: String, _ text: String) -> String {
    #"{"type":"user","isMeta":true,"sessionId":"\#(session)","timestamp":"\#(time)","message":{"content":[{"type":"text","text":\#(quoted("Base directory for this skill: \(folder)\n\n" + text))}]}}"#
}
extension UsageMac {
    fileprivate func turnOff(_ parts: SavedPart...) async throws {
        try await context.db.run("CREATE TABLE IF NOT EXISTS setup_choice(field TEXT PRIMARY KEY, value TEXT NOT NULL)")
        for p in parts { try await context.db.run("INSERT OR REPLACE INTO setup_choice(field,value) VALUES(?,'false')", [.text(p.field)]) }
    }
    fileprivate func texts() async throws -> [String] { try await context.db.run("SELECT body FROM rule_text ORDER BY body").compactMap { $0["body"]?.string } }
    fileprivate func files(_ part: String? = nil) async throws -> [RuleFile] { try await engine.ruleFiles(part, limit: 100).files }
    fileprivate func settle() async throws { for _ in 0..<20 { if try await !count() { break } }; while await engine.joinRuns(nil, deadline: 60, rest: 0) {} }
}

@Suite struct RuleTextsTests {
    private let t = "2026-05-01T10:0"

    @Test func theSameWordsAreHereOnceWithEveryPlaceAndChat() async throws {
        let m = try await UsageMac(), own = m.home + "/.claude/CLAUDE.md"
        for (i, folder) in ["/work/Park", "/work/Park-second"].enumerated() {
            let s = "s\(i)"; try m.write([given(s, t + "\(i):00Z", [("User", own, "Be brief.\n"), ("Project", folder + "/CLAUDE.md", "Build with make.")]), reply("\(i)", t + "\(i):05Z", session: s, cwd: folder)], s + ".jsonl")
        }
        let text = "# AGENTS.md instructions for /work/Brook\n\n<INSTRUCTIONS>\nBe brief.\n\n--- project-doc ---\n\nBuild with make.\n</INSTRUCTIONS>"
        try m.write([meta("c1", t + "5:00Z"), codexGiven(text, t + "5:01Z"), turn(t + "5:02Z"), total(t + "5:03Z", [100, 0, 0, 10, 0])], ".codex/sessions/2026/c1.jsonl")
        try await m.settle()
        #expect(try await m.texts() == ["Be brief.", "Build with make."], "two providers and three folders, and each once")
        let all = try await m.files(); func file(_ end: String) -> RuleFile? { all.first { $0.place.hasSuffix(end) } }
        #expect(Set(all.map(\.place)) == ["~/.claude/CLAUDE.md", "/work/Park/CLAUDE.md", "/work/Park-second/CLAUDE.md", "/work/Brook/AGENTS.md", RuleTexts.short(m.chats.path + "/.codex/AGENTS.md", home: m.home)], "\(all.map(\.place))")
        let mine = try #require(file("~/.claude/CLAUDE.md")); #expect(mine.kind == .user && mine.inAll == 1 && mine.versions.first?.chats == 3 && mine.versions.first?.saved == true && mine.chats == 3)
        #expect(mine.versions.first?.first == at(t + "0:00Z") && mine.projects.map(\.chats).reduce(0, +) == 3)
        #expect(file("Brook/AGENTS.md")?.kind == .agents && file("Park/CLAUDE.md")?.kind == .project, "the same words, and each file is what its tool says")
        let mark = try #require(mine.versions.first).mark, w = try #require(try await m.engine.ruleWords(String(mark.prefix(8))))
        #expect(w.text == "Be brief." && w.chats == 3 && w.places.count == 2 && Set(w.providers.map(\.name)) == ["claude", "codex"])
        #expect(try await m.files("second").map(\.place) == ["/work/Park-second/CLAUDE.md"]); #expect(try await m.engine.ruleFiles(nil, limit: 2).total == 5)
        #expect(try await m.engine.ruleWords("ffffffff") == nil); #expect(try await m.engine.ruleWords("' OR 1") == nil)
    }
    @Test func aChangedFileIsAnotherVersionAndNoLoginIsKept() async throws {
        let m = try await UsageMac(), place = "/work/Park/CLAUDE.md"
        try m.write([given("s1", t + "0:00Z", [("Project", place, "One.")]), reply("1", t + "0:05Z")], "s1.jsonl")
        try m.write([given("s2", t + "1:00Z", [("Project", place, "Two. password: hunter2-dummy-pass")]), reply("2", t + "1:05Z", session: "s2")], "s2.jsonl")
        try m.write([given("s3", t + "2:00Z", [("Project", place, String(repeating: "long ", count: 60_000))]), reply("3", t + "2:05Z", session: "s3")], "s3.jsonl")
        try await m.settle(); let f = try #require(try await m.files().first)
        #expect(f.inAll == 3 && f.versions.map(\.saved) == [false, true, true] && f.versions.map(\.chats) == [1, 1, 1])
        let all = try await m.texts(); #expect(all.count == 2 && all.contains("One.") && !all.joined().contains("hunter2"), "\(all)")
    }
    /// Off: the fingerprint is written down as before, and no word or place.
    @Test func eachSwitchTurnsOffItsOwn() async throws {
        let m = try await UsageMac(); try await m.turnOff(.rules)
        try m.write([given("s1", t + "0:00Z", [("Project", "/work/Park/CLAUDE.md", "One."), ("AutoMem", "/work/m/MEMORY.md", "Remember.")]), reply("1", t + "0:05Z")], "s1.jsonl"); try await m.settle()
        #expect(try await m.texts() == ["Remember."]); #expect(try await m.files().map(\.kind) == [.memory])
        #expect(try await m.context.db.run("SELECT 1 FROM job_rule_use").count == 2)
        let n = try await UsageMac("two"); try await n.turnOff(.guides, .rules)
        try n.write([given("s1", t + "0:00Z", [("Project", "/work/Park/CLAUDE.md", "One."), ("AutoMem", "/work/m/MEMORY.md", "Remember.")]), reply("1", t + "0:05Z")], "s1.jsonl"); try await n.settle()
        #expect(try await n.texts().isEmpty); #expect(try await n.files().isEmpty)
    }
    /// The chats that were read before the words were kept: only the start of each is read, once.
    @Test func chatsFromBeforeAreFilledInOnce() async throws {
        let m = try await UsageMac(), db = m.context.db, whole = "# AGENTS.md instructions for /work/Brook\n\n<INSTRUCTIONS>\nBuild with make.\n</INSTRUCTIONS>"
        for i in 0..<30 { try m.write([given("s\(i)", t + "0:00Z", [("Project", "/work/Park/CLAUDE.md", "One.\n")]), reply("\(i)", t + "0:05Z", session: "s\(i)")], "s\(i).jsonl") }
        try m.write([meta("c1", t + "5:00Z"), codexGiven(whole, t + "5:01Z"), turn(t + "5:02Z"), total(t + "5:03Z", [100, 0, 0, 10, 0])], "c1.jsonl"); try await m.settle()
        // As the older version left it.
        try await db.run("DELETE FROM rule_text"); try await db.run("DELETE FROM rule_place"); try await db.run("UPDATE job_rules SET hash=? WHERE kind=2", [.blob(RuleTexts.hash("One.\n"))]); try await db.run("UPDATE job_rules SET hash=? WHERE kind=4", [.blob(RuleTexts.hash(whole))])
        try await db.run("DELETE FROM kv WHERE k='rule_past'"); #expect(try await m.engine.ruleFiles(nil, limit: 9).isReading)
        try await m.settle()
        #expect(try await db.get("rule_past") == "done"); #expect(try await m.texts() == ["Build with make.", "One."])
        #expect(try await db.run("SELECT 1 FROM job_rules").count == 2, "the older fingerprints of the same words are gone"); #expect(try await db.run("SELECT 1 FROM job_rule_use").count == 31)
        let f = try await m.engine.ruleFiles("Park", limit: 9); #expect(!f.isReading && f.files.first?.chats == 30)
        // Cleared by the owner: a later look does not bring it back.
        try await Cleared.set("chats", [Date().timeIntervalSince1970], db); for x in ["rule_text", "rule_place", "job_rule_use", "job_rules"] { try await db.run("DELETE FROM \(x)") }; try await db.run("DELETE FROM kv WHERE k='rule_past'")
        try await m.settle(); #expect(try await m.texts().isEmpty)
    }
    @Test func partsOfAMessage() {
        let two = RuleTexts.codex("# AGENTS.md instructions for /w/a\n\n<INSTRUCTIONS>\nA\n\n--- project-doc ---\n\nB\n</INSTRUCTIONS>", home: "/h/.codex")
        #expect(two.map(\.place) == ["/h/.codex/AGENTS.md", "/w/a/AGENTS.md"] && two.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) } == ["A", "B"])
        #expect(RuleTexts.codex("# AGENTS.md instructions\n\n<INSTRUCTIONS>\nA\n</INSTRUCTIONS>", home: "/h/.codex").map(\.place) == ["/h/.codex/AGENTS.md"]); #expect(RuleTexts.codex("# AGENTS.md instructions for /w/a\nplease", home: nil).map(\.place) == [nil])
        #expect(RuleTexts.codexHome("/h/.codex/archived_sessions/2026/r.jsonl") == "/h/.codex" && RuleTexts.codexHome("/h/.codex/sessions/2026/r.jsonl") == "/h/.codex" && RuleTexts.codexHome("/h/r.jsonl") == nil)
        #expect(RuleTexts.skill("Base directory for this skill: /a/b\n\n# Do\nit\n\nARGUMENTS: now") == "\n# Do\nit"); #expect(RuleTexts.short("/Users/sam/x", home: "/Users/sam") == "~/x" && RuleTexts.short("/Users/made-upx/x", home: "/Users/made-up") == "/Users/made-upx/x")
    }
}

/// Memories and skills where they lie. All of it made up.
@Suite struct GuideFilesTests {
    private func write(_ m: UsageMac, _ path: String, _ text: String) throws { let f = m.folder.appending(path: path); try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(text.utf8).write(to: f) }
    private func rig() async throws -> (UsageMac, GuideFiles, [GuideFiles.Folder]) {
        let m = try await UsageMac(); try await m.settle(); let c = m.folder.appending(path: ".claude/projects"); try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        return (m, GuideFiles(), GuideFiles.places([c, m.folder.appending(path: ".codex/sessions")], home: nil))
    }
    private func run(_ m: UsageMac, _ g: GuideFiles, _ p: [GuideFiles.Folder]) async throws -> Int { try await g.run(m.context.db, p, home: m.folder.path, walked: true, rest: 0) }

    @Test func eachVersionIsKeptAndAFileThatDidNotChangeIsNotOpened() async throws {
        let (m, g, p) = try await rig(), memory = ".claude/projects/-work-Park/memory/MEMORY.md"
        try write(m, memory, "One.\n"); try write(m, ".claude/skills/check/SKILL.md", "# Check"); try write(m, ".codex/memories/memory_summary.md", "Short.")
        #expect(try await run(m, g, p) == 3 && g.opened == 3); #expect(try await run(m, g, p) == 0 && g.opened == 3)
        try write(m, memory, "One, and two.\n"); #expect(try await run(m, g, p) == 1 && g.opened == 4)
        let f = try #require(try await m.files("MEMORY.md").first); #expect(f.place == "~/" + memory && f.kind == .memory && f.inAll == 2 && f.chats == 0 && f.versions.allSatisfy(\.saved))
        #expect(try await m.texts() == ["# Check", "One, and two.", "One.", "Short."]); #expect(try await m.files("SKILL.md").first?.name == "check")
        // Not twice in half an hour, unless everything was walked through.
        try write(m, memory, "Three."); #expect(try await g.run(m.context.db, p, home: m.folder.path, walked: false, rest: 0) == 0)
        // The last line read again by a new helper is no new version.
        #expect(try await run(m, GuideFiles(), p) == 1); #expect(try await run(m, GuideFiles(), p) == 0)
    }
    @Test func whatIsLongPrivateOrALinkStaysOut() async throws {
        let (m, g, p) = try await rig(), fm = FileManager.default
        try write(m, ".codex/memories/raw_memories.md", String(repeating: "a", count: RuleTexts.guide + 1)); try write(m, ".codex/memories/api-secret.md", "x"); try write(m, ".codex/memories/notes.txt", "x"); try write(m, ".codex/skills/.system/SKILL.md", "x")
        try write(m, ".claude/projects/-work-Park/chat.md", "x"); try write(m, ".claude/projects/-work-Park/other/x.md", "x"); try write(m, ".claude/skills/check/more.md", "x"); try write(m, "elsewhere/SKILL.md", "x"); try write(m, ".codex/memories/login.md", "Use password: hunter2-dummy-pass")
        try fm.createSymbolicLink(at: m.folder.appending(path: ".claude/skills/away"), withDestinationURL: m.folder.appending(path: "elsewhere"))
        #expect(try await run(m, g, p) == 1); let all = try await m.texts(); #expect(all.count == 1 && !all[0].contains("hunter2"), "\(all)")
    }
    @Test func offKeepsWhatIsThereAndAddsNothing() async throws {
        let (m, g, p) = try await rig(); try write(m, ".claude/skills/check/SKILL.md", "One"); #expect(try await run(m, g, p) == 1)
        try await m.turnOff(.guides); try write(m, ".claude/skills/check/SKILL.md", "Two, longer"); #expect(try await run(m, g, p) == 0); #expect(try await m.texts() == ["One"])
        try await m.context.db.run("UPDATE setup_choice SET value='true'"); #expect(try await run(m, g, p) == 1); #expect(try await m.texts() == ["One", "Two, longer"])
    }
    /// A chat has the skill without the lines above its first heading. It is tied to the file it came from, also by a link.
    @Test func aSkillInAChatIsTheVersionOfItsFile() async throws {
        let (m, g, p) = try await rig(); try write(m, ".claude/skills/check/SKILL.md", "---\nname: check\n---\n\n# Check\nLook twice.\n"); _ = try await run(m, g, p)
        try m.write([skillGiven("s1", "2026-05-01T10:00:00Z", "/linked/check", "# Check\nLook twice.\n\nARGUMENTS: this"), reply("1", "2026-05-01T10:00:05Z")]); try await m.settle()
        #expect(try await m.context.db.run("SELECT 1 FROM rule_text").count == 1); let f = try await m.files("SKILL.md"); #expect(Set(f.map(\.place)) == ["~/.claude/skills/check/SKILL.md", "/linked/check/SKILL.md"] && f.allSatisfy { $0.chats == 1 })
        // Another version of it, from before anybody looked.
        try m.write([skillGiven("s2", "2026-05-02T10:00:00Z", "/linked/check", "# Check\nLook once."), reply("2", "2026-05-02T10:00:05Z", session: "s2")], "b.jsonl"); try await m.settle()
        #expect(try await m.files("/linked/").first?.inAll == 2)
    }
}
