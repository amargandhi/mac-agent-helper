import Foundation
import HelperCore
import Synchronization
import Testing
@testable import HistoryKit

/// One processor second per sample. The pass can end without using up the turn.
private final class TurnTime: Sendable {
    struct Reading {
        var now = 0.0, step = 0.0, processor = 0, cutAt = Int.max, cancelAt = Int.max
    }
    let reading = Mutex(Reading())
    var clock: TurnClock {
        TurnClock(now: { self.reading.withLock { r in r.now += r.step; return r.now } }, processor: {
            self.reading.withLock { r in
                if r.processor == r.cutAt { r.now = 100 }
                if r.processor == r.cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
                defer { r.processor += 1 }
                return Double(r.processor)
            }
        })
    }
}

@Suite struct HistoryTurnsTests {
    private let small = TurnLimit(seconds: .infinity, bytes: 256 << 10)
    private let early = at("2026-05-01T09:00:00Z"), late = at("2026-05-02T09:00:00Z")

    private func observe(_ m: UsageMac) async throws {
        try await m.engine.prepare()
        try await m.context.db.run("CREATE TABLE turn_log(n INTEGER PRIMARY KEY, path TEXT, offset INTEGER, complete INTEGER)")
        try await m.context.db.run("""
            CREATE TRIGGER turn_save AFTER INSERT ON history_files BEGIN
              INSERT INTO turn_log(path,offset,complete) VALUES(new.path,json_extract(CAST(new.state AS TEXT),'$.offset'),new.complete);
            END
            """)
    }

    private struct Save {
        let path: String, offset: Int64, complete: Bool
    }
    private func log(_ m: UsageMac) async throws -> [Save] {
        let rows = try await m.context.db.run("SELECT * FROM turn_log ORDER BY n")
        return try rows.map { row in
            let path = try #require(row["path"]?.string), offset = try #require(row["offset"]?.int)
            return Save(path: String(path.dropFirst(m.chats.path.count + 1)), offset: offset, complete: row["complete"]?.int == 1)
        }
    }

    private struct Walk {
        let state: [String: String], saves: [Save], yields: Int, replayed: Int64, changed: Int
    }

