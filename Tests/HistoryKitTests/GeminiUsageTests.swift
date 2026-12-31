import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Gemini CLI's chats, made up here in the shape its version 0.71 writes them (see GeminiUsage.swift). No real chat is read.
struct GeminiUsageTests {
    private static let project = "/Users/made-up-one/Orchard"
    private static let model = "gemini-3-flash-preview"

    /// A made-up Mac whose chats folder is one project's `chats` in Gemini CLI's tmp folder.
    private func mac() async throws -> (UsageMac, URL) {
        let top = FileManager.default.temporaryDirectory.appending(path: "gemini-" + UUID().uuidString)
        let base = top.appending(path: ".gemini/tmp/orchard")
        let m = try await UsageMac(folderName: "gemini:default", in: base)
        try Data((Self.project + "\n").utf8).write(to: base.appending(path: ".project_root"))
        return (m, top)
    }
    private func head(_ session: String, kind: String = "main") -> String {
        #"{"sessionId":"\#(session)","projectHash":"\#(GeminiProjects.hash(Self.project))","startTime":"2026-05-01T09:00:00.000Z","lastUpdated":"2026-05-01T09:00:00.000Z","kind":"\#(kind)"}"#
    }
    private func asked(_ id: String, _ time: String) -> String {
        #"{"id":"\#(id)","timestamp":"\#(time)","type":"user","content":[{"text":"say \"tokens\":{ and \"sessionId\":\"x\" out loud"}]}"#
    }
    private func waiting(_ id: String, _ time: String) -> String {
        #"{"id":"\#(id)","timestamp":"\#(time)","type":"gemini","content":"","thoughts":[],"tokens":null,"model":"\#(Self.model)"}"#
    }
    private func answer(_ id: String, _ time: String, input: Int, output: Int, cached: Int = 0, thoughts: Int = 0, tool: Int = 0, calls: Bool = false) -> String {
        let tokens = #"{"input":\#(input),"output":\#(output),"cached":\#(cached),"thoughts":\#(thoughts),"tool":\#(tool),"total":\#(input + output + thoughts + tool)}"#
        let more = calls ? #","toolCalls":[{"id":"call-1","name":"read_file","args":{"file_path":"notes.txt"},"status":"success","timestamp":"\#(time)","displayName":"ReadFile","description":"","renderOutputAsMarkdown":false}]"# : ""
        return #"{"id":"\#(id)","timestamp":"\#(time)","type":"gemini","content":"Done.","thoughts":[{"subject":"Plan","description":"Read it.","timestamp":"\#(time)"}],"tokens":\#(tokens),"model":"\#(Self.model)"\#(more)}"#
    }
    private static let chat = "session-2026-05-01T09-00-c0ffee01.jsonl"
    private static let session = "c0ffee01-0000-4000-8000-000000000001"

