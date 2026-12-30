import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct UsageMoveTests {
    private let now = at("2026-06-01T00:00:00Z"), start = at("2026-05-01T00:00:00Z").timeIntervalSince1970

    private func seed(_ m: UsageMac, _ count: Int, perRun: Int = 250, ran: Int = 1) async throws -> UsagePage {
        let counter = await m.engine.usageCounter(); try await counter.prepare()
        var reads: [String: [UsageItem]] = [:]
        for i in 0..<count {
            let run = "run-\(i / perRun)", folder = i.isMultiple(of: 2) ? "a" : "b"
            let item = UsageItem(key: Int64(i + 1), at: start + Double(i), provider: .claude, model: "amber", project: nil, chat: run, run: run, ran: ran, tokens: .init(newInput: 10, output: 2))
            reads[folder, default: []].append(item)
        }
        try await counter.store.save(reads.map { .init(items: $0.value, folder: $0.key) }, [], me: m.id, signIns: .init())
        return try await m.engine.usagePage(after: 0, book: nil, limit: 5000)
    }
    private func change(_ m: UsageMac, _ a: String, _ b: String? = nil) async throws {
        var s = UsageStore.SignIns()
        s.rows["a"] = [.init(account: a, since: 1, until: nil)]
        s.rows["b"] = [.init(account: b ?? a, since: 1, until: nil)]
        try await m.engine.usageCounter().store.apply(s, me: m.id)
    }
    private func accounts(_ m: UsageMac) async throws -> [String] {
        try await m.context.db.run("SELECT n.text a FROM usage_request r JOIN usage_name n ON n.id=r.account ORDER BY r.key").compactMap { $0["a"]?.string }
    }

    @Test func twentyRunsInsteadOfFiveThousandRequests() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), old = try await seed(a, 5000)
        try await b.engine.addUsage(old, from: a.id, now: now)
        #expect(old.moved == nil && old.movedNext == nil)
        #expect(try await b.context.db.get("usage_moved.one") == nil)
        try await change(a, "claude/first"); try await change(a, "claude/last")
        let legacy = try await a.engine.usagePage(after: old.next, book: old.book, limit: 100)
        #expect(legacy.rows.isEmpty && legacy.moved == nil && legacy.movedNext == nil)
        let page = try await a.engine.usagePage(after: old.next, book: old.book, limit: 100, moved: 0)
        let lines = try #require(page.moved).split(separator: "\n")
        #expect(lines.count == 20 && lines.allSatisfy { $0.split(separator: " ").count == 2 })
        #expect(page.rows.isEmpty && page.next == old.next && !page.more && page.movedNext == 40)
        let data = try Wire.encoder().encode(page), names = try Wire.encoder().encode(page.names)
        #expect(data.count < 20 * 60 + names.count)
        let decoded = try Wire.decoder().decode(UsagePage.self, from: data)
        for _ in 0..<2 {
            try await b.engine.addUsage(decoded, from: a.id, now: now)
            #expect(try await accounts(b) == Array(repeating: "claude/last", count: 5000))
        }
        let expected = try await accounts(a)
        #expect(try await accounts(b) == expected)
        #expect(try await b.engine.usageMoved(of: a.id, book: old.book) == 40)
        #expect(try await b.engine.usageMoved(of: a.id, book: "new") == 0)
        #expect(try await b.engine.usageMoved(of: "three", book: old.book) == 0)
    }

    @Test func aThousandRunsPerPage() async throws {
        let a = try await UsageMac(), old = try await seed(a, 1001, perRun: 1)
        try await change(a, "claude/a")
        let p = try await a.engine.usagePage(after: old.next, book: old.book, limit: 5, moved: 0)
        #expect(p.rows.isEmpty && p.more && p.moved?.split(separator: "\n").count == 1000)
        let q = try await a.engine.usagePage(after: p.next, book: p.book, limit: 5, moved: p.movedNext)
        #expect(q.rows.isEmpty && !q.more && q.moved?.split(separator: "\n").count == 1)
        #expect(q.movedNext == 1001)
    }

    @Test func insideARunAndBeforeTheRows() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), old = try await seed(a, 3)
        try await change(a, "claude/a", "claude/b")
        let page = try await a.engine.usagePage(after: old.next, book: old.book, limit: 2, moved: 0)
        #expect(page.moved?.split(separator: " ").count == 6)
        try await b.engine.addUsage(old, from: a.id, now: now)
        try await b.engine.addUsage(page, from: a.id, now: now)
        let expected = ["claude/a", "claude/b", "claude/a"]
        #expect(try await accounts(b) == expected)
        let c = try await UsageMac("three")
        let first = try await a.engine.usagePage(after: 0, book: nil, limit: 1, moved: 99)
        #expect(first.more && first.moved == nil && first.movedNext == nil)
        try await c.engine.addUsage(first, from: a.id, now: now)
        let last = try await a.engine.usagePage(after: first.next, book: first.book, limit: 10, moved: 0)
        #expect(last.moved?.isEmpty == false && last.movedNext == 1 && !last.more)
        try await c.engine.addUsage(last, from: a.id, now: now)
        #expect(try await accounts(c) == expected)
    }

    @Test func twoHundredChangesFitButSimultaneousChangesNeedRows() async throws {
        let a = try await UsageMac(), old = try await seed(a, 201)
        try await change(a, "claude/a", "claude/b")
        let p = try await a.engine.usagePage(after: old.next, book: old.book, limit: 500, moved: 0)
        #expect(p.rows.isEmpty && p.moved?.split(separator: " ").count == 402)
        try await a.context.db.run("UPDATE usage_request SET at=? WHERE key=2", [.real(start)])
        try await change(a, "claude/a")
        try await change(a, "claude/a", "claude/b")
        let q = try await a.engine.usagePage(after: p.next, book: p.book, limit: 500, moved: p.movedNext)
        #expect(q.moved == "" && q.rows.split(separator: "\n").count == 201)
    }

    @Test func tooManyChangesSendWholeCopiesOnce() async throws {
        let a = try await UsageMac(), old = try await seed(a, 202)
        try await change(a, "claude/a", "claude/b")
        let p = try await a.engine.usagePage(after: old.next, book: old.book, limit: 500, moved: 0)
        #expect(p.moved == "" && p.rows.split(separator: "\n").count == 202 && p.next > old.next)
        let again = try await a.engine.usagePage(after: p.next, book: p.book, limit: 500, moved: 0)
        #expect(again.rows.isEmpty && again.movedNext == p.movedNext)
    }

    @Test func aCopyOnlyChangesForItsSender() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), old = try await seed(a, 1, ran: 0)
        _ = try await seed(b, 1, ran: 2)
        try await change(b, "claude/here")
        try await b.engine.addUsage(old, from: a.id, now: now)
        try await change(a, "claude/there")
        let p = try await a.engine.usagePage(after: old.next, book: old.book, limit: 5, moved: 0)
        try await b.engine.addUsage(p, from: a.id, now: now)
        #expect(try await accounts(b) == ["claude/here"])
        let copies = try await b.context.db.run("SELECT n.text a FROM usage_copy c JOIN usage_name n ON n.id=c.account ORDER BY rev")
        #expect(copies.compactMap { $0["a"]?.string } == ["claude/there", "claude/here"])
    }

    @Test func badMovesDoNotLoseGoodOnesOrHoldTheCursor() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), old = try await seed(a, 2, perRun: 1)
        try await b.engine.addUsage(old, from: a.id, now: now)
        var p = try await a.engine.usagePage(after: old.next, book: old.book, limit: 5, moved: 0)
        p.names = ["run-0", "run-1", "claude/a"]; p.movedNext = 9
        let many = (1...201).map { " \($0) 2" }.joined()
        p.moved = ["0 2", "1 2 1", "1 2 1.5 -1", "1 2 2 -1 1 2", "1 2 2 -1 2 2", "1 2 0 -1", "1 2 9999999999999 -1", "1 2 1 9", "1 -2", "1  2", "9 2", "1 2" + many].joined(separator: "\n")
        try await b.engine.addUsage(p, from: a.id, now: now)
        #expect(try await accounts(b) == ["claude/a", ""])
        #expect(try await b.engine.usageMoved(of: a.id, book: p.book) == 9)
    }

    @Test func keptPagesGoInBeforeTheAccounts() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"); _ = try await seed(a, 3000)
        let first = try await a.engine.usagePage(after: 0, book: nil, limit: 1500, moved: 0)
        try await b.engine.addUsage(first, from: a.id, now: now)
        #expect(first.moved == nil); #expect(try await accounts(b).isEmpty)
        try await change(a, "claude/a")
        // A page of requests that also says whose the ones before it are.
        var last = try await a.engine.usagePage(after: first.next, book: first.book, limit: 1500, moved: 0)
        #expect(last.moved?.split(separator: "\n").count == 12 && !last.more)
        last.more = true
        try await b.engine.addUsage(last, from: a.id, now: now)
        // More is to come, so the lines wait. None of them is asked for again.
        #expect(try await b.engine.usageMoved(of: a.id, book: first.book) == last.movedNext)
        #expect(try await Set(accounts(b)) == ["", "claude/a"])
        let end = try await a.engine.usagePage(after: last.next, book: last.book, limit: 1500, moved: last.movedNext)
        #expect(!end.more); try await b.engine.addUsage(end, from: a.id, now: now)
        let expected = try await accounts(a); #expect(try await accounts(b) == expected && expected.count == 3000)
        #expect(try await b.context.db.run("SELECT 1 x FROM usage_move_wait").isEmpty)
        #expect(try await b.context.db.run("SELECT 1 x FROM usage_inbox").isEmpty)
    }

    @Test func aStopInTheMiddleLosesNoAccount() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), old = try await seed(a, 5000)
        try await b.engine.addUsage(old, from: a.id, now: now); try await change(a, "claude/a", "claude/b")
        // Few changes of account in a run, or whole requests are sent instead.
        try await a.context.db.run("UPDATE usage_copy SET account=(SELECT id FROM usage_name WHERE text='claude/a')"); try await a.context.db.run("UPDATE usage_request SET account=(SELECT id FROM usage_name WHERE text='claude/a')")
        var page = try await a.engine.usagePage(after: old.next, book: old.book, limit: 100, moved: 0); page.more = true
        try await b.engine.addUsage(page, from: a.id, now: now)
        #expect(try await accounts(b) == Array(repeating: "", count: 5000))
        // Stopped after some of them were written.
        try await b.context.db.run("CREATE TRIGGER stop BEFORE UPDATE ON usage_copy WHEN new.key=4500 BEGIN SELECT RAISE(ABORT,'stop'); END")
        let end = try await a.engine.usagePage(after: page.next, book: page.book, limit: 100, moved: page.movedNext); #expect(end.moved == "" && !end.more)
        await #expect(throws: (any Error).self) { try await b.engine.addUsage(end, from: a.id, now: now) }
        #expect(try await Set(accounts(b)) == ["", "claude/a"])
        try await b.context.db.run("DROP TRIGGER stop")
        // The next answer has nothing new, and still finishes the work.
        try await b.engine.addUsage(end, from: a.id, now: now)
        #expect(try await accounts(b) == Array(repeating: "claude/a", count: 5000))
        #expect(try await b.context.db.run("SELECT 1 x FROM usage_move_wait").isEmpty)
    }

    @Test func aRequestThatCameLaterKeepsItsOwnAccount() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), old = try await seed(a, 4)
        try await b.engine.addUsage(old, from: a.id, now: now); try await change(a, "claude/a")
        var line = try await a.engine.usagePage(after: old.next, book: old.book, limit: 100, moved: 0); line.more = true
        try await b.engine.addUsage(line, from: a.id, now: now)
        // The same requests once more, now with another account, while the older line still waits.
        try await change(a, "claude/b")
        var rows = try await a.engine.usagePage(after: 0, book: old.book, limit: 100); rows.more = false
        try await b.engine.addUsage(rows, from: a.id, now: now)
        #expect(try await accounts(b) == Array(repeating: "claude/b", count: 4))
    }

    @Test func linesThatCannotBeReadAreAskedForAgain() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), old = try await seed(a, 500)
        try await b.engine.addUsage(old, from: a.id, now: now); try await change(a, "claude/a")
        var page = try await a.engine.usagePage(after: old.next, book: old.book, limit: 100, moved: 0); page.more = true
        try await b.engine.addUsage(page, from: a.id, now: now); try await b.context.db.run("UPDATE usage_move_wait SET body=x'00'")
        page.more = false; page.moved = ""
        await #expect(throws: (any Error).self) { try await b.engine.addUsage(page, from: a.id, now: now) }
        try await a.send(to: b, limit: 100, now: now)
        #expect(try await accounts(b) == Array(repeating: "claude/a", count: 500))
    }

    @Test func accountsAreToldOnceAllAreKnown() async throws {
        let a = try await UsageMac(), old = try await seed(a, 500); try await change(a, "claude/a"); try await a.context.db.set("usage_whole", "0")
        let early = try await a.engine.usagePage(after: old.next, book: old.book, limit: 100, moved: 0)
        #expect(early.moved == nil && early.movedNext == nil && !early.more && early.next == old.next)
        try await a.context.db.run("DELETE FROM kv WHERE k='usage_whole'")
        #expect(try await a.engine.usagePage(after: early.next, book: early.book, limit: 100, moved: 0).moved?.split(separator: "\n").count == 2)
    }
}
