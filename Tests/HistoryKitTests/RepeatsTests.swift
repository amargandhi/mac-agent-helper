import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// What a person keeps saying. Every chat and every sentence here is made up.
@Suite struct RepeatsTests {
    private static let utc = TimeZone(identifier: "UTC")!, day = 86400.0, start = 1_735_689_600.0      // 2025-01-01 00:00 UTC
    /// Each message in a chat of its own, a day apart unless `apart` says how many seconds.
    private func groups(_ said: [String], apart: Double = day, zone: TimeZone = utc) throws -> [Repeats.Group] {
        var r = Repeats(); for (i, s) in said.enumerated() { r.add(s, run: "c\(i)", at: Self.start + 3600 + Double(i) * apart) }; return try r.groups(zone)
    }
    private func chats(_ g: Repeats.Group?) -> Int { Set(g?.said.map(\.run) ?? []).count }

    @Test func threeChatsOnTwoDaysAndNotLess() throws {
        let s = "Run the whole orchard check again."
        #expect(try groups([s, s]).isEmpty); #expect(try groups([s, s, s], apart: 1200).isEmpty)                      // two chats, or one day
        let g = try groups([s, s, s]); #expect(g.count == 1 && chats(g.first) == 3 && g.first?.words == s)
        // Which day it was goes by the clock of whoever asks: an hour before midnight and after it.
        var late = Repeats(); for (i, h) in [22.0, 22.5, 23.5].enumerated() { late.add(s, run: "c\(i)", at: Self.start + h * 3600) }
        #expect(try late.groups(Self.utc).isEmpty && late.groups(TimeZone(secondsFromGMT: 3600)!).count == 1)
        // The same chat over and over is one chat.
        var one = Repeats(); for i in 0..<5 { one.add(s, run: "same", at: Self.start + Double(i) * Self.day) }; #expect(try one.groups(Self.utc).isEmpty)
    }
    @Test func nearlyTheSameIsOneAndTheNewestWordsStand() throws {
        let g = try groups(["Keep every picture small and plain.", "keep EVERY picture plain and small", "Please keep every picture small and plain!"])
        #expect(g.count == 1 && chats(g.first) == 3 && g.first?.words == "Please keep every picture small and plain!", "\(g)")
        #expect(try groups(["Paint the garden gate green today", "Paint the kitchen door white today", "Paint the attic window blue today"]).isEmpty)
    }
    @Test func aNoIsNeverJoinedWithAYes() throws {
        #expect(try groups(["Push the garden branch to main", "Never push the garden branch to main", "Don't push the garden branch to main"]).isEmpty)
        let g = try groups(["Never push the garden branch to main", "Do not push the garden branch to main", "Don’t push the garden branch to main"]); #expect(g.count == 1 && chats(g.first) == 3, "\(g)")
    }
    @Test func oneMessageToManyChatsWithinTenMinutesIsOnce() throws {
        let s = "Count the apples in every basket."
        var r = Repeats(); for i in 0..<9 { r.add(s, run: "a\(i)", at: Self.start + Double(i) * 60) }; r.add(s, run: "b", at: Self.start + Self.day); #expect(try r.groups(Self.utc).isEmpty)
        r.add(s, run: "c", at: Self.start + 2 * Self.day); let g = try r.groups(Self.utc); #expect(g.count == 1 && chats(g.first) == 3 && g.first?.said.count == 3, "\(g)")
        #expect(r.prompts == 11)
        // Read from the newest back, as the index is.
        var back = Repeats(); for i in (0..<9).reversed() { back.add(s, run: "a\(i)", at: Self.start + Double(i) * 60) }; #expect(try back.groups(Self.utc).isEmpty && back.runs.count == 9)
    }
    @Test func onlyWhatSomebodyTyped() {
        func cut(_ s: String) -> [String] { Repeats.sentences(s) }
        #expect(cut("Water the plants. Then close the gate!\n\n- Sweep the path\n2. Lock the shed") == ["Water the plants.", "Then close the gate!", "Sweep the path", "Lock the shed"])
        #expect(cut("Look at this:\n```\nlet garden = plants.map { $0.name }\n```\nand tidy it") == ["Look at this:", "and tidy it"])
        for s in ["> I have watered all of the plants", "$ git status and more words", "/review the garden plan", "git push --force origin garden", "make garden && make water", "garden.swift:3:1: error: no such plant here", "“I have watered all of the plants”", "<note>water the plants now</note>", "| plant | water | sun |", "[Image #1]", "    return garden.water(plants)", "See https://example.com/garden for more"] { #expect(cut(s).isEmpty, "\(s)") }
        #expect(cut((0..<20).map { "Pasted line number \($0) of a list" }.joined(separator: "\n")).isEmpty)
        #expect(cut("Please look back at past work with me, using \(LookPack.mark).\nKeep every picture small and plain.").isEmpty)
    }
    @Test func whatCouldBeASecretIsNeverCounted() throws {
        for s in ["Use the password: heron-made-up for the garden", "The token is made-up-heron for the garden door", "Send the garden plan to sam@example.com today", "Take the key sk-madeupmadeupmadeup1 for the garden door"] { #expect(Repeats.sentences(s).isEmpty && (try? groups([s, s, s]).isEmpty) == true, "\(s)") }
    }
    @Test func threeWordsThatCountAndNotMoreThanForty() {
        #expect(Repeats.telling("do it for me then") == nil && Repeats.telling("Yes, carry on") == nil && Repeats.telling("water the plants") == nil); #expect(Repeats.telling("water the plants again")?.stems == ["again", "plant", "water"])
        #expect(Repeats.telling((0..<50).map { "garden\($0)" }.joined(separator: " ")) == nil)
    }
    @Test(arguments: [["请用中文回答我的问题。", "请用中文回答我的问题", "请用中文回答我的问题！"], ["不要修改花园的测试文件。", "不要修改花园的测试文件", "不要修改花园的测试文件！"], ["テストを実行してから庭の計画を保存してください。", "テストを実行してから庭の計画を保存してください", "テストを実行してから庭の計画を保存してください！"], ["항상 정원 계획을 먼저 저장하세요.", "항상 정원 계획을 먼저 저장하세요", "항상 정원 계획을 먼저 저장하세요!"]])
    func otherLanguages(_ said: [String]) throws { let g = try groups(said); #expect(g.count == 1 && chats(g.first) == 3, "\(said[0]): \(g)") }
    @Test func signsWithoutGapsAreCutWhereASentenceEnds() { #expect(Repeats.sentences("先浇花。然后关门！好吗？") == ["先浇花。", "然后关门！", "好吗？"]) }
    @Test func manyThousandsAreFast() throws {
        var r = Repeats(); let t = ProcessInfo.processInfo.systemUptime
        for i in 0..<6000 { r.add("Look at garden\(i) beside river\(i % 977) and draw the plan of stone\(i % 13) for me", run: "c\(i)", at: Self.start + Double(i) * 1200) }
        for i in 0..<5 { r.add("Always water the tall plants first", run: "w\(i)", at: Self.start + Double(i) * Self.day) }
        let g = try r.groups(Self.utc); #expect(g.contains { $0.words == "Always water the tall plants first" }); #expect(ProcessInfo.processInfo.systemUptime - t < 20)
        #expect(try r.groups(Self.utc, until: 0).isEmpty)      // no time left: nothing, and never a guess
        #expect(try r.grouped(Self.utc, until: 0).missed != nil && r.grouped(Self.utc).missed == nil)      // and it is said
    }

    // MARK: From the index
    private func put(_ f: Fixture, _ rows: [(run: String, kind: String, author: String, at: Double, body: String?)]) async throws {
        try await f.engine.prepare()
        try await f.context.db.transaction { d in
            for (i, r) in rows.enumerated() {
                try d.run("INSERT OR IGNORE INTO history_runs(id,path,tool,project) VALUES(?,?,'claude',?)", [.text(r.run), .text("/made-up/\(r.run)"), .text(r.run.hasPrefix("x") ? "Pond" : "Garden")])
                try d.run("INSERT INTO history_messages(seq,run,mid,kind,author,at) VALUES(?,?,?,?,?,?)", [.int(Int64(i + 1)), .text(r.run), .text("m\(i)"), .text(r.kind), .text(r.author), .real(r.at)])
                if let b = r.body { try d.run("INSERT INTO history_fts(rowid,body) VALUES(?,?)", [.int(Int64(i + 1)), .text(b)]) }
            }
        }
    }
    private func ask(_ f: Fixture, project: String? = nil, from: Double = start, days: Double = 30) async throws -> RepeatsFound { try await f.engine.repeats(from: .init(timeIntervalSince1970: from), to: .init(timeIntervalSince1970: from + days * Self.day), zone: Self.utc, project: project, seconds: 60) }

    @Test func onlyThePersonsOwnPromptsAreRead() async throws {
        let f = try Fixture(), s = "Always water the tall plants first."
        var rows: [(run: String, kind: String, author: String, at: Double, body: String?)] = (0..<4).map { ("c\($0)", "prompt", "owner", Self.start + Double($0) * Self.day + 60, s) }
        for i in 0..<6 { let at = Self.start + Double(i) * Self.day; rows += [("g\(i)", "prompt", "agent", at, "Count every stone in the river."), ("u\(i)", "prompt", "unknown", at, "Draw every bird in the forest."), ("c\(i)", "answer", "agent", at + 120, "All of the garden is green now.")] }
        rows.append(("c9", "prompt", "owner", Self.start + 5 * Self.day, nil)); rows.append(("old", "prompt", "owner", Self.start - 9, s))
        try await put(f, rows); let r = try await ask(f), one = try #require(r.repeats.first)
        #expect(r.repeats.count == 1 && one.words == s && one.chats == 4 && one.times == 4 && one.days == 4 && r.readFrom == nil, "\(r)"); #expect(r.prompts == 4 && r.chats == 4)       // the one whose words are not kept was not looked through
        #expect(one.at == one.at.sorted() && one.first == one.at.first && one.last == one.at.last && one.projects == ["Garden"])
        let mac = await f.context.config.value.macID; #expect(one.runs == ["c3", "c2", "c1", "c0"].map { "\(mac)/\($0)" })
    }
    @Test func anAgentsWordsHandedBackAreNotThePersons() async throws {
        let f = try Fixture(), s = "The tall plants need water every morning."
        var rows: [(run: String, kind: String, author: String, at: Double, body: String?)] = []; for i in 0..<4 { let at = Self.start + Double(i) * Self.day; rows += [("c\(i)", "answer", "agent", at, "I looked. \(s) Shall I?"), ("c\(i)", "prompt", "owner", at + 60, s)] }
        try await put(f, rows); let r = try await ask(f); #expect(r.repeats.isEmpty && r.prompts == 4, "\(r)")
    }
    @Test func oneProjectAndMoreThanOnePage() async throws {
        let f = try Fixture(); var rows: [(run: String, kind: String, author: String, at: Double, body: String?)] = []
        for i in 0..<450 { rows.append(("c\(i)", "prompt", "owner", Self.start + Double(i / 2) * 3600, "Plant tree\(i) beside wall\(i) near house\(i)")) }       // two at the same moment, over the edge of a page
        for i in 0..<3 { rows.append(("x\(i)", "prompt", "owner", Self.start + Double(i) * Self.day, "Feed all the pond fish slowly")); rows.append(("y\(i)", "prompt", "owner", Self.start + Double(i) * Self.day + 5000, "Always water the tall plants first")) }
        try await put(f, rows); let all = try await ask(f); #expect(all.prompts == 456 && Set(all.repeats.map(\.words)) == ["Feed all the pond fish slowly", "Always water the tall plants first"], "\(all)")
        let pond = try await ask(f, project: "Pond"); #expect(pond.prompts == 3 && pond.repeats.map(\.words) == ["Feed all the pond fish slowly"])
        // Out of time after the first page: what was read is said, and from when.
        let short = try await f.engine.repeats(from: .init(timeIntervalSince1970: Self.start), to: .init(timeIntervalSince1970: Self.start + 30 * Self.day), zone: Self.utc, project: nil, seconds: 0); #expect(short.prompts == 200 && short.readFrom != nil)
    }
}
