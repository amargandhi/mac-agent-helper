import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// What happens on one Mac and when another one hears of it, by a set clock: nothing waits, and every time in it is one of the helper's own rounds.
/// The one at work counts and joins every five minutes. The other asks for what is new every five minutes, half a round later.
final class TwoMacs {
    let far: UsageMac, near: UsageMac, made: MadeUse, q = 1_777_629_600.0          // a quarter of an hour begins
    private(set) var now = 0.0
    /// What joining there wrote, and what that and taking it in wrote on all Macs.
    private(set) var farPages = 0, pages = 0
    var onHear: (() async throws -> Void)?
    /// Who asks the one at work: at which moment of its round, how long that is, and whether because somebody there looks.
    struct Asks { var mac: UsageMac, at = 150.0, every = 300.0, looks = false }
    private var asks: [Asks]
    private let isTold: Bool; private var key = Int64(0), used: [String: Int] = [:]
    var joined: Int { made.store.joins.joined }

    /// `soon` false: the way before, when a question of another Mac joined nothing. `three`: a third Mac asks too. `looks`: somebody looks at the other Mac all the time.
    init(soon: Bool = true, three: Bool = false, looks: Bool = false) async throws {
        isTold = soon; far = try await UsageMac("one"); near = try await UsageMac("two"); made = try await MadeUse(far); try await near.engine.prepare()
        asks = [looks ? Asks(mac: near, at: 30, every: 60, looks: true) : Asks(mac: near)]; if three { let m = try await UsageMac("three"); try await m.engine.prepare(); asks.append(Asks(mac: m, at: 230)) }
        try await far.context.db.set("usage_book", "book")
    }
    /// A reply of a chat, and how the chat stands with it, as the reader of its file saves both.
    /// `chat`: the one that started it, when it is a sub-agent.
    func say(_ run: String, _ stop: RunStop, account: String = "claude/a", chat: String? = nil) async throws {
        key += 1; used[run, default: 0] += 1; let k = key, t = q + now, n = used[run]!
        try await made.store.change { [made] db in
            try made.add(k, t, run: run, chat: chat, account: account, db)
            try db.run("INSERT INTO history_runs(id,path,tool,started,last_seen) VALUES(?1,?1,'claude',?2,?2) ON CONFLICT(id) DO UPDATE SET last_seen=excluded.last_seen", [.text(run), .real(t)])
            var y = RunTally(); y.run = run; y.whole = true; y.last = t; y.used = n; y.end(stop, t); try made.store.saveTally(y, of: "/made-up/" + run, switched: false, db)
        }
    }
    func pass() async throws {
        let e = far.engine, t = q + now; try await cost(far) { #expect(await !e.joinRuns(nil, deadline: 20, rest: 0, at: t)) }
    }
    /// Goes on to a time, with every round in between.
    func go(to end: Double) async throws {
        while true {
            let count = (now / 300).rounded(.down) * 300 + 300, hears = asks.map { ((now - $0.at) / $0.every).rounded(.down) * $0.every + $0.at + $0.every }
            let next = min(count, hears.min()!); guard next <= end else { break }
            now = next; if now == count { try await pass() }; for (a, at) in zip(asks, hears) where at == now { try await hear(looks: a.looks, by: a.mac) }
        }
        now = end
    }
    /// The other Mac asks. `looks`: because somebody there looks at it.
    func hear(looks: Bool = false, by mac: UsageMac? = nil) async throws {
        let t = q + now, m = mac ?? near, e = far.engine, n = m.engine; if isTold { try await cost(far) { await e.joinForOthers(all: looks, at: t) } }
        try await cost(m) {
            let (book, cursor) = try await n.runNotesCursor(of: "one"), p = try await e.runNotes(after: cursor, book: book, limit: 500)
            try await n.addRunNotes(try Wire.decoder().decode(RunNotePage.self, from: Wire.encoder().encode(p)), from: "one", now: Date(timeIntervalSince1970: t))
        }
        if m === near { try await onHear?() }
    }
    private func cost(_ m: UsageMac, _ f: () async throws -> Void) async throws {
        try await m.context.db.run("PRAGMA wal_checkpoint(TRUNCATE)"); try await f()
        let n = ((try? FileManager.default.attributesOfItem(atPath: m.folder.appending(path: "db.sqlite-wal").path)[.size] as? Int) ?? 0) / 4120; pages += n; if m === far { farPages += n }
    }
    /// Of this whole program, so it says something only for a test that runs alone.
    static func used() -> UInt64 { var i = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &i) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; return i.ri_instructions }
    /// What the other Mac was told of a chat.
    func note(_ run: String) async throws -> RunNote? { try await near.context.db.run("SELECT body FROM run_note WHERE run=(SELECT id FROM usage_name WHERE text=?)", [.text(run)]).first?["body"]?.string.map { try Wire.decoder().decode(RunNote.self, from: Data($0.utf8)) } }
    /// What the other Mac answers somebody who looks at its history.
    func shown(_ run: String) async throws -> RunFact? { var ask = RunQuery(from: Date(timeIntervalSince1970: q - 86400), to: Date(timeIntervalSince1970: q + 86400)); ask.runs = [run]; return try await near.engine.runFacts(ask, .init()).runs.first }
    /// The seconds until something is so, looked at every five seconds.
    func until(_ most: Double = 1500, _ f: (TwoMacs) async throws -> Bool) async throws -> Double? { let from = now; while now - from <= most { if try await f(self) { return now - from }; try await go(to: now + 5) }; return nil }
}

