import Foundation
import HelperCore
import Testing
@testable import HistoryKit

struct PastSearchTests {
    static func chat(_ id: String, _ project: String, _ texts: [String]) -> String {
        texts.enumerated().map { i, t in #"{"type":"user","uuid":"\#(id)-\#(i)","sessionId":"\#(id)","turnOrigin":"human","cwd":"/repo/\#(project)","timestamp":"2025-01-01T00:0\#(i):00Z","message":{"role":"user","content":"\#(t)"}}"# + "\n" }.joined()
    }
    @Test func searchUsesTheProjectThatCountsTheChat() async throws {
        let m = try await UsageMac(), id = "chat-one-aaaa"
        try m.write([Self.chat(id, "Park", ["Check signing over ssh"]), reply("1", "2026-05-01T10:00:00Z", session: id, cwd: "/repo/Park")])
        try await m.count(); _ = await m.engine.index(deadline: 60)
        let made = try await m.engine.organise(.make(ProjectSpec(name: "Garden"), folders: [], chats: [id]), by: Chosen(by: .person, who: "", at: Date()), isDry: false)
        for project in ["garden", try #require(made.project)] {
            let hits = try await m.engine.past("signing", project: project, skip: nil, limit: 1)
            #expect(hits.first?.run == id && hits.first?.project == "Garden")
        }
        #expect(try await m.engine.past("signing", project: "Park", skip: nil, limit: 1).isEmpty)
    }
    @Test func aProjectMatchBeyondTheFirstPageIsStillFound() async throws {
        let f = try Fixture()
        let other = (0..<301).map { i in
            Self.chat("other", "Lake", ["zebra"]).replacingOccurrences(of: "other-0", with: "other-\(i)")
        }.joined()
        try f.write(other, to: f.directory.appending(path: "other.jsonl"))
        try f.write(Self.chat("wanted", "Park", ["Draw a map showing the zebra crossing near the gate"]), to: f.directory.appending(path: "wanted.jsonl"))
        _ = await f.index()
        let hits = try await f.engine.past("zebra", project: "Park", skip: nil, limit: 1)
        #expect(hits.map(\.run) == ["wanted"])
    }
    @Test func closestFirstWithoutTheChatThatAsks() async throws {
        let f = try Fixture()
        for (id, p, t) in [("exact", "Park", ["The signed build failed when I used ssh"]), ("part", "Park", ["Signing is broken on this Mac, it fails"]), ("one", "Lake", ["Use ssh to look at the other Mac"]), ("asker", "Park", ["Signing fails over ssh, have we done this before?"]), ("none", "Lake", ["Draw a map"])] {
            try f.write(Self.chat(id, p, t), to: f.directory.appending(path: "\(id).jsonl"))
        }
        #expect(await f.index() == 5)
        let a = try await f.engine.past("signing fails over ssh", project: nil, skip: "asker", limit: 3)
        #expect(a.map(\.run) == ["exact", "part"] && a.map(\.matched) == [3, 2] && a.first?.asked == 3 && a.first?.project == "Park", "\(a)")
        #expect(try await f.engine.past("signing fails over ssh", project: "lake", skip: nil, limit: 3).isEmpty)
        #expect(try await f.engine.past("map", project: "lake", skip: nil, limit: 3).map(\.run) == ["none"])
        #expect(try await f.engine.past("\" OR * NEAR(", project: nil, skip: nil, limit: 3).isEmpty)
        #expect(try await f.engine.past("zebra", project: nil, skip: nil, limit: 3).isEmpty)
    }
    /// `MacAgentHelper report` says how the work went, for the next agent. It is found by its own words, and it is what is quoted.
    @Test func whatAnAgentReportedIsFoundAndQuoted() async throws {
        let f = try Fixture()
        for (id, t) in [("told", "The harbour app is refused by the notary"), ("other", "Draw a map of the harbour")] { try f.write(Self.chat(id, "Park", [t]), to: f.directory.appending(path: "\(id).jsonl")) }
        #expect(await f.index() == 2); try await f.engine.claim(run: "told", outcome: "done", text: "Signed the nested helper before the app"); try await f.engine.claim(run: "nowhere", outcome: "done", text: "Signed something else")
        let a = try await f.engine.past("nested helper signing", project: nil, skip: nil, limit: 3); #expect(a.map(\.run) == ["told"] && a.first?.matched == 3 && a.first?.claim == "done", "\(a)")
        #expect(try await f.engine.past("harbour notary", project: nil, skip: nil, limit: 3).first?.snippet == "Signed the nested helper before the app")
        #expect(try await f.engine.past("nested helper", project: "Lake", skip: nil, limit: 3).isEmpty); #expect(try await f.engine.past("nested helper", project: nil, skip: "told", limit: 3).isEmpty)
    }
    /// A title is mostly the first question. Saying it twice tells nothing, so the last answer of the chat is quoted.
    @Test func theLastAnswerIsQuotedInPlaceOfTheTitleAgain() async throws {
        let f = try Fixture(), id = "asked"
        func answer(_ n: Int, _ t: String) -> String { #"{"type":"assistant","uuid":"\#(id)-a\#(n)","sessionId":"\#(id)","cwd":"/repo/Park","timestamp":"2025-01-01T00:1\#(n):00Z","message":{"id":"m\#(n)","role":"assistant","model":"amber","content":[{"type":"text","text":"\#(t)"}]}}"# + "\n" }
        try f.write(Self.chat(id, "Park", ["Signing fails over ssh on the build Mac"]) + answer(1, "I will look at the log first") + answer(2, "The keychain was locked, so I unlocked it in the same session"), to: f.directory.appending(path: "\(id).jsonl")); #expect(await f.index() == 1)
        let a = try await f.engine.past("signing over ssh", project: nil, skip: nil, limit: 3); #expect(a.first?.snippet == "The keychain was locked, so I unlocked it in the same session", "\(a)")
        #expect(try await f.engine.past("look at the log", project: nil, skip: nil, limit: 3).first?.snippet == "I will look at the log first")
    }
    /// Without a title of its own a chat is called by its first request, as in `runs`, and the words that were found are still quoted.
    @Test func aChatWithoutATitleKeepsTheWordsThatWereFound() async throws {
        let f = try Fixture(), id = "untitled"
        func answer(_ n: Int, _ t: String) -> String { #"{"type":"assistant","uuid":"\#(id)-a\#(n)","sessionId":"\#(id)","cwd":"/repo/Park","timestamp":"2025-01-01T00:1\#(n):00Z","message":{"id":"m\#(n)","role":"assistant","model":"amber","content":[{"type":"text","text":"\#(t)"}]}}"# + "\n" }
        let first = "The watering schedule skips every Sunday", fix = "The week began on day one, so the tap stayed shut. It begins on day zero now."
        try f.write(Self.chat(id, "Park", [first]) + answer(1, fix) + answer(2, "Nothing is left."), to: f.directory.appending(path: "\(id).jsonl")); #expect(await f.index() == 1)
        try await f.context.db.run("UPDATE history_runs SET title=NULL")
        let found = try #require(try await f.engine.past("tap stayed shut", project: nil, skip: nil, limit: 3).first); #expect(found.title.hasPrefix("The watering schedule") && found.snippet.contains("tap stayed shut"), "\(found)")
        let asked = try #require(try await f.engine.past("watering schedule Sunday", project: nil, skip: nil, limit: 3).first); #expect(asked.snippet == fix, "not the title again, and not a last word that says nothing: \(asked)")
        try await f.context.db.run("UPDATE history_runs SET title=''"); #expect(try await f.engine.past("tap stayed shut", project: nil, skip: nil, limit: 3).first?.snippet.contains("tap stayed shut") == true)
    }
    /// A first look at years of chats takes hours. Until it is done, "not found" is not the same as "never done".
    @Test func saysWhetherEveryChatWasReadOnce() async throws {
        let f = try Fixture(); #expect(try await f.engine.pastRead() == false)
        try f.write(Self.chat("a", "Park", ["Draw a map"]), to: f.directory.appending(path: "a.jsonl")); #expect(await f.index() == 1); _ = await f.index()
        #expect(try await f.engine.pastRead())
        try f.write(Self.chat("b", "Park", ["Draw a lake"]), to: f.directory.appending(path: "b.jsonl")); #expect(try await f.engine.pastRead(), "one new chat does not make the rest unread")
        try await f.context.db.set("history_version", "1"); try await HistoryStore.prepare(f.context.db); #expect(try await f.engine.pastRead() == false, "every chat is read again")
    }
    /// An ID of a chat whose original has gone opens nothing. Its saved copy can still be read.
    @Test func aChatThatHasGoneSaysSoAndWhereItsCopyIs() async throws {
        let f = try Fixture(); for id in ["here", "kept", "lost"] { try f.write(Self.chat(id, "Park", ["Draw the zebra crossing"]), to: f.directory.appending(path: "\(id).jsonl")) }; _ = await f.index(); try await HistoryTables.prepare(f.context.db)
        for (v, checked) in [("v_1", "1"), ("v_2", "2"), ("v_3", "NULL")] { try await f.context.db.run("INSERT INTO copies_version(id,place,mac,provider,kind,key,chat,title,copied,checked,waiting,bytes,record) VALUES(?,'ssd',?,'claude','chats','k','kept','',\(v.last!),\(checked),0,9,'')", [.text(v), .text(await f.context.config.value.macID + (v == "v_2" ? "-1a2b3c" : ""))]) }
        for id in ["kept", "lost"] { try FileManager.default.removeItem(at: f.directory.appending(path: "\(id).jsonl")) }
        let a = Dictionary(uniqueKeysWithValues: try await f.engine.past("zebra crossing", project: nil, skip: nil, limit: 9).map { ($0.run, $0) })
        #expect(a["here"]?.gone == nil && a["here"]?.saved == nil); #expect(a["kept"]?.gone == true && a["kept"]?.saved == "v_2" && a["kept"]?.savedIn == "ssd", "the newest that was checked"); #expect(a["lost"]?.gone == true && a["lost"]?.saved == nil)
        try await f.context.db.run("UPDATE copies_version SET record=json_object('sequence',CASE id WHEN 'v_1' THEN 2 WHEN 'v_2' THEN 1 ELSE 3 END)")
        let again = try await f.engine.past("zebra crossing", project: nil, skip: nil, limit: 9)
        #expect(again.first { $0.run == "kept" }?.saved == "v_1", "the clock went back before the last checked save")
    }
    /// A drive that is away takes its chats with it. They are not gone, and neither is one that was only moved.
    @Test func aChatOnADriveThatIsAwayIsNotSaidToBeGone() async throws {
        let f = try Fixture(), link = f.directory.appending(path: "link"), drive = f.directory.appending(path: "drive"); try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: drive)
        try f.write("{}", to: drive.appending(path: "a.jsonl")); func gone(_ p: String) -> Bool { HistoryEngine.isGone(p) }; #expect(!gone(link.path + "/a.jsonl") && gone(link.path + "/b.jsonl") && gone(link.path + "/x/y/b.jsonl"))
        try FileManager.default.moveItem(at: drive, to: f.directory.appending(path: "away")); #expect(!gone(link.path + "/a.jsonl") && !gone(link.path + "/x/y/b.jsonl") && !gone("/Volumes/made-up \(UUID())/x/a.jsonl"))
        let m = try await UsageMac(); try m.write([said("Fix the zebra crossing", "2026-05-01T10:01:00.000Z")], "2026/a.jsonl"); while await m.engine.index(deadline: 60) > 0 {}
        try FileManager.default.moveItem(at: m.chats.appending(path: "2026/a.jsonl"), to: m.chats.appending(path: "a.jsonl")); try await m.count(); let c = try await m.engine.past("zebra crossing", project: nil, skip: nil, limit: 3); #expect(c.map(\.run) == ["s1"] && c.first?.gone == nil)
        try FileManager.default.removeItem(at: m.chats.appending(path: "a.jsonl")); #expect(try await m.engine.past("zebra crossing", project: nil, skip: nil, limit: 3).first?.gone == true)
    }
    @Test func wordsAreCutToTheirStem() { #expect(HistoryEngine.stems("How do we fix the signing of builds, before it fails?") == ["fix", "sign", "build", "fail"]); #expect(HistoryEngine.stems("what is this") == ["what", "is", "this"]) }
}
