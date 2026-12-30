import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct ProjectAndBranchEvidenceTests {
    @Test func aFolderNeedsOneLeaderAndAChangeTakesEffectOnTheNextPage() async throws {
        let m = try await UsageMac(), now = at("2026-12-01T00:00:00Z")
        for i in 1...12 {
            let folder = i == 12 ? "Lake" : "Park"
            try m.write([reply("r\(i)", "2026-05-01T10:00:00Z", session: "chat-test-\(i)", cwd: "\(m.home)/\(folder)")], "\(i).jsonl")
        }
        try await m.count()
        @discardableResult func choose(_ change: OrganiseChange, _ by: PlacedBy = .person) async throws -> OrganiseDone {
            try await m.engine.organise(change, by: Chosen(by: by, who: "test", at: now), isDry: false)
        }
        func page() async throws -> [ProjectChat] {
            try await m.engine.unsorted(folder: nil, after: nil, limit: 20, titles: false, now: now).chats
        }
        let a = try await choose(.make(ProjectSpec(name: "North"), folders: [], chats: ["chat-test-1"]))
        let b = try await choose(.make(ProjectSpec(name: "South"), folders: [], chats: ["chat-test-2"]))
        let store = await m.engine.usageCounter().store, visits = StatementVisits()
        let reader = try await store.side.open(store.db)
        await reader.watch(visits)
        let tied = try await page()
        await reader.watch(nil)
        #expect(tied.count == 10 && tied.allSatisfy { $0.guess == nil && $0.title == nil })
        // Two placed chats can each be seen in the chat list, folder totals and vote.
        // Per-chat vote queries alone would visit twenty rows.
        let visited = visits.rows.filter { $0.key.contains("project_place") }.values.reduce(0, +)
        #expect(visited > 0 && visited <= 6)

        try await choose(.put(chats: ["chat-test-3"], folders: [], into: "North"), .agent)
        let first = try await page()
        let park = first.filter { $0.folders == ["Park"] }
        let north = "project/" + (try #require(a.project))
        #expect(park.count == 8 && park.allSatisfy { $0.guess == north })
        #expect(first.first { $0.id == "chat-test-12" }?.guess == nil)

        try await choose(.put(chats: ["chat-test-3"], folders: [], into: "South"))
        let refused = try await choose(.put(chats: ["chat-test-3"], folders: [], into: "North"), .agent)
        #expect(refused.stayed == 1)
        let south = "project/" + (try #require(b.project))
        let changed = try await page().filter { $0.folders == ["Park"] }
        #expect(changed.count == 8 && changed.allSatisfy { $0.guess == south })
        try await choose(.put(chats: ["chat-test-3"], folders: [], into: nil))
        let removed = try await page()
        #expect(removed.count == 9 && removed.allSatisfy { $0.guess == nil && $0.id != "chat-test-3" })
    }

    @Test func aFolderFilterUsesEvidenceFromThatFolder() async throws {
        let m = try await UsageMac(), now = at("2026-12-01T00:00:00Z")
        let t = "2026-05-01T10:00:00Z"
        try m.write([reply("1", t, session: "chat-lake", cwd: "\(m.home)/Lake")], "lake.jsonl")
        try m.write([reply("2", t, session: "chat-both", cwd: "\(m.home)/Park"),
                     reply("3", t, session: "chat-both", cwd: "\(m.home)/Park"),
                     reply("4", t, session: "chat-both", cwd: "\(m.home)/Lake")], "both.jsonl")
        try await m.count()
        let choice = OrganiseChange.make(ProjectSpec(name: "Water"), folders: [], chats: ["chat-lake"])
        let made = try await m.engine.organise(choice, by: Chosen(by: .person, who: "test", at: now), isDry: false)
        let expected = "project/" + (try #require(made.project))
        for folder in ["Lake", "Park"] {
            let page = try await m.engine.unsorted(folder: folder, after: nil, limit: 10, titles: false, now: now)
            #expect(page.chats.map(\.id) == ["chat-both"])
            #expect(page.chats.first?.guess == (folder == "Lake" ? expected : nil))
        }
    }

    @Test func aSplitStarterNeedsEvidenceForWhichMacStartedItsChild() {
        let root = RunTree.Item(fact: 1, run: 1, mac: 1, chat: 1, parent: 0)
        let a = RunTree.Item(fact: 2, run: 2, mac: 2, chat: 1, parent: 1)
        let b = RunTree.Item(fact: 3, run: 2, mac: 3, chat: 1, parent: 1)
        let loose = RunTree.Item(fact: 4, run: 3, mac: 1, chat: 1, parent: 2)
        let local = RunTree.Item(fact: 5, run: 4, mac: 3, chat: 1, parent: 2)
        for parts in [[a, b], [b, a]] {
            let places = RunTree.places(root, [root] + parts + [loose, local])
            #expect(places.count == 5 && Set(places.map(\.fact)).count == 5)
            #expect(places.contains(.init(fact: 4, isLoose: true)))
            #expect(places.contains(.init(fact: 5, parent: 3)))
        }
        var unknown = a, child = loose
        unknown.mac = 0
        child.mac = 0
        let unassigned = RunTree.places(root, [root, unknown, b, child])
        #expect(unassigned.contains(.init(fact: 4, isLoose: true)))
    }

    @Test func hiddenNodesAreCountedButMissingRelationshipsCannotGiveATotal() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([reply("one", "2026-05-01T10:00:00Z", new: 10, out: 5)])
        try await m.count()
        let price = FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10])]], step: nil)
        let seed = try await m.branch(prices: price)
        #expect(seed.total.tokens == 15)
        func add(_ range: ClosedRange<Int>) async throws {
            try await db.run("""
                WITH RECURSIVE n(i) AS (SELECT ?1 UNION ALL SELECT i+1 FROM n WHERE i<?2)
                INSERT INTO usage_name(id,text) SELECT 100000+i,'child-'||i FROM n
                """, [.int(Int64(range.lowerBound)), .int(Int64(range.upperBound))])
            try await db.run("""
                INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,requests,stop)
                SELECT n.id,f.mac,f.chat,f.run,f.provider,f.app,f.project,f.first+n.id,f.last+n.id,1,'finished'
                FROM (SELECT * FROM run_fact WHERE run=chat AND mac<>0 LIMIT 1) f CROSS JOIN usage_name n WHERE n.id BETWEEN ?1 AND ?2
                """, [.int(100000 + Int64(range.lowerBound)), .int(100000 + Int64(range.upperBound))])
        }
        try await add(1...1000)
        try await db.run("""
            INSERT INTO run_part SELECT f.id,p.q,p.mac,p.model,p.account,p.project,p.fast,p.band,p.provider,1,1,0,0,0,0,0
            FROM run_fact f CROSS JOIN (SELECT * FROM run_part LIMIT 1) p WHERE f.run>100000
            """)
        let branch = try await m.branch(prices: price)
        #expect(branch.nodes.count == 1000 && branch.left == 1)
        #expect(branch.total.runs == 1001 && branch.total.tokens == 1015 && branch.total.notCounted == 0)
        #expect(branch.nodes.first?.whole == branch.total && !branch.total.cost.incomplete)

        try await add(1001...19999)
        try await db.run("""
            INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,requests,stop)
            SELECT run,0,chat,parent,provider,app,project,first,last,requests,stop FROM run_fact WHERE run=100001
            """)
        let run = try #require(try await db.run("SELECT id FROM usage_name WHERE text='s1'").first?["id"]?.int)
        let count = try await db.reading { try UsageStore.tree(run, run, $0).items.count }
        #expect(count == 20001, "The same ID on a second Mac does not consume another traversal slot")

        try await add(20000...20001)
        let treeError = await #expect(throws: Failure.self) {
            try await m.facts { $0.runs = ["one/s1"]; $0.branch = true }
        }
        let lineError = await #expect(throws: Failure.self) { try await m.engine.runLine("one/s1") }
        #expect(treeError?.code == .limit && lineError?.code == .limit)
    }
}