    @Test func eachReplyCountsOnceHoweverOftenItIsWrittenAgain() async throws {
        let (m, top) = try await mac(); defer { try? FileManager.default.removeItem(at: top) }
        try m.write([
            head(Self.session), asked("u1", "2026-05-01T09:00:01.000Z"),
            waiting("g1", "2026-05-01T09:00:02.000Z"),
            answer("g1", "2026-05-01T09:00:02.000Z", input: 1000, output: 50, cached: 400, thoughts: 30, tool: 20),
            answer("g1", "2026-05-01T09:00:02.000Z", input: 1000, output: 50, cached: 400, thoughts: 30, tool: 20, calls: true),
            #"{"$set":{"lastUpdated":"2026-05-01T09:00:03.000Z"}}"#,
            asked("u2", "2026-05-01T09:01:00.000Z"),
            answer("g2", "2026-05-01T09:01:01.000Z", input: 2000, output: 10, cached: 1500),
            // Taken back out of the conversation, but its tokens were spent.
            #"{"$rewindTo":"u2"}"#
        ], Self.chat)
        // Prompt tokens hold the cached ones; thoughts are output and tool-use prompts are input.
        #expect(try await m.total() == UsageTokens(newInput: 620 + 500, cacheRead: 400 + 1500, output: 80 + 10, thinking: 30))
        let q = { (g: UsageGroup) in UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), by: g, zone: "UTC") }
        #expect(try await m.report(q(.provider)).rows.map(\.provider) == [.gemini])
        #expect(try await m.report(q(.project)).rows.map(\.id) == ["Orchard"])
        let models = Dictionary(try await m.report(q(.model)).rows.map { ($0.id, $0.figures.requests) }, uniquingKeysWith: +)
        #expect(models == [Self.model: 2])

        // It grows: a reply written once more changes nothing, a new one is added.
        try m.append(answer("g1", "2026-05-01T09:00:02.000Z", input: 1000, output: 50, cached: 400, thoughts: 30, tool: 20, calls: true) + "\n" + answer("g3", "2026-05-01T09:02:00.000Z", input: 300, output: 7) + "\n", Self.chat)
        #expect(try await m.total() == UsageTokens(newInput: 1120 + 300, cacheRead: 1900, output: 97, thinking: 30))
    }

    /// Older versions wrote one object per chat, pretty printed, and wrote it again whole as it grew. Taking it up again copies it to a JSONL file.
    @Test func aChatWrittenWholeAndItsCopyCountOnce() async throws {
        let (m, top) = try await mac(); defer { try? FileManager.default.removeItem(at: top) }
        func object(_ answers: [String]) throws -> Data {
            let messages = try ([asked("u1", "2026-05-01T09:00:01.000Z")] + answers).map { try JSONSerialization.jsonObject(with: Data($0.utf8)) }
            let chat: [String: Any] = ["sessionId": Self.session, "projectHash": GeminiProjects.hash(Self.project), "startTime": "2026-05-01T09:00:00.000Z", "lastUpdated": "2026-05-01T09:05:00.000Z", "messages": messages]
            return try JSONSerialization.data(withJSONObject: chat, options: [.prettyPrinted, .sortedKeys])
        }
        let one = answer("g1", "2026-05-01T09:00:02.000Z", input: 100, output: 5, cached: 40), two = answer("g2", "2026-05-01T09:01:00.000Z", input: 200, output: 6)
        let whole = m.chats.appending(path: "session-2026-05-01T09-00-c0ffee01.json")
        try object([one]).write(to: whole)
        #expect(try await m.total() == UsageTokens(newInput: 60, cacheRead: 40, output: 5))
        // Written again whole with one more reply.
        try object([one, two]).write(to: whole)
        try m.date("session-2026-05-01T09-00-c0ffee01.json", at("2026-05-01T09:06:00Z"))
        #expect(try await m.total() == UsageTokens(newInput: 260, cacheRead: 40, output: 11))
        // Taken up again: the same chat and replies in a JSONL file beside it, and one more.
        try m.write([head(Self.session), asked("u1", "2026-05-01T09:00:01.000Z"), one, two, answer("g3", "2026-05-01T09:10:00.000Z", input: 50, output: 1)], Self.chat)
        #expect(try await m.total() == UsageTokens(newInput: 310, cacheRead: 40, output: 12))
    }

    @Test func aHalfWrittenWholeChatIsMissingNotZero() async throws {
        let (m, top) = try await mac(); defer { try? FileManager.default.removeItem(at: top) }
        try Data(#"{"sessionId":"s","messages":[{"id":"g1","type":"gemini","tokens":{"input":5"#.utf8).write(to: m.chats.appending(path: "session-2026-05-01T09-00-0badf00d.json"))
        #expect(try await m.total() == UsageTokens())
        let missing = try await m.context.db.run("SELECT json_extract(CAST(mark AS TEXT),'$.long') n FROM usage_file").first?["n"]?.int
        #expect(missing == 1)
    }

    @Test func aHelpersChatIsCountedWithTheChatThatStartedIt() async throws {
        let (m, top) = try await mac(); defer { try? FileManager.default.removeItem(at: top) }
        try m.write([head("helper-7", kind: "subagent"), answer("h1", "2026-05-01T09:03:00.000Z", input: 70, output: 3)], "\(Self.session)/helper-7.jsonl")
        #expect(try await m.total() == UsageTokens(newInput: 70, output: 3))
        let path = m.chats.appending(path: "\(Self.session)/helper-7.jsonl").path
        var p = UsageParser(state: UsageState(), path: path, places: UsagePlaces(home: m.home))
        for line in [head("helper-7", kind: "subagent")] { feed(&p, line) }
        #expect(p.state.chat == Self.session && p.state.run == "helper-7")
    }

    /// Its first line looks like Claude's. Only where it is says it is Gemini CLI's.
    @Test func theWriterIsKnownByWhereTheChatIs() {
        let line = head(Self.session)
        var gemini = UsageParser(state: UsageState(), path: "/Users/x/.gemini/tmp/orchard/chats/" + Self.chat, places: UsagePlaces(home: "/Users/x"))
        feed(&gemini, line)
        #expect(gemini.state.tool == .gemini)
        var elsewhere = UsageParser(state: UsageState(), path: "/Users/x/.claude/projects/orchard/a.jsonl", places: UsagePlaces(home: "/Users/x"))
        feed(&elsewhere, #"{"type":"user","sessionId":"s","message":{}}"#)
        #expect(elsewhere.state.tool == .claude)
        for (path, yes) in [("/h/.gemini/tmp/p/chats/session-a.jsonl", true), ("/h/.gemini/tmp/p/chats/session-a.json", true), ("/h/.cache/.gemini/tmp/p/chats/parent/agent.jsonl", true),
                            ("/h/.gemini/tmp/p/logs/session-a.jsonl", false), ("/h/.gemini/tmp/p/chats/notes.jsonl", false), ("/h/other/tmp/p/chats/session-a.jsonl", false),
                            ("/h/.gemini/antigravity/brain/c/.system_generated/logs/transcript.jsonl", false)] {
            #expect(GeminiChats.isChat(path) == yes, "\(path)")
        }
    }

    /// Logs, tool output, checkpoints and half-written copies sit beside the chats in the same folder.
    @Test func onlyTheChatsAreLookedAt() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "gemini-" + UUID().uuidString).appending(path: ".gemini/tmp"); defer { try? FileManager.default.removeItem(at: tmp.deletingLastPathComponent().deletingLastPathComponent()) }
        let wanted = ["orchard/chats/session-2026-05-01T09-00-c0ffee01.jsonl", "orchard/chats/session-2026-04-01T09-00-0ld0ld01.json", "orchard/chats/\(Self.session)/helper-7.jsonl",
                      "3f2a/chats/session-2026-03-01T09-00-aaaaaaaa.jsonl"]
        let passed = ["orchard/logs/session-\(Self.session).jsonl", "orchard/chats/session-2026-05-01T09-00-c0ffee01.jsonl.tmp-123", "orchard/chats/session-x.jsonl.unreadable-1",
                      "orchard/tool-outputs/session-1/out.json", "orchard/checkpoints/a.json", "orchard/logs.json", "bin/rg.jsonl", "orchard/chats/\(Self.session)/deeper/x.jsonl", "orchard/chats/other.jsonl"]
        for name in wanted + passed {
            let f = tmp.appending(path: name); try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("{}\n".utf8).write(to: f)
        }
        let root = UsageRoot(url: tmp, folder: "gemini:default"), look = ChatWalk.look(root)
        #expect(Set(look.chats.map { String(look.path($0).dropFirst(tmp.path.count + 1)) }) == Set(wanted))
        for name in wanted { #expect(UsageFiles.one(tmp.appending(path: name).path, [root]) != nil, "\(name)") }
        for name in passed { #expect(UsageFiles.one(tmp.appending(path: name).path, [root]) == nil, "\(name)") }
    }

    @Test func aProjectIsFoundByItsMarkerOrByTheHashOfItsPath() throws {
        let top = FileManager.default.temporaryDirectory.appending(path: "gemini-" + UUID().uuidString), tmp = top.appending(path: ".gemini/tmp"); defer { try? FileManager.default.removeItem(at: top) }
        let marked = tmp.appending(path: "orchard"), hashed = tmp.appending(path: GeminiProjects.hash("/work/Meadow")), named = tmp.appending(path: "brook"), unknown = tmp.appending(path: "nowhere")
        for f in [marked, hashed, named, unknown] { try FileManager.default.createDirectory(at: f.appending(path: "chats"), withIntermediateDirectories: true) }
        try Data("/work/Orchard\n".utf8).write(to: marked.appending(path: ".project_root"))
        try Data(#"{"projects":{"/work/Meadow":"meadow","/work/Brook":"brook","/work/Pond":"pond"}}"#.utf8).write(to: top.appending(path: ".gemini/projects.json"))
        let p = GeminiProjects()
        #expect(p.root(marked.appending(path: "chats/session-a.jsonl").path, hash: nil) == "/work/Orchard")
        #expect(p.root(hashed.appending(path: "chats/session-a.jsonl").path, hash: nil) == "/work/Meadow")
        #expect(p.root(named.appending(path: "chats/x/agent.jsonl").path, hash: nil) == "/work/Brook")
        #expect(p.root(unknown.appending(path: "chats/session-a.jsonl").path, hash: GeminiProjects.hash("/work/Pond")) == "/work/Pond")
        #expect(GeminiProjects().root(unknown.appending(path: "chats/session-a.jsonl").path, hash: GeminiProjects.hash("/work/Elsewhere")) == nil)
    }

    @Test func theFiguresAreTheOnesGoogleBills() {
        #expect(GeminiChats.tokens(input: 1000, cached: 400, output: 50, thoughts: 30, tool: 20) == UsageTokens(newInput: 620, cacheRead: 400, output: 80, thinking: 30))
        // A cache larger than the prompt makes no sense: no more than the prompt was read from it.
        #expect(GeminiChats.tokens(input: 10, cached: 50, output: 1, thoughts: 0, tool: 0) == UsageTokens(newInput: 0, cacheRead: 10, output: 1))
        #expect(UsageTold.amounts(.gemini) == [.newInput, .cacheRead, .output, .thinking])
    }

    private func feed(_ p: inout UsageParser, _ line: String) {
        var bytes = Array(line.utf8)
        bytes.withUnsafeMutableBufferPointer { b in if let base = b.baseAddress, let u = UsageBytes.scrub(base, b.count) { p.line(u) } }
    }
}