@Suite(.serialized) struct PeerStopTests {
    private static let moments = [905.0, 1010, 1049, 1051, 1100, 1190, 1310]
    /// A chat that works all the time and comes to an end at a moment. How long until the other Mac says so, and how often the chat was joined for it.
    private func late(_ stop: RunStop, at end: Double, soon: Bool) async throws -> (seconds: Double, joins: Int) {
        let t = try await TwoMacs(soon: soon); try await t.say("chat", .open); for s in stride(from: 40.0, to: end, by: 40) { try await t.go(to: s); try await t.say("chat", .open) }
        try await t.go(to: end); try await t.say("chat", stop); let had = t.joined
        let late = try #require(try await t.until { try await $0.note("chat")?.stop == stop }); #expect(try await t.shown("chat")?.stop == stop)
        // Once, and not again with the pass that comes by next. The last one, 21 minutes after the end, is for the readings that come after it.
        try await t.go(to: max(t.now, end + 700)); return (late, t.joined - had)
    }
    @Test(arguments: [RunStop.finished, .error, .interrupted, .limit]) func anotherMacHearsOfAnEndWithItsNextQuestion(_ stop: RunStop) async throws {
        var all: [Double] = [], old: [Double] = []
        for at in Self.moments {
            let new = try await late(stop, at: at, soon: true); all.append(new.seconds); #expect(new.seconds <= 305 && new.joins == 1, "\(stop) at \(at) s: \(new)")
            old.append(try await late(stop, at: at, soon: false).seconds)
        }
        print("PEER \(stop.rawValue): before \(Int(old.reduce(0, +) / 7)) s on average and \(Int(old.max()!)) s at most, now \(Int(all.reduce(0, +) / 7)) and \(Int(all.max()!))")
    }
    /// Somebody over there looks, and is told every minute.
    @Test func whoLooksHearsOfAnEndWithinAMinuteAndOfWorkWithinSix() async throws {
        var ends = 0.0, ages = 0.0
        for end in Self.moments {
            let t = try await TwoMacs(); var said = 0.0, n = 0
            func look() async throws { try await t.hear(looks: true); let k = try #require(try await t.note("chat")?.tools?.used); ages = max(ages, t.now - Double(k - 1) * 20) }
            for s in stride(from: 0.0, to: end, by: 20) { try await t.go(to: s); try await t.say("chat", .open); said = s; n += 1; if n % 3 == 0 { try await look() } }
            try await t.go(to: end); try await t.say("chat", .finished); _ = said
            while try await t.note("chat")?.stop != .finished { try await t.go(to: t.now + 60); try await t.hear(looks: true) }; ends = max(ends, t.now - end)
        }
        #expect(ends <= 60 && ages <= 380, "\(ends) s, \(ages) s"); print("PEER somebody looks: an end after \(Int(ends)) s at most, turns and load at most \(Int(ages)) s old")
    }
    @Test func aChatThatGoesOnIsJoinedNoMoreOften() async throws {
        var joins: [Int] = []
        for soon in [false, true] { let t = try await TwoMacs(soon: soon); for s in stride(from: 0.0, to: 7200, by: 40) { try await t.go(to: s); for i in 0..<4 { try await t.say("chat\(i)", .open) } }; joins.append(t.joined) }
        #expect(joins[0] == joins[1] && joins[1] <= 4 * 9, "\(joins)")
    }
    @Test func severalThatEndTogetherAreOneJoiningAndOneThatGoesOnAtOnceIsNone() async throws {
        let t = try await TwoMacs(); try await t.go(to: 200); for i in 0..<6 { try await t.say("sub\(i)", .open) }; try await t.go(to: 310); #expect(t.joined == 6)
        for i in 0..<6 { try await t.go(to: 320 + Double(i) * 2); try await t.say("sub\(i)", .finished) }
        try await t.say("busy", .open); try await t.go(to: 440); #expect(t.joined == 6, "nothing while nobody asks"); try await t.go(to: 460); #expect(t.joined == 13, "with the one that is new"); for i in 0..<6 { let n = try await t.far.context.db.run("SELECT json_extract(body,'$.stop') s FROM run_note WHERE run=(SELECT id FROM usage_name WHERE text=?)", [.text("sub\(i)")]).first; #expect(n?["s"]?.string == "finished") }
        try await t.go(to: 700); let had = t.joined
        // Asked again within seconds: nobody is told of that end.
        try await t.say("busy", .finished); try await t.go(to: 708); try await t.say("busy", .open); try await t.go(to: 760); #expect(t.joined == had)
    }
    /// A chat that ends and goes on all the time is told as it stands with each question, and not each time it ends.
    @Test func endsThatFollowEachOtherAreToldOnceForEachQuestion() async throws {
        let t = try await TwoMacs(); var stands = RunStop.open, asked = 0
        t.onHear = { asked += 1; let n = try await t.note("chat"); #expect(n?.stop == stands, "at \(t.now) s") }
        for (i, s) in stride(from: 0.0, to: 3600, by: 35).enumerated() { try await t.go(to: s); stands = i % 2 == 0 ? .open : .finished; try await t.say("chat", stands) }
        #expect(asked == 12 && t.joined <= asked + 5, "\(t.joined) for 103 ends and beginnings"); t.onHear = nil
    }
    @Test func aChatThatGoesOnAfterItsEndIsSaidToGoOn() async throws {
        let t = try await TwoMacs(); try await t.say("chat", .open); try await t.go(to: 400); try await t.say("chat", .finished); try await t.go(to: 460); #expect(try await t.note("chat")?.stop == .finished)
        try await t.go(to: 470); try await t.say("chat", .open); for s in stride(from: 500.0, to: 1080, by: 40) { try await t.go(to: s); try await t.say("chat", .open) }
        #expect(try await t.note("chat")?.stop == .open, "with the next question")
    }

    /// Three hours of agents as they are: some work without a pause, two talk with a person, and others start helpers that come and go.
    private func day() -> [(at: Double, run: String, stop: RunStop)] {
        var all: [(at: Double, run: String, stop: RunStop)] = []
        for i in 0..<3 { for s in stride(from: Double(i) * 7, to: 10_800, by: 40) { all.append((s, "long\(i)", .open)) } }
        for i in 0..<2 { for turn in stride(from: 60 + Double(i) * 170, to: 10_000, by: 390 + Double(i) * 45) { for s in stride(from: 0.0, to: 90, by: 15) { all.append((turn + s, "talk\(i)", .open)) }; all.append((turn + 95, "talk\(i)", .finished)) } }
        for g in 0..<16 { for i in 0..<4 { let from = 200 + Double(g) * 610 + Double(i) * 3, n = 8 + (g * 5 + i * 7) % 20; for k in 0..<n { all.append((from + Double(k) * 14, "sub\(g)-\(i)", .open)) }; all.append((from + Double(n) * 14, "sub\(g)-\(i)", i == 3 && g % 5 == 0 ? .error : .finished)) } }
        return all.sorted { ($0.at, $0.run) < ($1.at, $1.run) }
    }
    @Test func aDayOfAgentsBeforeAndNow() async throws {
        var said: [[String]] = [], joins: [Int] = [], worst: [Double] = []
        for soon in [false, true] {
            let t = try await TwoMacs(soon: soon); var waits: [String: Double] = [:], lates: [Double] = []
            t.onHear = { for (run, at) in waits { if let n = try await t.note(run), n.stop != .open, n.stopAt == t.q + at { lates.append(t.now - at); waits[run] = nil } } }
            for e in day() { try await t.go(to: e.at); try await t.say(e.run, e.stop); waits[e.run] = e.stop == .open ? nil : e.at }
            try await t.go(to: 13_000); #expect(waits.isEmpty)
            print("PEER day \(soon ? "now" : "before"): \(t.joined) joins, \(t.farPages) pages there and \(t.pages) on both, \(lates.count) ends heard after \(Int(lates.reduce(0, +) / Double(lates.count))) s on average, \(Int(lates.max()!)) s at most"); joins.append(t.joined); worst.append(lates.max()!)
            // In the end both ways say the same, on both Macs.
            var all: [String] = []; for m in [t.far, t.near] { all += try await m.context.db.run("SELECT n.text||body b FROM run_note r JOIN usage_name n ON n.id=r.run ORDER BY n.text").compactMap { $0["b"]?.string } }
            #expect(all.count == 2 * (5 + 64)); #expect(Array(all[..<69]) == Array(all[69...])); said.append(all)
        }
        #expect(said[0] == said[1]); #expect(worst[1] <= 320 && worst[0] > 500, "\(worst)"); #expect(joins[1] <= joins[0] + joins[0] / 3, "\(joins)")
    }

    /// The same day by who asks. What it costs is printed for the report.
    @Test func aDayWithAThirdMacAndOneWithSomebodyWhoLooks() async throws {
        var joins: [Int] = []
        for (name, three, looks) in [("one asks", false, false), ("two ask", true, false), ("one asks and somebody looks there", false, true)] {
            let t = try await TwoMacs(three: three, looks: looks); for e in day() { try await t.go(to: e.at); try await t.say(e.run, e.stop) }; try await t.go(to: 13_000)
            joins.append(t.joined); print("PEER day, \(name): \(t.joined) joins, \(t.farPages) pages there and \(t.pages) on all")
        }
        #expect(joins[1] <= joins[0] * 3 / 2 && joins[2] <= joins[0] * 3, "\(joins)")
    }

    // MARK: Chats that wait to be joined
    /// Another chat of the account goes on after a stop, and is one that would wait. The stop says it with the next pass, not up to a quarter of an hour later.
    @Test func aStopSaysThatTheAccountWentOnThoughTheChatThatShowsItWaits() async throws {
        let t = try await TwoMacs(); func on() async throws -> Double? { try await t.far.context.db.run("SELECT account_on o FROM limit_stop WHERE run='stopped'").first?["o"]?.double.map { $0 - t.q } }
        for s in stride(from: 0.0, to: 80, by: 20) { try await t.go(to: s); try await t.say("stopped", .open); try await t.say("busy", .open) }
        try await t.go(to: 100); try await t.say("stopped", .limit); try await t.go(to: 280); try await t.say("busy", .open); try await t.go(to: 310); #expect(try await t.far.context.db.run("SELECT 1 x FROM limit_stop").count == 1)
        // Within five minutes of the stop: that had been asked for before it.
        try await t.go(to: 350); try await t.say("busy", .open); try await t.go(to: 380); #expect(try await on() == nil)
        try await t.go(to: 500); try await t.say("busy", .open); let had = t.joined; try await t.go(to: 610); #expect(try await on() == 500); #expect(t.joined == had + 1)
        // Then it waits like any other.
        for s in stride(from: 640.0, to: 1280, by: 40) { try await t.go(to: s); try await t.say("busy", .open) }; #expect(t.joined == had + 2, "once more in the next quarter of an hour, and not at 1200 s")
    }
    @Test func theJobCardSaysThatAChatWentOnThoughItWaits() async throws {
        let t = try await TwoMacs(), db = t.far.context.db; try await t.go(to: 280); try await t.say("chat", .open); try await t.go(to: 310)
        try await db.run("INSERT INTO job_start SELECT n.id,m.id,0,?1,zeroblob(20),NULL,0,?2,?3,NULL,0,8,9,10 FROM usage_name n,usage_name m WHERE n.text='chat' AND m.text='one'", [.real(t.q), .int(JobFlags.looked.rawValue), .real(t.q + 320)])
        var card = try #require(try await t.far.engine.jobCard("chat")); #expect(card.gaps == [])
        try await t.go(to: 560); try await t.say("chat", .open); try await t.go(to: 610); #expect(try await db.run("SELECT 1 x FROM run_dirty").count == 1, "it waits")
        card = try #require(try await t.far.engine.jobCard("chat")); #expect(card.gaps == [.wentOn])
    }
    /// A question about some chats joins those and leaves the others.
    @Test func aQuestionThatNamesItsChatsJoinsNoOthers() async throws {
        let t = try await TwoMacs(); try await t.far.count(); for i in 0..<5 { try await t.say("chat\(i)", .open) }; try await t.go(to: 310); try await t.go(to: 350); for i in 0..<5 { try await t.say("chat\(i)", .open) }
        let had = t.joined; var ask = RunQuery(from: Date(timeIntervalSince1970: t.q - 3600), to: Date(timeIntervalSince1970: t.q + 3600)); ask.runs = ["chat3"]
        let p = try await t.far.engine.runFacts(ask, .init()); #expect(p.runs.map(\.requests) == [2]); #expect(t.joined == had + 1); #expect(p.coverage.macs.first?.complete == true, "what the others lack is not missing here")
        ask.runs = nil; let all = try await t.far.engine.runFacts(ask, .init()); #expect(all.runs.map(\.requests) == Array(repeating: 2, count: 5)); #expect(t.joined == had + 5)
    }
    /// docs/CONTRACT.md: `runs` names a chat as "MAC/RUN" (`RunFact.id`) or only the run. The app, reviews and `before` send the first.
    @Test(arguments: ["", "one/"]) func aChatIsNamedWithItsMacOrWithout(_ mac: String) async throws {
        let t = try await TwoMacs(); try await t.far.count(); try await t.say("chat3", .open); try await t.go(to: 310); try await t.go(to: 350); try await t.say("chat3", .open)
        var ask = RunQuery(from: Date(timeIntervalSince1970: t.q - 3600), to: Date(timeIntervalSince1970: t.q + 3600)); ask.runs = [mac + "chat3"]
        #expect(try await t.far.engine.runFacts(ask, .init()).runs.map(\.requests) == [2])
        // One that no pass has seen yet is there too: a review may rest on it.
        try await t.say("chat9", .open); ask.runs = [mac + "chat9"]; #expect(try await t.far.engine.runFacts(ask, .init()).runs.map(\.requests) == [1])
    }
    /// The card of a chat says how many sub-agents it started. Those that wait are joined for it, here and on a Mac that has only heard of them.
    @Test(arguments: ["", "one/"]) func theSubAgentsOfANamedChatAreAllCounted(_ mac: String) async throws {
        let t = try await TwoMacs(); try await t.far.count(); try await t.say("chat", .open); try await t.go(to: 310); try await t.go(to: 350)
        for s in ["sub1", "sub2"] { try await t.say(s, .open, chat: "chat") }; try await t.say("other", .open); let had = t.joined
        var ask = RunQuery(from: Date(timeIntervalSince1970: t.q - 3600), to: Date(timeIntervalSince1970: t.q + 3600)); ask.runs = [mac + "chat"]
        let p = try await t.far.engine.runFacts(ask, .init()); #expect(p.runs.map(\.subagents) == [2]); #expect(p.coverage.macs.first?.complete == true); #expect(t.joined == had + 2, "and not the other chat")
        try await t.go(to: 460); #expect(try await t.near.engine.runFacts(ask, .init()).runs.map(\.subagents) == [2])
    }
    /// Nothing can be saved, as on a full drive. The others are told the time of the last pass that could be, also within the minute in which nothing has to be saved.
    @Test func whatCouldNotBeSavedIsNotCalledCurrent() async throws {
        let t = try await TwoMacs(), e = t.far.engine; try await t.say("chat", .open); try await t.go(to: 310); let to = try await e.runNotes(after: 0, book: "book", limit: 500).to; #expect(to == Date(timeIntervalSince1970: t.q + 300))
        try await t.far.context.db.run("CREATE TRIGGER full BEFORE INSERT ON kv WHEN NEW.k='run_joined' BEGIN SELECT RAISE(ABORT,'database or disk is full'); END")
        for (at, fails) in [(330.0, false), (900, true), (930, true)] { #expect(await e.joinRuns(nil, deadline: 20, rest: 0, at: t.q + at) == fails); #expect(try await e.runNotes(after: 0, book: "book", limit: 500).to == to, "at \(at) s") }
        // Whoever asks here gets an answer all the same, also about a chat that has gone on and cannot be joined, and then it says that something is missing.
        let ask = RunQuery(from: Date(timeIntervalSince1970: t.q - 3600), to: Date(timeIntervalSince1970: t.q + 3600)); for _ in 0..<2 { #expect(try await e.runFacts(ask, .init()).runs.count == 1) }
        try await t.far.context.db.run("CREATE TRIGGER fuller BEFORE DELETE ON run_dirty BEGIN SELECT RAISE(ABORT,'database or disk is full'); END"); try await t.say("chat", .open)
        for _ in 0..<2 { let p = try await e.runFacts(ask, .init()); #expect(p.runs.map(\.requests) == [1] && p.coverage.macs.first?.complete == false) }
        try await t.far.context.db.run("DROP TRIGGER fuller")
        try await t.far.context.db.run("DROP TRIGGER full"); #expect(await !e.joinRuns(nil, deadline: 20, rest: 0, at: t.q + 960)); #expect(try await e.runNotes(after: 0, book: "book", limit: 500).to == Date(timeIntervalSince1970: t.q + 960))
    }
    /// The requests of a chat are read in the order they lie in, which is that of their keys and not of time. What they add up to is worked out here once more by hand.
    @Test func whatALongChatAddsUpToIsWhatItsRequestsSay() async throws {
        let m = try await UsageMac(), made = try await MadeUse(m), start = 1_777_629_600.0; var seed: UInt64 = 29
        func dice(_ n: UInt64) -> UInt64 { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return (seed >> 33) % n }
        struct One { var key: Int64, at: Double, run: String, account: String, tokens: Int64 }
        let all = (0..<900).map { i in One(key: Int64(dice(1 << 30)) << 10 | Int64(i), at: start + Double(dice(20_000)), run: i % 3 == 0 ? "other" : "long", account: ["", "claude/a", "claude/a", "claude/b"][Int(dice(4))], tokens: Int64(dice(500))) }
        try await made.store.change { db in for r in all { try made.add(r.key, r.at, run: r.run, account: r.account, tokens: r.tokens, db) } }
        let db = m.context.db, names = Dictionary(uniqueKeysWithValues: try await db.run("SELECT id,text FROM usage_name").map { ($0["id"]!.int!, $0["text"]!.string!) }), id = try #require(names.first { $0.value == "long" }?.key)
        let s = try #require(try await made.store.pending([(id, 1)], me: "one").first).sums, own = all.filter { $0.run == "long" }.sorted { ($0.at, $0.key) < ($1.at, $1.key) }
        let want = Dictionary(grouping: own) { "\(Int64($0.at / 900) * 900) \($0.account)" }.map { "\($0.key) \($0.value.count) \($0.value.map(\.tokens).reduce(0, +)) \($0.value.first!.at) \($0.value.last!.at)" }.sorted()
        #expect(s.groups.map { r in "\(r["q"]!.int!) \(names[r["account"]!.int!] ?? "") \(r["requests"]!.int!) \(r["new_input"]!.int!) \(r["first"]!.double!) \(r["last"]!.double!)" }.sorted() == want)
        #expect(s.chat == id && s.mine?.chat == id && s.ran == 2); #expect(abs(s.active - zip(own, own.dropFirst()).map { $1.at - $0.at }.filter { $0 <= 600 }.reduce(0, +)) < 0.001)
        #expect(s.spent?.accounts == ["claude/a", "claude/b"] && s.spent?.from == own.first?.at && s.spent?.to == own.last?.at)
    }
}