    private func corpus(_ limit: TurnLimit, shortPasses: Bool) async throws -> Walk {
        let m = try await UsageMac(), indexer = await m.engine.indexer, titles = await m.engine.titles, db = m.context.db
        try TurnsCorpus.make(m, long: 16, short: 100)
        try await observe(m)
        // Start with a known gap. Each walk must clear it, even after several incomplete packed saves.
        try await db.set(HistoryStore.gaps, "1")
        await indexer.turns(limit)
        var changed = 0
        if shortPasses {
            for pass in 0..<300 {
                let r = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1 + pass % 3)
                try #require(r.failures == 0)
                _ = await titles.run(indexer, db, homes: [], t3: nil, walked: r.walked, rest: 0)
                #expect(titles.passes == (r.done ? 1 : 0))
                if r.done { break }
            }
            try #require(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        } else {
            changed = await m.engine.index(deadline: 600, rest: 0, count: false)
            try #require(await m.engine.passDone())
        }
        #expect(await m.engine.indexFailures == 0)
        #expect(titles.passes == 1)
        #expect(try await db.get(HistoryStore.gaps) == "0")
        return try await Walk(state: turnsState(m), saves: log(m), yields: indexer.yields, replayed: indexer.packedReplayBytes, changed: changed)
    }

    @Test func theSameChatsInOnePassAndInMany() async throws {
        let whole = try await corpus(.none, shortPasses: false)
        #expect(whole.yields == 0)
        let long = "long.jsonl.zst", wide = "wide.jsonl"
        for short in [false, true] {
            let walk = try await corpus(small, shortPasses: short), saves = walk.saves
            for key in Set(whole.state.keys).union(walk.state.keys) {
                let same = whole.state[key] == walk.state[key]
                #expect(same, "Section \(key), short passes \(short)")
            }
            if !short { #expect(walk.changed == whole.changed) }
            #expect(walk.yields > 0)
            #expect(saves.count <= whole.saves.count + walk.yields)
            #expect(walk.replayed <= whole.replayed)
            let end = try #require(saves.firstIndex { $0.path == long && $0.complete })
            let before = saves[..<end]
            #expect(Set(before.filter { $0.complete && $0.path.hasPrefix("s/") }.map(\.path)).count == 100)
            let second = try #require(saves.firstIndex { $0.path == "second.jsonl.zst" })
            #expect(second > end)
            for path in [long, wide] {
                let parts = before.filter { $0.path == path && $0.offset > 0 }
                #expect(parts.count >= 2)
                #expect(parts.first?.complete == false)
            }
            var last: [String: Int64] = [:]
            for save in saves {
                if let old = last[save.path] { #expect(save.offset >= old && save.offset > 0, "\(save.path)") }
                last[save.path] = save.offset
            }
        }
    }

    private func pair(_ m: UsageMac, lines: [String]) throws {
        try m.write(lines); try m.date("a.jsonl", late)
        try m.write([said("Second").replacingOccurrences(of: "s1", with: "s2")], "b.jsonl"); try m.date("b.jsonl", early)
    }

    @Test(arguments: [false, true])
    func aFullBlockGivesTheParserAWholeTurn(packed: Bool) async throws {
        let m = try await UsageMac(), name = packed ? "a.jsonl.zst" : "a.jsonl"
        let line = said("Orchard " + String(repeating: "pear ", count: 80)) + "\n"
        let budget = 64 << 10, size = line.utf8.count, text = String(repeating: line, count: 400)
        if packed { try PackedChatTests.frame(text).write(to: m.chats.appending(path: name)) }
        else { try m.write([text], name, end: "") }
        try m.date(name, late)
        try m.write([said("Waiting").replacingOccurrences(of: "s1", with: "s2")], "b.jsonl"); try m.date("b.jsonl", early)
        try await observe(m)
        let indexer = HistoryIndexer(db: m.context.db, limit: TurnLimit(seconds: .infinity, bytes: Int64(budget)))
        let first = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1)
        #expect(!first.walked && first.changed == 1 && first.failures == 0)
        #expect(await indexer.yields == 1)
        let saved = try #require(try await log(m).last)
        #expect(saved.path == name && !saved.complete)
        #expect(saved.offset == Int64((budget + size - 1) / size * size))
        #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).done)
        #expect(try await m.engine.search("Orchard", limit: 401).count == 400)
    }

    @Test func theProcessorIsSampledSparingly() {
        let t = TurnTime(), clock = t.clock, limit = TurnLimit(seconds: 1, bytes: 100)
        var turn = FileTurn("a")
        turn.resume(clock)
        t.reading.withLock { $0.now = 0.019 }
        for _ in 0..<100 { let over = turn.isOver(limit, clock); #expect(!over) }
        #expect(t.reading.withLock { $0.processor } == 1)
        t.reading.withLock { $0.now = 0.021 }
        turn.bytes = 100
        let byBytes = turn.isOver(limit, clock); #expect(byBytes)
        #expect(t.reading.withLock { $0.processor } == 1)
        turn.bytes = 99
        let byTime = turn.isOver(limit, clock); #expect(byTime)
    }

    @Test(arguments: [false, true])
    func aCutKeepsBytesAndProcessorTimeButLeavesOutTheWait(byBytes: Bool) async throws {
        let m = try await UsageMac(), t = TurnTime(), line = said("Winding path")
        // The cut spends all nine lines read. The first line consumed on resuming brings the total to ten.
        let size = Int64(line.utf8.count + 1), limit = TurnLimit(seconds: byBytes ? .infinity : 5, bytes: byBytes ? size * 10 : .max)
        let indexer = HistoryIndexer(db: m.context.db, limit: limit, clock: t.clock)
        try pair(m, lines: Array(repeating: line, count: 9)); try await observe(m)
        t.reading.withLock { $0.step = 0.025; $0.cutAt = 2 }
        let first = await indexer.scan([m.chats], until: 100, rest: 0)
        #expect(!first.walked && first.changed == 1)
        #expect(await indexer.yields == 0)
        t.reading.withLock { $0.processor += 100 }
        let second = await indexer.scan([m.chats], until: 200, rest: 0, atMost: 1)
        #expect(!second.walked && second.changed == 1)
        #expect(await indexer.yields == 1)
        let offsets = try await log(m).map(\.offset)
        #expect(offsets == [size * 2, size * (byBytes ? 3 : 4)])
        #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).done)
        #expect(await indexer.yields == 1, "The last file can read to the end")
    }

    @Test func aPackedChatGivesWayWhileItIsBeingChecked() async throws {
        let m = try await UsageMac(), indexer = await m.engine.indexer, name = "a.jsonl.zst"
        try await m.engine.prepare()
        try m.write([said("Orchard")]); try m.date("a.jsonl", early)
        _ = await m.engine.index(deadline: 60, rest: 0, count: false)
        try await observe(m)
        let text = said("Viaduct") + "\n"
        try PackedChatTests.frame(text).write(to: m.chats.appending(path: name)); try m.date(name, late)
        try m.write([said("Waiting").replacingOccurrences(of: "s1", with: "s2")], "b.jsonl"); try m.date("b.jsonl", early)
        let seen = Mutex(Data())
        await indexer.beforeVerify { decoder in
            guard seen.withLock({ $0.count < 2 }) else { return }
            let part = try decoder.read(upToCount: 1) ?? Data()
            if seen.withLock({ data in data.append(part); return data.count == 1 }) { throw CancellationError() }
        }
        await indexer.turns(TurnLimit(seconds: 0, bytes: .max))
        let first = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1)
        #expect(first.changed == 0 && first.failures == 0 && !first.walked)
        #expect(await indexer.yields == 1)
        #expect(try await log(m).isEmpty)
        #expect(try await m.context.db.get(HistoryStore.gaps) == "1")
        #expect(try await m.engine.search("Orchard", limit: 2).count == 1)
        #expect(try await m.engine.search("Viaduct", limit: 2).isEmpty)
        #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).done)
        #expect(seen.withLock { $0 } == Data(text.utf8.prefix(2)))
        #expect(try await m.engine.search("Viaduct", limit: 2).count == 1)
        #expect(try await m.engine.search("Orchard", limit: 2).isEmpty)
    }

    @Test func longSkippedAndUnfinishedLines() async throws {
        let long = said("Windmill " + String(repeating: "a", count: 300 << 10))
        let skipped = said("Hiddenmill " + String(repeating: "b", count: LineBuffer.longest + (300 << 10)))
        let tail = said("Watermill"), lines = [long, skipped, said("Sawmill"), String(tail.dropLast(5))]
        var expected: [String: String] = [:]
        for limited in [false, true] {
            let m = try await UsageMac(), indexer = await m.engine.indexer, db = m.context.db
            try await observe(m)
            try m.write(lines, end: ""); try m.date("a.jsonl", late)
            try m.write(Array(repeating: long.replacingOccurrences(of: "s1", with: "s2"), count: 4), "b.jsonl"); try m.date("b.jsonl", early)
            await indexer.turns(limited ? small : .none)
            if limited {
                let part = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 3)
                #expect(part.changed == 2 && !part.walked)
                let saves = try await log(m)
                #expect(saves.first?.offset == Int64(long.utf8.count + 1))
                let skipping = try await db.run("SELECT json_extract(CAST(state AS TEXT),'$.skipping') x FROM history_files WHERE path=?", [.text(m.chats.appending(path: "a.jsonl").path)])
                #expect(skipping.first?["x"]?.int == 1)
            }
            #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).done)
            #expect(try await m.engine.search("Hiddenmill", limit: 2).isEmpty)
            #expect(try await m.engine.search("Watermill", limit: 2).isEmpty)
            #expect(try await m.engine.search("Sawmill", limit: 2).count == 1)
            #expect(try await m.engine.search("Windmill", limit: 9).count == 5)
            try m.append(String(tail.suffix(5)) + "\n")
            _ = await m.engine.index(deadline: 60, rest: 0, count: false)
            #expect(try await m.engine.search("Watermill", limit: 2).count == 1)
            let state = try await turnsState(m)
            if limited { #expect(state == expected) } else { expected = state }
        }
    }

    private func started(_ m: UsageMac) async throws -> HistoryIndexer {
        try pair(m, lines: [said("Orchard"), said("Hillside", "2026-05-03T10:00:00Z")])
        try await observe(m)
        let indexer = HistoryIndexer(db: m.context.db, limit: TurnLimit(seconds: .infinity, bytes: 1))
        let first = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1)
        try #require(first.changed == 1 && !first.walked)
        try #require(await indexer.yields == 1)
        return indexer
    }

    @Test func replacementAndDeletionBetweenTurns() async throws {
        let m = try await UsageMac(), indexer = try await started(m)
        try Data((said("Meadow") + "\n").utf8).write(to: m.chats.appending(path: "a.jsonl"), options: .atomic)
        try FileManager.default.removeItem(at: m.chats.appending(path: "b.jsonl"))
        let result = await indexer.scan([m.chats], until: .infinity, rest: 0)
        #expect(result.done && result.changed == 1)
        #expect(try await m.engine.search("Meadow", limit: 2).count == 1)
        #expect(try await m.engine.search("Orchard", limit: 2).isEmpty)
        #expect(try await log(m).map(\.path) == ["a.jsonl", "a.jsonl"])
    }

    private struct Half: Sendable, Equatable { var long: Int, words: Int }
    /// How many long chats are half replaced, by their notes and by the words that can be found.
    private func half(_ m: UsageMac, _ long: Int) async throws -> Half {
        let begun = try await m.context.db.run("SELECT path FROM history_files WHERE path LIKE '%/long-%' AND complete=0 AND state IS NOT NULL").count
        var missing = 0
        for i in 0..<long { if try await m.engine.search("ending\(i)", limit: 2).isEmpty { missing += 1 } }
        return Half(long: begun, words: missing)
    }

    /// The rules for reading were raised: every chat is read again, and can be found meanwhile.
    @Test(arguments: ["", "after half an hour", "a new start"])
    func rereadingLeavesOneLongChatHalfReplacedAtMost(_ again: String) async throws {
        let m = try await UsageMac(), db = m.context.db, t = TurnTime(), first = await m.engine.indexer, long = 5, short = 40
        try await m.engine.prepare()
        // Long and short ones lie among each other, the newest is long.
        for i in 0..<long {
            let rows = (0..<600).map { said("Row \($0) of the long orchard map " + String(repeating: "pear ", count: 40)).replacingOccurrences(of: "s1", with: "l\(i)") }
            let last = said("ending\(i)").replacingOccurrences(of: "s1", with: "l\(i)")
            try m.write(rows + [last], "long-\(i).jsonl"); try m.date("long-\(i).jsonl", late.addingTimeInterval(Double(-10 * i)))
        }
        for i in 0..<short { try m.write([said("Short \(i)").replacingOccurrences(of: "s1", with: "n\(i)")], "n\(i).jsonl"); try m.date("n\(i).jsonl", late.addingTimeInterval(Double(-3 * i - 1))) }
        #expect(await first.scan([m.chats], until: .infinity, rest: 0).done)
        try #require(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        let before = try await turnsState(m)
        try await observe(m)
        try await db.set("history_version", "2")
        let limit = TurnLimit(seconds: .infinity, bytes: 64 << 10, long: 64 << 10)
        var indexer = HistoryIndexer(db: db, limit: limit, clock: t.clock), steps = 0, read = false, most = Half(long: 0, words: 0)
        while true {
            let r = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1); steps += 1
            try #require(r.failures == 0 && steps < 500)
            let now = try await half(m, long)
            most = Half(long: max(most.long, now.long), words: max(most.words, now.words))
            // Once as soon as a long one is half read, and once with the short ones still to do.
            if !again.isEmpty, steps == 10 || now.long == 1 && !read {
                read = read || now.long == 1
                if again == "a new start" { indexer = HistoryIndexer(db: db, limit: limit, clock: t.clock) } else { t.reading.withLock { $0.now += 1801 } }
            }
            if r.done { break }
        }
        // The reread keeps the previous messages searchable until their replacements are ready.
        #expect(most == Half(long: 1, words: 0))
        #expect(again.isEmpty || read)
        let saves = try await log(m), begun = try #require(saves.firstIndex { $0.path.hasPrefix("long-") })
        #expect(Set(saves[..<begun].map(\.path)).count == short, "The short ones come first")
        #expect(saves.count { $0.path.hasPrefix("n") } == short)
        // One long chat after another, the newest first, each read once from its beginning to its end.
        var order: [String] = []
        for s in saves[begun...] where order.last != s.path { order.append(s.path) }
        #expect(order == (0..<long).map { "long-\($0).jsonl" })
        try await db.run("DROP TRIGGER turn_save")
        #expect(try await turnsState(m) == before)
    }

    @Test func aLongChatThatOnlyGrewStaysInFront() async throws {
        let m = try await UsageMac(), db = m.context.db, limit = TurnLimit(seconds: .infinity, bytes: 32 << 10, long: 32 << 10), first = await m.engine.indexer
        try await m.engine.prepare()
        try m.write((0..<300).map { said("Row \($0) of the orchard map " + String(repeating: "pear ", count: 40)) })
        try m.date("a.jsonl", early)
        #expect(await first.scan([m.chats], until: .infinity, rest: 0).done)
        try await observe(m)
        try m.append(said("Windfall") + "\n"); try m.date("a.jsonl", late)
        try m.write([said("Second").replacingOccurrences(of: "s1", with: "s2")], "b.jsonl"); try m.date("b.jsonl", early)
        #expect(await HistoryIndexer(db: db, limit: limit).scan([m.chats], until: .infinity, rest: 0).done)
        #expect(try await log(m).map(\.path) == ["a.jsonl", "b.jsonl"])
        #expect(try await m.engine.search("Windfall", limit: 2).count == 1)
        #expect(try await db.run("SELECT count(*) n FROM history_messages WHERE run='s1'").first?["n"]?.int == 301)
    }

    /// A chat that was packed keeps its date, so both copies can lie there. The first one saved is kept, for good.
    @Test func copiesWithTheSameDateAreReadInTheOldOrder() async throws {
        let full = (0..<9).map { "Pear number \($0)" }, cut = Array(full.prefix(4))
        func text(_ words: [String], _ chat: String) -> [String] { words.enumerated().map { said($1, String(format: "2026-05-01T10:00:%02dZ", $0)).replacingOccurrences(of: "s1", with: chat) } }
        let limit = TurnLimit(seconds: .infinity, bytes: 300, long: 900)      // the full copy is a long chat, the cut one is not
        // The two names, which of them holds everything, and whether another packed chat has the decoder.
        for names in [["x.jsonl.zst", "x.jsonl"], ["b/x.jsonl", "a/x.jsonl.zst"], ["b/x.jsonl", "a/x.jsonl"], ["other.jsonl", "a.jsonl.zst"]] {
            for whole in 0...1 {
                for busy in [false, true] {
                    var found: [[String: Int]] = []
                    for old in [true, false] {
                        let m = try await UsageMac(), db = m.context.db
                        try await m.engine.prepare()
                        for (i, name) in names.enumerated() {
                            let lines = text(i == whole ? full : cut, "x")
                            if name.hasSuffix(".zst") { try m.write([], name); try PackedChatTests.frame(lines.joined(separator: "\n") + "\n").write(to: m.chats.appending(path: name)) } else { try m.write(lines, name) }
                            try m.date(name, early)
                        }
                        if busy { try PackedChatTests.frame(text(Array(full.prefix(6)), "y").joined(separator: "\n") + "\n").write(to: m.chats.appending(path: "y.jsonl.zst")); try m.date("y.jsonl.zst", late) }
                        try m.write(text(["Short"], "z"), "z.jsonl"); try m.date("z.jsonl", early.addingTimeInterval(-9))
                        let indexer = HistoryIndexer(db: db, limit: limit)
                        if old {
                            // What 30eda116 did: newest first, and for one date the later path first, each to its end.
                            let files = try (names + (busy ? ["y.jsonl.zst"] : []) + ["z.jsonl"]).map { name in
                                var s = stat(); let path = m.chats.appending(path: name).path
                                try #require(lstat(path, &s) == 0); return TranscriptFile(path, s)
                            }
                            let sorted = files.sorted { ($0.modified, $0.url.path) > ($1.modified, $1.url.path) }
                            #expect(await indexer.read(sorted, until: .infinity, rest: 0).failures == 0)
                        } else { #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).done) }
                        let rows = try await db.run("SELECT r.id||' '||r.path chat,count(*) n FROM history_messages m JOIN history_runs r ON r.id=m.run GROUP BY 1")
                        found.append(Dictionary(uniqueKeysWithValues: rows.map { ($0["chat"]!.string!.replacingOccurrences(of: m.chats.path, with: "~"), Int($0["n"]!.int!)) }))
                    }
                    #expect(found[0] == found[1], "\(names), everything in \(whole), another packed one \(busy)")
                    #expect(found[1]["x ~/" + names[0]] == (whole == 0 ? 9 : 4), "\(names), everything in \(whole), another packed one \(busy)")
                }
            }
        }
    }

    /// 30eda116 made the address of a file in another way. The path that is kept must be the same, or a chat is read twice after the update.
    @Test func oddNamesKeepTheirPath() async throws {
        let m = try await UsageMac(), db = m.context.db, indexer = await m.engine.indexer
        try await m.engine.prepare()
        let names = ["caf\u{e9}", "cafe\u{301} two", "100% a?b#c", "%20", "a%2Fb", "line\nbreak", "\u{1f600}", " space ", "a:b", "a\\b", "..x", "~", "~me", "\u{65e5}\u{672c}", "dir with space/\u{fc}%41", "d%/a;b&c=d", "\"quoted\"", "tab\there"]
        var files: [TranscriptFile] = []
        for (i, name) in names.enumerated() {
            try m.write([said("Pear \(i)").replacingOccurrences(of: "s1", with: "o\(i)")], name + ".jsonl")
            let path = m.chats.path + "/" + name + ".jsonl"; var s = stat()
            try #require(lstat(path, &s) == 0)
            files.append(TranscriptFile(url: URL(fileURLWithPath: path), size: Int64(s.st_size), modified: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9))
        }
        let before = await indexer.read(files, until: .infinity, rest: 0), kept = "SELECT CAST(path AS BLOB) p,size,modified,complete,state FROM history_files ORDER BY 1"
        #expect(before.changed == names.count && before.failures == 0)
        let rows = try await db.run(kept)
        #expect(rows.count == names.count)
        let after = await indexer.scan([m.chats], until: .infinity, rest: 0)
        #expect(after.done && after.changed == 0)
        #expect(try await "\(db.run(kept).map { $0.sorted { $0.key < $1.key } })" == "\(rows.map { $0.sorted { $0.key < $1.key } })")
        // The same for files that are read by this version and looked at again.
        try await db.run("UPDATE history_files SET complete=0,state=NULL")
        #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).changed == names.count)
        #expect(try await db.run("SELECT count(*) n FROM history_files").first?["n"]?.int == Int64(names.count))
    }

    /// After a new start the decoder is gone, and a newer packed chat waits.
    @Test func aBegunPackedChatGoesBeforeAnother() async throws {
        let m = try await UsageMac(), db = m.context.db, limit = TurnLimit(seconds: .infinity, bytes: 64 << 10)
        func pack(_ chat: String, _ d: Date) throws {
            let lines = (0..<600).map { said("Row \($0) " + String(repeating: "pear ", count: 60)).replacingOccurrences(of: "s1", with: chat) }
            try PackedChatTests.frame(lines.joined(separator: "\n") + "\n").write(to: m.chats.appending(path: chat + ".jsonl.zst")); try m.date(chat + ".jsonl.zst", d)
        }
        try pack("old", early); try m.write([said("Short")]); try m.date("a.jsonl", early.addingTimeInterval(-9))
        try await observe(m)
        let first = HistoryIndexer(db: db, limit: limit)
        #expect(await !first.scan([m.chats], until: .infinity, rest: 0, atMost: 1).walked)
        #expect(await first.yields == 1)
        try pack("new", late)
        #expect(await HistoryIndexer(db: db, limit: limit).scan([m.chats], until: .infinity, rest: 0).done)
        let saves = try await log(m), end = try #require(saves.firstIndex { $0.path == "old.jsonl.zst" && $0.complete })
        #expect(try #require(saves.firstIndex { $0.path == "new.jsonl.zst" }) > end)
    }

    /// The slice can end while the queue is asked for the next file. That is no failure, and the walk goes on where it was.
    @Test func aCancelWhileTheQueueIsReadIsNoFailure() async throws {
        let calls = Mutex((n: 0, cancelAt: Int.max)), clock = TurnClock(now: {
            calls.withLock { c in
                c.n += 1
                if c.n == c.cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
            }
            return 1
        }, processor: { 0 })
        var at = 1, kept = 0
        while true {
            let m = try await UsageMac(), db = m.context.db, indexer = HistoryIndexer(db: db, clock: clock), root = m.chats
            try await m.engine.prepare()
            try m.write([said("Orchard")]); try m.date("a.jsonl", late)
            try m.write([said("Second").replacingOccurrences(of: "s1", with: "s2")], "b.jsonl"); try m.date("b.jsonl", early)
            calls.withLock { $0 = (0, at) }
            let work = Task { await indexer.scan([root], until: .infinity, rest: 0) }, stopped = await work.value
            calls.withLock { $0.cancelAt = .max }
            #expect(stopped.failures == 0, "Cancelled at \(at)")
            #expect(try await db.get(HistoryStore.gaps) != "1", "Cancelled at \(at)")
            guard work.isCancelled else { #expect(stopped.done); break }
            #expect(!stopped.done || stopped.changed == 2, "Cancelled at \(at)")
            if !stopped.done {
                // The folders were looked through already, so a chat that comes now has its turn in the next walk.
                let listed = (try? await db.run("SELECT count(*) n FROM history_queue").first?["n"]?.int) ?? 0
                try m.write([said("Third").replacingOccurrences(of: "s1", with: "s3")], "c.jsonl")
                #expect(await indexer.scan([root], until: .infinity, rest: 0).done, "Cancelled at \(at)")
                if listed > 0, try await m.engine.search("Third", limit: 2).isEmpty { kept += 1 }
                #expect(await indexer.scan([root], until: .infinity, rest: 0).done)
                #expect(try await m.engine.search("Third", limit: 2).count == 1)
            }
            #expect(try await m.engine.search("Orchard", limit: 2).count == 1, "Cancelled at \(at)")
            #expect(try await m.engine.search("Second", limit: 2).count == 1, "Cancelled at \(at)")
            at += 1
            try #require(at < 200)
        }
        #expect(kept > 0)
    }

    private static func clear(_ db: Database, at time: Double) async throws {
        try await db.transaction { d in
            try Cleared.set("chats", [time], d)
            for row in try d.run("SELECT path,state FROM history_files WHERE state IS NOT NULL") {
                guard case .blob(let data) = row["state"], let path = row["path"] else { continue }
                var checkpoint = try JSONDecoder().decode(Checkpoint.self, from: data)
                checkpoint.forget(); checkpoint.cleared = true
                try d.run("UPDATE history_files SET state=? WHERE path=?", [.blob(try JSONEncoder().encode(checkpoint)), path])
            }
            for table in ["history_messages", "history_runs", "history_words", "history_words_due"] { try d.run("DELETE FROM \(table)") }
            try d.set("records.change", UUID().uuidString)
        }
    }

    @Test func clearingKeepsOnlyWhatCameAfterwards() async throws {
        let m = try await UsageMac(), indexer = try await started(m)
        try await Self.clear(m.context.db, at: late.timeIntervalSince1970)
        #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).done)
        #expect(try await m.engine.search("Orchard", limit: 2).isEmpty)
        #expect(try await m.engine.search("Hillside", limit: 2).count == 1)
        #expect(try await m.engine.search("Second", limit: 2).count == 1, "An unread file was never cleared")
    }

    @Test func missingRootBetweenPasses() async throws {
        let m = try await UsageMac(), indexer = try await started(m), away = m.folder.appending(path: "away")
        try FileManager.default.moveItem(at: m.chats, to: away)
        #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).done)
        #expect(try await m.context.db.run("SELECT path FROM history_files WHERE complete=1 AND state IS NULL").count == 1)
        try FileManager.default.moveItem(at: away, to: m.chats)
        #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).done)
        #expect(try await m.engine.search("Hillside", limit: 2).count == 1)
    }

    @Test func damageReleasesTheSlotAndTheWalkEnds() async throws {
        let m = try await UsageMac(), db = m.context.db, indexer = await m.engine.indexer
        try await observe(m)
        let visits = Mutex(0)
        await indexer.beforeVerify { _ in visits.withLock { $0 += 1 } }
        for (file, damaged) in [("bad.jsonl.zst", true), ("good.jsonl.zst", false)] {
            try PackedChatTests.frame(said("Viaduct") + "\n", damaged: damaged).write(to: m.chats.appending(path: file))
            try m.date(file, damaged ? late : early)
        }
        try m.write([said("Orchard").replacingOccurrences(of: "s1", with: "s2")]); try m.date("a.jsonl", early)
        let first = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1)
        #expect(first.failures == 1 && !first.walked)
        let last = await indexer.scan([m.chats], until: .infinity, rest: 0)
        #expect(last.walked && !last.done && last.failures == 1 && last.changed == 2)
        #expect(visits.withLock { $0 } >= 2)
        #expect(try await db.get(HistoryStore.gaps) == "1")
        #expect(try await db.get(HistoryStore.readOnce) == "1")
        #expect(try await log(m).map(\.path) == ["good.jsonl.zst", "a.jsonl"])
        #expect(try await m.engine.search("Viaduct", limit: 2).count == 1)
    }

    @Test func cancellationAfterABatch() async throws {
        var expected: [String: String] = [:]
        for cancel in [false, true] {
            let m = try await UsageMac(), t = TurnTime(), indexer = await m.engine.indexer, root = m.chats
            try pair(m, lines: (0..<270).map { said("Mill number \($0)") }); try await observe(m)
            if cancel {
                t.reading.withLock { $0.step = 0.025; $0.cancelAt = 258 }
                await indexer.turns(.none, clock: t.clock)
                let work = Task { await indexer.scan([root], until: .infinity, rest: 0) }
                let stopped = await work.value
                #expect(work.isCancelled && !stopped.walked && stopped.failures == 0)
                #expect(try await log(m).map(\.complete) == [false])
            }
            _ = await m.engine.index(deadline: 600, rest: 0, count: false)
            #expect(await m.engine.passDone())
            let state = try await turnsState(m)
            if cancel { #expect(state == expected) } else { expected = state }
        }
    }

    @Test func completeCountsSurviveRollbackDeletesAndClears() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.prepare()
        func check() async throws {
            let direct = try await db.run("SELECT count(*) n FROM history_files WHERE complete=1").first?["n"]?.int
            let n = try #require(direct), progress = await m.engine.progress(), backlog = await m.engine.backlog()
            #expect(progress[3] == n)
            #expect(backlog?.searchable == Int(n))
        }
        enum Undo: Error { case changes }
        var seed: UInt64 = 153
        for i in 0..<320 {
            // Vary the proportions as well as which rows are complete.
            var values: [Database.Value] = []
            for _ in 0..<(i % 31 + 4) {
                seed = seed &* 6364136223846793005 &+ 1
                values.append([Database.Value.int(0), .int(1), .null, .int(2)][Int(seed >> 62)])
            }
            try await db.transaction { [values] d in
                try d.run("DELETE FROM history_files")
                for (j, value) in values.enumerated() { try d.run("INSERT INTO history_files(path,complete) VALUES(?,?)", [.text("file-\(j)"), value]) }
            }
            try await check()
            if i.isMultiple(of: 32) {
                do { try await db.transaction { d in try d.run("UPDATE history_files SET complete=1"); throw Undo.changes } }
                catch Undo.changes {}
                try await check()
                try await db.run("DELETE FROM history_files WHERE rowid%2=0")
                try await check()
                try await Self.clear(db, at: late.timeIntervalSince1970)
                try await check()
            }
        }
    }

    /// Runs that were joined a moment ago are left out of the list, however many there are and whether or not they are on it.
    @Test func waitingRunsAreCountedAsBefore() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.prepare()
        var dice = SystemRandomNumberGenerator()
        for _ in 0..<100 {
            let waiting = Set((0..<Int.random(in: 0...300, using: &dice)).map { _ in Int64.random(in: 1...400, using: &dice) })
            let recent = (0..<Int.random(in: 0...40, using: &dice)).map { _ in Int64.random(in: 1...450, using: &dice) }
            let list = Database.Value.text("[" + recent.map(String.init).joined(separator: ",") + "]")
            try await db.transaction { d in
                try d.run("DELETE FROM run_dirty")
                for run in waiting { try d.run("INSERT INTO run_dirty VALUES(?,1)", [.int(run)]) }
            }
            let before = try await db.run("SELECT count(*) n FROM run_dirty WHERE run NOT IN (SELECT value FROM json_each(?))", [list]).first?["n"]?.int
            #expect(try await db.run(HistoryEngine.backlogSQL, [list]).first?["dirty"]?.int == before)
            #expect(before == Int64(waiting.subtracting(recent).count))
        }
    }

    @Test func filesToCountAgainAreCountedAsBefore() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.prepare()
        for _ in 0..<100 {
            try await db.transaction { d in
                try d.run("DELETE FROM usage_file"); try d.run("DELETE FROM run_again")
                for i in 0..<Int.random(in: 0...60) {
                    let path = Database.Value.text("chat-\(i)")
                    if Int.random(in: 0...3) > 0 { try d.run("INSERT INTO usage_file(path,size,modified) VALUES(?,?,1)", [path, .int([-2, -1, 0, 9].randomElement()!)]) }
                    if Bool.random() { try d.run("INSERT INTO run_again VALUES(?,1)", [path]) }
                }
            }
            let before = try await db.run("SELECT (SELECT count(*) FROM usage_file WHERE size<0)+(SELECT count(*) FROM run_again a WHERE EXISTS (SELECT 1 FROM usage_file u WHERE u.path=a.path AND u.size>=0)) n").first?["n"]?.int
            #expect(try await db.run(HistoryEngine.backlogSQL, [.text("[]")]).first?["uncounted"]?.int == before)
        }
    }

    @Test func neitherCountScansFileContents() async throws {
        let m = try await UsageMac()
        try await HistoryTurnsCost.fill(m, files: 1500, waiting: 300)
        let statements: [(String, [Database.Value])] = [(HistoryEngine.progressSQL, []), (HistoryEngine.backlogSQL, [.text("[]")])]
        for (sql, args) in statements {
            let plan = try await m.context.db.run("EXPLAIN QUERY PLAN " + sql, args).compactMap { $0["detail"]?.string }
            #expect(!plan.isEmpty)
            for line in plan where line.contains("SCAN history_files") || line.contains("SCAN usage_file") {
                #expect(line.contains("INDEX"), "\(line)")
            }
            // Both questions call usage_file "u" as well, and look one path up in it.
            #expect(!plan.contains { $0.split(separator: " ").starts(with: ["SCAN", "u"]) }, "\(plan)")
            if sql == HistoryEngine.backlogSQL { #expect(plan.contains { $0.hasPrefix("SEARCH u ") }) }
        }
    }

    @Test func t3WaitsTenMinutesEvenAfterFailure() async throws {
        let m = try await UsageMac(), file = m.folder.appending(path: "statev2.sqlite"), source = try Database(path: file.path)
        defer { withExtendedLifetime(source) {} }
        let db = m.context.db, t = TurnTime(), titles = await m.engine.titles, indexer = await m.engine.indexer
        try await m.engine.prepare()
        titles.clock = t.clock
        try await source.run("CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT,title TEXT,deleted_at TEXT)")
        try await source.run("INSERT INTO orchestration_v2_projection_threads VALUES('a','Boat',NULL)")
        func round(_ now: Double, _ reads: Int, change: Bool = true, rest: Double? = 0) async throws {
            t.reading.withLock { $0.now = now }
            if change { try await source.run("UPDATE orchestration_v2_projection_threads SET title=?", [.text("Boat \(Int(now))")]) }
            _ = await titles.run(indexer, db, homes: [], t3: file, walked: false, rest: rest)
            #expect(titles.t3Reads == reads, "At \(now)")
        }
        // No provider table yet. A failed read leaves even the same stamp due.
        try await round(0, 1)
        try await round(599, 1)
        try await round(600, 2)
        try await round(1200, 3, change: false)
        try await source.run("CREATE TABLE orchestration_v2_projection_provider_threads(provider_thread_id TEXT,thread_id TEXT,updated_at TEXT,payload_json TEXT)")
        try await source.run("INSERT INTO orchestration_v2_projection_provider_threads VALUES('p','a','1',?)", [.text(#"{"nativeThreadRef":{"nativeId":"s1"}}"#)])
        try await round(1799, 3)
        try await round(1800, 4)
        try await round(1801, 4)
        try await round(2399, 4)
        #expect(try await db.run("SELECT title FROM run_title WHERE run='s1'").first?["title"]?.string == "Boat 1800")
        try await round(2400, 5)
        try await round(2401, 6, rest: nil)
        try await round(2402, 7, rest: nil)
        try await round(2403, 7, change: false, rest: nil)
        try await round(3002, 7, change: false)
        #expect(try await db.run("SELECT title FROM run_title WHERE run='s1'").first?["title"]?.string == "Boat 2402")
        #expect(titles.passes == 1, "Half an hour without a finished walk")
    }

    /// A drive that comes and goes changes the folders, which begins the walk again each time.
    @Test func namesDoNotWaitForeverForAWalk() async throws {
        let m = try await UsageMac(), db = m.context.db, t = TurnTime(), titles = await m.engine.titles, indexer = await m.engine.indexer
        try await m.engine.prepare()
        titles.clock = t.clock
        try m.write([meta("c1", "2026-05-01T10:00:00Z")], "sessions/c.jsonl")
        try m.write([#"{"id":"c1","thread_name":"Mend the net"}"#], "session_index.jsonl")
        try m.write([said("Second")], "drive/a.jsonl")
        let one = [m.chats.appending(path: "sessions")], both = one + [m.chats.appending(path: "drive")]
        for (i, expected) in [(0.0, 0), (900, 0), (1799, 0), (1800, 1), (1801, 1), (3599, 1), (3600, 2)].enumerated() {
            t.reading.withLock { $0.now = expected.0 }
            let r = await indexer.scan(i.isMultiple(of: 2) ? one : both, until: .infinity, rest: 0, atMost: 0)
            #expect(!r.walked)
            _ = await titles.run(indexer, db, homes: [m.chats], t3: nil, walked: r.walked, rest: 0)
            #expect(titles.passes == expected.1, "At \(expected.0)")
        }
    }

    @Test func recentChatsStillGetNamesDuringCatchUp() async throws {
        let m = try await UsageMac(), db = m.context.db, indexer = await m.engine.indexer
        let name = "s1/subagents/agent-h1", file = m.chats.appending(path: name + ".jsonl"), now = Date()
        try await observe(m)
        try m.write([reply("x", now.ISO8601Format(), agent: "h1"), reply("y", now.ISO8601Format(), agent: "h1")], name + ".jsonl")
        try m.write([#"{"description":"Count the pears"}"#], name + ".meta.json")
        try await db.run("INSERT INTO usage_file(path,size,modified) VALUES(?,1,?)", [.text(file.path), .real(now.timeIntervalSince1970)])
        await indexer.turns(TurnLimit(seconds: 0, bytes: 1))
        await m.engine.indexRecent(rest: 0)
        #expect(await indexer.yields == 0)
        #expect(try await log(m).map(\.complete) == [true])
        #expect(try await db.run("SELECT title FROM run_title WHERE run='h1'").first?["title"]?.string == "Count the pears")
    }

    @Test func namesWaitForAWalkAndSurviveCancellation() async throws {
        let m = try await UsageMac(), db = m.context.db, t = TurnTime(), titles = await m.engine.titles, indexer = await m.engine.indexer
        try await m.engine.prepare()
        try m.write([meta("c1", "2026-05-01T10:00:00Z")], "sessions/c.jsonl")
        try m.write([#"{"id":"c1","thread_name":"Mend the net"}"#], "session_index.jsonl")
        try m.write([reply("x", "2026-05-01T10:00:00Z", agent: "h1")], "s1/subagents/agent-h1.jsonl")
        try m.write([#"{"description":"Check the knots"}"#], "s1/subagents/agent-h1.meta.json")
        let roots = [m.chats.appending(path: "sessions"), m.chats.appending(path: "s1")], homes = [m.chats]
        await indexer.turns(.none, clock: t.clock)
        func pass(_ n: Int) async -> HistoryIndexer.Result {
            let r = await indexer.scan(roots, until: .infinity, rest: 0, atMost: n)
            _ = await titles.run(indexer, db, homes: homes, t3: nil, walked: r.walked, rest: 0)
            return r
        }
        let first = await pass(1)
        #expect(!first.walked && titles.passes == 0)
        t.reading.withLock { $0.now = 1801 }
        let fresh = await pass(0)
        #expect(fresh.walked && !fresh.done && titles.passes == 1)
        let end = await pass(1)
        #expect(end.walked && end.done && titles.passes == 2)
        let shown = try await db.reading { try RunTitles.find(["c1", "h1"], $0) }
        #expect(shown == ["c1": "Mend the net", "h1": "Check the knots"])
        try m.write([#"{"id":"c1","thread_name":"Fold the net"}"#], "session_index.jsonl")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await titles.run(indexer, db, homes: homes, t3: nil, walked: true, rest: 0)
        }
        _ = await cancelled.value
        #expect(titles.passes == 2)
        let changed = await titles.run(indexer, db, homes: homes, t3: nil, walked: false, rest: 0)
        #expect(changed == 1 && titles.passes == 3)
        #expect(try await db.reading { try RunTitles.find(["c1"], $0) } == ["c1": "Fold the net"])
    }
}
