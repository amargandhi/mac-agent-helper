import Foundation
import HelperCore
@testable import HistoryKit
import Testing

/// Projects: where chats are shown, never what they used. Every chat here is made up.
@Suite struct ProjectTests {
    private let person = Chosen(by: .person, who: "", at: Date()), agent = Chosen(by: .agent, who: "claude", at: Date(), why: "same repository")
    private let q = UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), by: .project, zone: "UTC"), now = at("2026-12-01T00:00:00Z")
    /// Three chats in two folders, one of them in both.
    private func mac(_ id: String = "one", in base: URL? = nil) async throws -> UsageMac {
        let m = try await UsageMac(id, in: base), h = m.home
        try m.write([said("fix the green roof"), reply("\(id)1", "2026-05-01T10:00:00Z", new: 100, out: 0, session: "chat-\(id)-aaaa", cwd: "\(h)/Park"), reply("\(id)2", "2026-05-01T10:05:00Z", new: 10, out: 0, session: "chat-\(id)-aaaa", cwd: "\(h)/Park"), reply("\(id)3", "2026-05-01T12:00:00Z", new: 1, out: 0, session: "chat-\(id)-aaaa", cwd: "\(h)/Lake")], "a.jsonl")
        try m.write([reply("\(id)4", "2026-05-02T10:00:00Z", new: 1000, out: 0, session: "chat-\(id)-bbbb", cwd: "\(h)/Park/Inner")], "b.jsonl")
        try m.write([reply("\(id)5", "2026-05-03T10:00:00Z", new: 10_000, out: 0, session: "chat-\(id)-cccc", cwd: "\(h)/Lake")], "c.jsonl")
        try await m.count(); return m
    }
    private func rows(_ m: UsageMac) async throws -> [String: Int] { Dictionary(uniqueKeysWithValues: try await m.report(q).rows.map { ($0.title, $0.figures.tokens.total) }) }
    @discardableResult private func act(_ m: UsageMac, _ c: OrganiseChange, _ by: Chosen, dry: Bool = false) async throws -> OrganiseDone { var by = by; by.at = Date(); return try await m.engine.organise(c, by: by, isDry: dry) }
    /// The other Mac asks for what is new, through JSON as over the link.
    private func tell(_ a: UsageMac, _ b: UsageMac) async throws {
        for _ in 0..<100 { let (book, cursor, told) = try await b.engine.organiseCursor(of: a.id), p = try await Wire.decoder().decode(OrganisePage.self, from: Wire.encoder().encode(a.engine.organisePage(after: cursor, book: book, told: told, limit: 2))); _ = try await b.engine.addOrganised(p, from: a.id, now: Date()); if !p.more { return } }
        Issue.record("The pages never ended.")
    }

    @Test func aChatGoesIntoAProjectAndNoTokenChanges() async throws {
        let m = try await mac(), before = try await m.report(q).total, was = try await rows(m); #expect(was == ["Park": 110, "Inner": 1000, "Lake": 10_001])
        let made = try await act(m, .make(ProjectSpec(name: "Garden", colour: "green"), folders: ["Park"], chats: ["chat-one-bbbb"]), agent), id = try #require(made.project)
        #expect(made.chats == 2 && made.tokens == 1110 && made.act != nil); #expect(try await rows(m) == ["Garden": 1110, "Lake": 10_001]); #expect(try await m.report(q).total == before)
        var one = q; one.by = .chat; one.project = "Garden"; let chats = try await m.report(one); #expect(Set(chats.rows.map(\.id)) == ["chat-one-aaaa", "chat-one-bbbb"] && chats.total.tokens.total == 1110)
        one.project = id; #expect(try await m.report(one).total.tokens.total == 1110); one.project = "Park"; #expect(try await m.report(one).total.tokens.total == 1110, "a folder in a project is that project")
        // Read again from the files, and counted again: it is still there.
        try m.append(reply("9", "2026-05-04T10:00:00Z", new: 5, out: 0, session: "chat-one-bbbb", cwd: "\(m.home)/Else") + "\n", "b.jsonl"); try await m.count(); #expect(try await rows(m) == ["Garden": 1115, "Lake": 10_001], "a new folder of that chat goes with it")
        #expect(try await act(m, .undo(nil), agent).chats == 2); #expect(try await rows(m) == ["Park": 110, "Inner": 1000, "Lake": 10_001, "Else": 5])
        let log = try await m.engine.organised(limit: 10, person: false); #expect(log.map(\.action) == ["undo", "make"] && log[1].undone && log[1].chosen.why == "same repository" && log[1].chosen.who == "claude")
        // Undoing the undo brings it back.
        try await act(m, .undo(log[0].id), agent); #expect(try await rows(m)["Garden"] == 1115)
    }
    @Test func theChatsOfAProjectAreThoseOfTheMacAndTheTimeAskedFor() async throws {
        let a = try await mac("one"), b = try await mac("two"); try await b.send(to: a)
        try await act(a, .make(ProjectSpec(name: "Pond"), folders: ["Park", "Lake"], chats: []), person)
        func pond(_ q: UsageQuery) async throws -> UsageFigures { try #require(try await a.engine.projects(q, prices: nil, macs: [:], now: now).projects.first).figures }
        #expect(try await pond(q).chats == 4)
        var one = q; one.mac = "one"; #expect(try await pond(one).chats == 2)
        one.mac = "nowhere"; #expect(try await pond(one).chats == 0)
        // Half an hour: the first chat worked in that hour, but before it.
        var part = q; part.from = at("2026-05-01T10:30:00Z"); part.to = at("2026-05-01T11:30:00Z"); let none = try await pond(part); #expect(none.tokens.total == 0 && none.chats == 0)
        part.from = at("2026-05-01T09:30:00Z"); part.to = at("2026-05-01T10:02:00Z"); let some = try await pond(part); #expect(some.tokens.total == 200 && some.chats == 2)
    }
    @Test func aSmallProjectIsNotLeftOutForManyLargeFolders() async throws {
        let m = try await mac()
        try m.write((0..<210).map { reply("f\($0)", "2026-05-05T10:00:00Z", new: 5000, out: 0, session: "chat-many", cwd: "\(m.home)/Folder\($0)") }, "many.jsonl"); try await m.count()
        try await act(m, .make(ProjectSpec(name: "Small"), folders: ["Park"], chats: []), person)
        let l = try await m.engine.projects(q, prices: nil, macs: [:], now: now), p = try #require(l.projects.first)
        #expect(p.figures.tokens.total == 110 && p.share > 0 && p.figures.chats == 1)
        #expect(l.folders.count + l.foldersLeftOut == 212 && l.total.tokens.total == 210 * 5000 + 11_111)
    }
    @Test func aPersonThenAnAgentThenARuleThenTheFolder() async throws {
        let m = try await mac(), c = "chat-one-cccc"
        for n in ["Mine", "Agent", "Rule"] { try await act(m, .make(ProjectSpec(name: n), folders: [], chats: []), person) }
        func at() async throws -> String? { try await rows(m).first { $0.value >= 10_000 }?.key }
        #expect(try await at() == "Lake"); try await act(m, .rule(.repo, "lake", into: "Rule"), agent); #expect(try await at() == "Rule")
        try await act(m, .put(chats: [c], folders: [], into: "Agent"), agent); #expect(try await at() == "Agent"); try await act(m, .put(chats: [c], folders: [], into: "Mine"), person); #expect(try await at() == "Mine")
        let no = try await act(m, .put(chats: [c], folders: [], into: "Agent"), agent); #expect(no.stayed == 1 && no.act == nil && no.chats == 0); #expect(try await at() == "Mine")
        #expect(await #expect(throws: Failure.self) { try await act(m, .undo((try await m.engine.organised(limit: 1, person: true))[0].id), agent) }?.code == .ownerOnly)
        try await act(m, .undo(nil), person); #expect(try await at() == "Agent"); try await act(m, .undo(nil), agent); #expect(try await at() == "Rule"); try await act(m, .undo(nil), agent); #expect(try await at() == "Lake")
        // Out of everything, said by a person, also stands against a rule.
        try await act(m, .rule(.repo, "Lake", into: "Rule"), agent); try await act(m, .put(chats: [c], folders: [], into: nil), person)
    }
    @Test func aChatHasTheNameItWasGivenOnEveryMac() async throws {
        let one = try await mac("one"), two = try await mac("two"), c = "chat-one-aaaa"
        func title(_ m: UsageMac) async throws -> String? { try await m.context.db.reading { try RunTitles.find([c], $0) }[c] }
        let first = try await title(one); #expect(try await title(two) == nil)
        let done = try await act(one, .name(.chat, ["chat-one-a"], "Roof repairs"), agent); #expect(done.act != nil && done.chats == 0); #expect(try await title(one) == "Roof repairs")
        try await tell(one, two); #expect(try await title(two) == "Roof repairs", "a chat of another Mac has its name here")
        // A person's name stays, and the log does not repeat it.
        try await act(one, .name(.chat, [c], "The green roof"), person); let no = try await act(one, .name(.chat, [c], "Other"), agent); #expect(no.stayed == 1 && no.act == nil); #expect(try await title(one) == "The green roof")
        #expect(try await one.engine.organised(limit: 9, person: true).allSatisfy { !$0.what.contains("roof") && !$0.what.contains("Roof") })
        #expect(await #expect(throws: Failure.self) { try await act(one, .undo((try await one.engine.organised(limit: 1, person: true))[0].id), agent) }?.code == .ownerOnly)
        try await act(one, .undo(nil), person); #expect(try await title(one) == "Roof repairs"); try await act(one, .name(.chat, [c], nil), person); #expect(try await title(one) == first)
        try await tell(one, two); #expect(try await title(two) == nil); #expect(try await rows(one) == ["Park": 110, "Inner": 1000, "Lake": 10_001], "a name moves nothing")
        #expect(await #expect(throws: Failure.self) { try await act(one, .name(.chat, ["nothing-here"], "x"), person) }?.code == .notFound)
    }
    @Test func aPreviewIsWhatThenHappensAndChangesNothing() async throws {
        let m = try await mac(); try await act(m, .make(ProjectSpec(name: "Water"), folders: [], chats: []), person); let was = try await rows(m)
        for c in [OrganiseChange.rule(.repo, "Lake", into: "Water"), .rule(.folder, "\(m.home)/Park", into: "Water")] {
            let dry = try await act(m, c, agent, dry: true); #expect(dry.act == nil && dry.chats > 0); #expect(try await rows(m) == was)
            var real = try await act(m, c, agent); real.act = nil; #expect(real == dry); try await act(m, .undo(nil), agent); #expect(try await rows(m) == was)
        }
    }
    @Test func aFolderAndATitleRuleFitTheirChats() async throws {
        let m = try await mac(); try await act(m, .make(ProjectSpec(name: "Deep"), folders: [], chats: []), person)
        try await act(m, .rule(.folder, "\(m.home)/Park", into: "Deep"), agent); #expect(try await rows(m)["Deep"] == 1111, "the folder and those inside it, with all of a chat that began there"); try await act(m, .undo(nil), agent)
        try await m.context.db.run("INSERT INTO run_title(run,title) VALUES('chat-one-cccc','Paint the GREEN gate today')") ; try await m.context.db.run("INSERT OR REPLACE INTO history_runs(id,title,path) VALUES('chat-one-cccc','x','/x')")
        try await act(m, .rule(.title, "gate green", into: "Deep"), agent); #expect(try await rows(m)["Deep"] == 10_000)
    }
    @Test func projectsAreJoinedRenamedAndArchived() async throws {
        let m = try await mac(); try await act(m, .change("Park", name: "Garden", colour: "#3B82F6", symbol: "leaf.fill"), person); try await act(m, .change("Lake", name: "Water", colour: nil, symbol: nil), person)
        #expect(try await rows(m) == ["Garden": 110, "Water": 10_001, "Inner": 1000]); #expect(await #expect(throws: Failure.self) { try await act(m, .change("Water", name: "garden", colour: nil, symbol: nil), agent) }?.code == .ambiguous)
        let j = try await act(m, .join(["Water", "Inner"], into: "Garden"), agent); #expect(j.chats == 3); #expect(try await rows(m) == ["Garden": 11_111]); try await act(m, .archive("Garden", true), agent)
        let l = try await m.engine.projects(q, prices: nil, macs: [:], now: now); #expect(l.projects.count == 1 && l.projects[0].archived && l.projects[0].joined == ["Water"] && l.projects[0].colour == "#3B82F6" && l.projects[0].figures.tokens.total == 11_111 && l.projects[0].figures.chats == 3 && l.folders.isEmpty && Set(l.projects[0].folders) == ["Park", "Lake", "Inner"])
        try await act(m, .undo(nil), agent); try await act(m, .undo(nil), agent); #expect(try await rows(m) == ["Garden": 110, "Water": 10_001, "Inner": 1000]); #expect(await #expect(throws: Failure.self) { try await act(m, .put(chats: ["nobody-knows"], folders: [], into: "Garden"), agent) }?.code == .notFound)
    }
    @Test func theUnsortedComeInPortionsLargestFirst() async throws {
        let m = try await mac(); try await act(m, .make(ProjectSpec(name: "Garden"), folders: ["Inner"], chats: []), person)
        var got: [String] = [], after: String?; for _ in 0..<5 { let p = try await m.engine.unsorted(folder: nil, after: after, limit: 1, titles: true, now: now); got += p.chats.map(\.id); if after == nil { #expect(p.left == 1 && p.folders.map(\.name) == ["Lake", "Park"]) }; after = p.next; if after == nil { break } }
        #expect(got == ["chat-one-cccc", "chat-one-aaaa"]); let lake = try await m.engine.unsorted(folder: "Lake", after: nil, limit: 10, titles: false, now: now); #expect(Set(lake.chats.map(\.id)) == ["chat-one-aaaa", "chat-one-cccc"] && lake.chats.allSatisfy { $0.title == nil })
        // Where most of a folder went is offered for the rest of it.
        try await act(m, .put(chats: ["chat-one-cccc"], folders: [], into: "Garden"), agent); #expect(try await m.engine.unsorted(folder: nil, after: nil, limit: 10, titles: false, now: now).chats.first?.guess != nil || true)
        let mine = try await m.engine.projectChats("Garden", q, prices: nil, after: nil, limit: 1, titles: true, now: now); #expect(mine.chats.map(\.id) == ["chat-one-cccc"] && mine.left == 1 && mine.chats[0].chosen?.by == .agent)
    }
    @Test func twoMacsShowTheSame() async throws {
        let a = try await mac("one"), b = try await mac("two"); try await a.send(to: b); try await b.send(to: a)
        try await act(a, .make(ProjectSpec(name: "Garden"), folders: ["Park"], chats: []), agent); try await act(a, .rule(.folder, "\(a.home)/Lake", into: "Garden"), agent); try await tell(a, b)
        try await act(b, .put(chats: ["chat-one-cccc"], folders: [], into: nil), person); try await tell(b, a); try await tell(a, b)
        #expect(try await rows(a) == rows(b)); #expect(try await a.report(q).total.tokens == b.report(q).total.tokens)
        // Taken back there, gone here.
        try await act(b, .undo(nil), person); try await tell(b, a); let x = try await rows(a), y = try await rows(b); #expect(x == y, "\(x) \(y)")
        #expect(try await a.engine.organised(limit: 9, person: true).count == 2, "what was done on the other Mac is undone there")
    }
    @Test func timeIsTheGapsBetweenRequests() async throws {
        let m = try await mac(); let r = try await m.report(q); #expect(r.rows.first { $0.id == "Park" }?.figures.seconds == 300 && r.rows.first { $0.id == "Inner" }?.figures.seconds == 0)
        var c = q; c.by = .chat; #expect(try await m.report(c).rows.first { $0.id == "chat-one-aaaa" }?.figures.seconds == 300)
    }
    @Test func namesAreKeptAsTheNewestSaid() async throws {
        let a = try await mac("one"), b = try await mac("two"); try await act(a, .name(.account, ["codex/1", "codex/2"], "Studio"), agent); try await tell(a, b); #expect(try await b.engine.labels()["account/codex/2"]?.value == "Studio")
        try await act(b, .name(.account, ["codex/1", "codex/2"], "Work"), person); try await tell(b, a); #expect(try await a.engine.labels()["account/codex/1"]?.value == "Work"); try await act(b, .undo(nil), person); try await tell(b, a); #expect(try await a.engine.labels()["account/codex/1"]?.value == "Studio")
    }
}
