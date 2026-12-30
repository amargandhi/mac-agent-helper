import Foundation
import HelperCore
@testable import HistoryKit
import Testing

private actor CardGit: CheckoutLooking {
    var calls = [[String]]()
    func look(checkout folder: String, since: String?) async -> CheckoutLook? { Issue.record("A card must not start a checkout check."); return nil }
    func files(of commits: [String], in folder: String) async -> [JobCard.Commit] {
        calls.append(commits)
        return [.init(sha: String(repeating: "a", count: 40), files: 4, added: 8, removed: 2, paths: ["orchard"])]
    }
}

@Suite struct JobCardReadsTests {
    private func home() async throws -> Fixture {
        let f = try Fixture()
        try await f.context.config.update { $0.macID = "here" }
        try await f.engine.prepare()
        let db = f.context.db
        try await db.run("INSERT OR IGNORE INTO usage_name(text) VALUES('here'),('r'),('there')")
        try await db.run("INSERT INTO history_runs(id,path) VALUES('r',?)", [.text(f.file.path)])
        return f
    }
    private let ids = "(SELECT id FROM usage_name WHERE text='r'),(SELECT id FROM usage_name WHERE text='here'),0"

    @Test func everythingInOneChat() async throws {
        let f = try await home(), db = f.context.db, git = CardGit()
        try FileManager.default.createDirectory(at: f.directory.appending(path: ".git"), withIntermediateDirectories: true)
        try await db.run("INSERT INTO usage_file SELECT path,1,1,json_object('state',json_object('cwd',?)) FROM history_runs", [.text(f.directory.path)])
        try await db.run("INSERT INTO history_messages(run,mid,kind,at) VALUES('r','a','prompt',1),('r','b','answer',2)")
        try await db.run("INSERT INTO history_fts(rowid,body) SELECT seq,iif(kind='prompt','Find it','Found it') FROM history_messages")
        try await db.run("INSERT INTO job_start VALUES(\(ids),1,?,'topic',0,3,9,NULL,1,4,8,2)", [.blob(Data(repeating: 0xab, count: 20))])
        try await db.run("INSERT INTO job_commit VALUES(\(ids),'bbbbbbb',5,NULL,NULL,NULL),(\(ids),'aaaaaaa',4,3,NULL,NULL)")
        try await db.run("INSERT INTO job_test VALUES(\(ids),1,1,1,8,8,0,NULL,5),(\(ids),2,3,0,NULL,NULL,NULL,NULL,NULL)")
        try await db.run("INSERT INTO job_rules VALUES(1,x'01ab',5,'Maps',80)")
        try await db.run("INSERT INTO job_rule_use VALUES(\(ids),1,3)")
        let card = try #require(try await f.engine.jobCard("r", git: git))
        #expect(card.id == "here/r" && card.words == RunWords(first: "Find it", last: "Found it"))
        #expect(card.start?.head == String(repeating: "ab", count: 20) && card.start?.branch == "topic" && card.start?.told == true)
        #expect(card.changes?.head == card.start?.head && card.changes?.files == 4 && card.changes?.added == 8 && card.changes?.removed == 2)
        #expect(card.gaps.isEmpty && card.commits.map(\.sha) == ["aaaaaaa", "bbbbbbb"])
        #expect(await git.calls == [["aaaaaaa", "bbbbbbb"]])
        #expect(card.commits.first?.files == 3 && card.commits.first?.added == 8 && card.commits.first?.paths == ["orchard"])
        #expect(card.commits.last?.paths == nil && card.commits.last?.files == nil)
        #expect(card.testsInAll == 2 && card.testsPassed == 1 && card.testsFailed == 0)
        #expect(card.tests.first?.family == .swiftTesting && card.tests.last?.result == .unknown && card.tests.last?.ran == nil)
        #expect(card.rules == [.init(mark: "01ab", kind: .skill, name: "Maps", bytes: 80, at: Date(timeIntervalSince1970: 3))])
        #expect(try await f.engine.jobCard("r")?.commits.first?.paths == nil)
    }

    @Test func olderIsDifferentFromMissing() async throws {
        let f = try await home(), db = f.context.db
        try await db.run("INSERT INTO job_test SELECT r.id,m.id,0,1,1,1,1,1,0,0,2 FROM usage_name r,usage_name m WHERE r.text='r' AND m.text='there'")
        let c = try #require(try await f.engine.jobCard("r"))
        #expect(c.gaps == [.older] && c.start == nil && c.changes == nil && c.tests.isEmpty && c.testsInAll == 0)
        #expect(try await f.engine.jobCard("missing") == nil)
    }

    @Test func gapsSayWhyChangesCannotBeAttributed() async throws {
        let f = try await home(), db = f.context.db
        try await db.run("DELETE FROM history_runs")
        try await db.run("INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,stop) VALUES(\(ids),1,0,0,0,1,2,'finished')")
        // Leave figures behind even when a later observation called them into doubt.
        typealias Case = (flags: JobFlags, at: Double, dirty: Int64?, end: Bool, files: Bool, gaps: [JobCard.Gap])
        let cases: [Case] = [
            ([], 1, nil, true, true, [.start]),
            (.told, 1, nil, false, true, [.start, .end]),
            (.broken, 1, nil, true, true, [.start]),
            (.parent, 1e11, nil, false, true, [.older, .parentCheckout]),
            (.parent, 1, nil, false, true, [.start, .parentCheckout]),
            ([.parent, .looked, .broken], 1, 0, true, true, [.parentCheckout]),
            ([.looked, .shared], 1, 0, true, true, [.shared]),
            ([.looked, .shared, .broken], 1, 0, true, true, [.shared]),
            ([.looked, .broken], 1, 0, true, true, [.unwatched]),
            (.looked, 1, 2, true, true, [.dirtyStart]),
            (.looked, 1, 0, false, true, [.end]),
            (.noFolder, 1, nil, false, false, [.start, .noFolder]),
            (.looked, 1, 0, true, false, [.compare]),
            ([.looked, .failed], 1, 0, true, false, [.compare]),
            ([.looked, .failed], 1, 0, true, true, [.compare]),
            ([.looked, .followed], 1, 0, true, true, [.followed]),
            ([.looked, .followed], 1, 0, false, true, [.followed]),
            ([.looked, .lostCommit, .lostTest], 1, 0, false, false, [.end, .commits, .tests]),
            ([], 1e11 + 1, nil, true, true, [.older]),
            (.looked, 1e11, 0, true, true, [.older]),
            ([.looked, .told], 1, nil, true, true, []),
        ]
        // More work after the end leaves the first comparison valid only up to that observation.
        try await db.run("INSERT INTO job_start VALUES(\(ids),1,zeroblob(20),NULL,0,?,1.5,NULL,0,8,9,10)", [.int(JobFlags.looked.rawValue)])
        let resumed = try #require(try await f.engine.jobCard("r"))
        #expect(resumed.gaps == [.wentOn])
        #expect(resumed.changes?.files == 8 && resumed.changes?.added == 9 && resumed.changes?.removed == 10)
        #expect(Set(cases.flatMap { $0.gaps } + resumed.gaps) == Set(JobCard.Gap.allCases))
        for c in cases {
            let counts = c.files ? "8,9,10" : "NULL,NULL,NULL"
            try await db.run("INSERT OR REPLACE INTO job_start VALUES(\(ids),?,zeroblob(20),NULL,?,?,?,NULL,0,\(counts))",
                             [.real(c.at), c.dirty.map { .int($0) } ?? .null, .int(c.flags.rawValue), c.end ? .real(10) : .null])
            let card = try #require(try await f.engine.jobCard("r"))
            #expect(card.gaps == c.gaps, "\(c)")
            #expect((card.start == nil) == (c.at >= 1e11))
            #expect((card.changes != nil) == c.end)
            #expect(card.changes?.files == nil && card.changes?.added == nil && card.changes?.removed == nil, "\(c)")
        }
    }

    @Test func aCommitOrTestWithoutAStartStillHasAHistory() async throws {
        let f = try await home(), db = f.context.db
        try await db.run("INSERT INTO job_commit VALUES(\(ids),'aaaaaaa',2,NULL,NULL,NULL)")
        let commit = try #require(try await f.engine.jobCard("r"))
        #expect(commit.gaps == [.older, .end] && commit.commits.count == 1)
        try await db.run("DELETE FROM job_commit")
        try await db.run("INSERT INTO job_test VALUES(\(ids),0,3,0,NULL,NULL,NULL,NULL,2)")
        let test = try #require(try await f.engine.jobCard("r"))
        #expect(test.gaps == [.older, .end] && test.testsInAll == 1)
    }

    @Test func theFirstRequestIsTheMaskedOneInTheIndex() async throws {
        let f = try Fixture(), key = "sk-ant-madeup0123456789"
        try f.write(prompt.replacingOccurrences(of: "orchard", with: "orchard " + key) + assistant(5))
        #expect(await f.index() == 1)
        let run = try #require(try await f.runs().first).id
        // A change on disk has no bearing on the words already indexed.
        try f.write(prompt.replacingOccurrences(of: "orchard", with: "brook") + assistant(9))
        let card = try #require(try await f.engine.jobCard(run)), words = try #require(card.words)
        #expect(words.first == "Find the orchard [removed] map.")
        #expect(try await f.engine.runWords(run) == words)
        #expect(String(decoding: Wire.bytes(card), as: UTF8.self).contains(key) == false)
        #expect(try await f.find("brook").isEmpty)
    }

    @Test func aChildShowsTheStartOfItsChatInTheSameTurn() async throws {
        let p = try await JobLooksTests.Place(); defer { p.done() }
        let engine = try await p.cards()
        p.start(2, stop: .open); await p.book.beat(); await p.advance(30)
        p.start(3, parent: "r2"); await p.book.beat(); await p.advance(120)
        let chat = try #require(try await engine.jobCard("r2")), child = try #require(try await engine.jobCard("r3"))
        #expect(chat.start?.head == JobLooksTests.head && child.start == chat.start)
        #expect(child.gaps == [.parentCheckout] && child.changes == nil)
        #expect(await p.git.calls == [nil])
    }

    @Test func olderTestsInOrderAndCountsOverAllPages() async throws {
        let f = try await home()
        try await f.context.db.run("""
            WITH RECURSIVE t(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM t WHERE n<120)
            INSERT INTO job_test SELECT \(ids),n,1,n%3,NULL,NULL,NULL,NULL,n FROM t
            """)
        var after: Int?
        for range in [71...120, 21...70, 1...20] {
            let c = try #require(try await f.engine.jobCard("r", after: after))
            #expect(c.tests.map(\.id) == Array(range))
            #expect(c.testsInAll == 120 && c.testsPassed == 40 && c.testsFailed == 40)
            #expect(c.next == (range.lowerBound == 1 ? nil : range.lowerBound)); after = c.next
        }
    }
}
