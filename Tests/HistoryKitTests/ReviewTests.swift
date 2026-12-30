import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// One test for each fault a reader of the code found. All chats are made up.
@Suite struct ReviewTests {
    @Test func aStartingFolderThatLeadsToLoginsIsNotEntered() async throws {
        let m = try await UsageMac(), line = Data((reply("1", "2026-05-01T10:00:00Z") + "\n").utf8), fm = FileManager.default
        let real = m.folder.appending(path: "secrets"), inside = real.appending(path: "chats"), link = m.folder.appending(path: "sessions")
        try fm.createDirectory(at: inside, withIntermediateDirectories: true); for d in [real, inside] { try line.write(to: d.appending(path: "a.jsonl")) }
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let e = HistoryEngine(m.context, roots: [link, inside], usage: [link, inside].map { UsageRoot(url: $0, folder: "claude:default") }, home: m.home, rest: 0); _ = await e.index(deadline: 20)
        #expect(try await m.report().total.requests == 0); #expect(try await m.engine.runs(from: .distantPast, limit: 9).isEmpty); #expect(try await m.report().coverage.macs.first?.notRead == 2)
        // The folder was fine when it was listed and leads elsewhere when it is opened.
        #expect(throws: (any Error).self) { try TranscriptReader(TranscriptFile(url: link.appending(path: "a.jsonl"), size: 9, modified: 0)) }
    }
    @Test func aMissingFieldIsNotLookedForBeforeTheLine() {
        // The byte in front of the line is a brace, as it may be when lines follow each other in one buffer.
        let all = Array(#"{{"type":"session_meta","payload":{"id":"c"}}"#.utf8)
        all.withUnsafeBufferPointer { q in let b = UsageBytes(p: q.baseAddress! + 1, end: q.count - 1)
            #expect(!b.isObject(-1)); #expect(!b.each(-1) { _, _, _ in }); #expect(b.isObject(0) && b.isWhole()); #expect(!b.isObject(b.end))
        }
    }
    @Test(arguments: [#"{"offset":-1,"skipping":false,"state":{"fast":false,"records":false,"forked":false,"tool":"codex"}}"#, #"{"offset":0,"skipping":false,"state":{"fast":false,"records":true,"forked":false,"tool":"codex","total":[],"last":[1]}}"#, #"{"offset":0,"skipping":false,"state":{"fast":false,"records":true,"forked":false,"tool":"codex","total":[9223372036854775807,0,0,0,0]}}"#, "rubbish"])
    func aDamagedSavedPositionStartsTheFileAgain(_ mark: String) async throws {
        let m = try await UsageMac(); try m.write([meta("c1", "2026-05-01T10:00:00Z"), #"{"timestamp":"2026-05-01T10:00:01Z","type":"event_msg","payload":{"type":"token_count","info":null}}"#, record("resp_1", "2026-05-01T10:00:05Z", [100, 0, 0, 10, 0])])
        let f = m.chats.appending(path: "a.jsonl"); try await m.engine.usageCounter().prepare(); try await m.context.db.run("INSERT INTO usage_file VALUES(?,-1,0,?)", [.text(f.path), .blob(Data(mark.utf8))])
        #expect(try await m.total() == UsageTokens(newInput: 100, output: 10)); #expect(try await m.report().total.requests == 1)
    }
    @Test(arguments: [false, true]) func aCopiedChatIsNotThisMacsWork(_ numbersFirst: Bool) async throws {
        let a = try await UsageMac("a", home: "/Users/made-up-a"), b = try await UsageMac("b", home: "/Users/made-up-b"), lines = (0..<7).map { reply("\($0)", "2026-05-01T10:1\($0):00Z", new: 0, out: 10, cwd: "/Users/made-up-a/Park") }; try a.write(lines); try await a.count()
        if numbersFirst { try await a.send(to: b); try await b.count() }
        try b.write(lines); _ = await b.engine.index(deadline: 60); try await a.send(to: b); try await b.send(to: a); for m in [a, b] { _ = await m.engine.index(deadline: 60) }
        for (m, own) in [(a, 70), (b, 0)] {
            for many in [0, 60_000] {          // both ways to read the requests
                let page = try await m.engine.runPage(from: at("2026-05-01T00:00:00Z"), after: nil, limit: 9, many: many); #expect(page.outputTokens == own && page.copied == 70 - own, "on \(m.id), \(many)")
                let late = try await m.engine.runPage(from: at("2026-05-01T10:13:00Z"), after: nil, limit: 9, many: many); #expect(late.outputTokens == own * 4 / 7 && late.copied == (70 - own) * 4 / 7, "on \(m.id), \(many)")
            }
            #expect(try await m.engine.week(ending: at("2026-05-02T00:00:00Z")).tokensOut == own, "on \(m.id)"); #expect(try await m.report().total.tokens.output == 70)
            #expect(try await m.context.db.points("tokens/claude", from: at("2026-05-01T10:00:00Z"), to: at("2026-05-01T10:30:00Z")).compactMap(\.value).reduce(0, +) == Double(own), "the graph on \(m.id)")
        }
    }
    @Test func whatLooksLikeALoginIsNotKeptWithTheCounts() async throws {
        let m = try await UsageMac(), bad = "password=fixture"
        try m.write([meta("c1", "2026-05-01T10:00:00Z").replacingOccurrences(of: "\"cwd\":\"/work/Brook\"", with: "\"originator\":\"\(bad)\",\"cwd\":\"/work/\(bad)\""), record("resp_1", "2026-05-01T10:00:05Z", [20, 0, 0, 10, 0])], "c.jsonl")
        try m.write([reply("1", "2026-05-01T10:00:00Z", cwd: "/work/\(bad)").replacingOccurrences(of: "\"requestId\"", with: "\"entrypoint\":\"\(bad)\",\"requestId\"")])
        _ = await m.engine.index(deadline: 20); #expect(try await m.report().total.requests == 2)
        let marks = try await m.context.db.run("SELECT mark FROM usage_file").compactMap { r -> String? in if case .blob(let d) = r["mark"] { String(decoding: d, as: UTF8.self) } else { nil } }
        #expect(marks.count == 2 && !marks.contains { $0.contains("fixture") }); #expect(try await m.context.db.run("SELECT 1 x FROM usage_run WHERE origin IS NOT NULL").isEmpty)
        #expect(try await m.engine.runPage(from: .distantPast, after: nil, limit: 9).runs.allSatisfy { $0.startedFrom == nil })
    }
    @Test(arguments: ["{", "\n", "not a chat line\n", "{\"note\":1}\n"]) func theToolIsKnownFromAWholeLineAndNotGuessed(_ before: String) async throws {
        let m = try await UsageMac(folderName: "codex:default"); try m.write([before], end: ""); #expect(try await m.total().total == 0)
        try m.append((before == "{" ? String(meta("c1", "2026-05-01T10:00:00Z").dropFirst()) : meta("c1", "2026-05-01T10:00:00Z")) + "\n" + record("resp_1", "2026-05-01T10:00:05Z", [20, 0, 0, 10, 0]) + "\n")
        let again = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "codex:default")], home: m.home, rest: 0)
        try await again.usageCounter().count(again.countedRoots(), until: .infinity, rest: 0); let t = try await m.report().total; #expect(t.requests == 1 && t.tokens.output == 10)
    }
    @Test func aReplacedFileOfTheSameLengthIsReadAgain() async throws {
        let m = try await UsageMac(), end = said(String(repeating: "x", count: 650)), day = at("2026-05-01T12:00:00Z")
        try m.write([reply("1", "2026-05-01T10:00:00Z", out: 5), end]); try m.date("a.jsonl", day); #expect(try await m.total().output == 5)
        try m.write([reply("2", "2026-05-01T10:00:00Z", out: 6), end]); try m.date("a.jsonl", day + 60); #expect(try await m.total().output == 11)
        let c = await m.engine.usageCounter(), before = await c.bytesRead; try await m.count(); #expect(await c.bytesRead == before)
    }
    @Test func aLongCompressedFileGoesOnWhereItStopped() async throws {
        let m = try await UsageMac(), z = m.chats.appending(path: "a.jsonl.zst")
        var data = Data()
        // Seven full RLE blocks followed by a newline, in a frame without a declared size.
        var padding = Data([0x28,0xb5,0x2f,0xfd,0,56])
        for _ in 0..<7 { padding.append(contentsOf: [2,0,16,32]) }
        padding.append(contentsOf: [9,0,0,10])
        for i in 0..<6 {
            data.append(PackedChatTests.frame(reply("\(i)", "2026-05-01T10:0\(i):00Z", out: 1) + "\n"))
            data.append(padding)
        }
        try data.write(to: z); try m.date("a.jsonl.zst", at("2026-05-01T10:06:00Z"))
        try m.write([reply("older", "2026-05-01T09:00:00Z", out: 7)], "b.jsonl")
        try m.date("b.jsonl", at("2026-05-01T09:01:00Z"))
        let c = await m.engine.usageCounter(), roots = await m.engine.countedRoots()
        var previous: Int64 = 0, finished = false
        for pass in 0..<12 {
            let end = ProcessInfo.processInfo.systemUptime + 20
            _ = try await c.count(roots, until: end, rest: 0, past: false, atMostBytes: 1 << 20)
            let saved = try await m.context.db.run("SELECT size,json_extract(CAST(mark AS TEXT),'$.offset') pos FROM usage_file WHERE path=?", [.text(z.path)]).first
            let position = try #require(saved?["pos"]?.int)
            if pass == 1 { #expect(try await m.report().total.tokens.output >= 8) }
            if saved?["size"]?.int == Int64(data.count) { finished = true; break }
            #expect(position > previous); previous = position
        }
        #expect(finished)
        #expect(await c.packedReplayBytes == 0)
        #expect(try await m.report().total.tokens.output == 13)
    }
    @Test func aPromptCutInHalfIsReadAgainWhenItIsWhole() async throws {
        let f = try Fixture(), long = #"{"pad":""# + String(repeating: "word ", count: 120) + #"","type":"user","uuid":"p2","sessionId":"s","turnOrigin":"human","timestamp":"2025-01-01T00:20:00Z","message":{"role":"user","content":"Listen for the thrush"}}"#
        try f.write(assistant(1) + long.prefix(550)); #expect(await f.index() == 1); #expect(try await f.find("thrush").isEmpty)
        try f.append(String(long.dropFirst(550))); #expect(await HistoryEngine(f.context, roots: [f.directory], rest: 0).index(deadline: 60) == 1)
        #expect(try await f.find("thrush").count == 1); #expect(try await f.week().ownerPrompts == 1)
    }
    @Test func spacesInALineChangeNothing() async throws {
        func spaced(_ s: String) -> String { s.replacingOccurrences(of: "\":", with: "\" : ") }
        let m = try await UsageMac(); try m.write([spaced(reply("1", "2026-05-01T10:00:00Z", out: 5)), spaced(reply("2", "2026-05-01T10:01:00Z", out: 6))]); try m.write([spaced(#"{"type":"PLANNER_RESPONSE","step_index":4,"created_at":"2026-05-01T10:00:00Z","model":"sky","input_tokens":8,"output_tokens":3}"#)], "x/.system_generated/logs/transcript.jsonl")
        #expect(try await m.total().output == 14)
        let f = try Fixture(); try f.write(assistant(1) + spaced(prompt.replacingOccurrences(of: "\"uuid\"", with: "\"pad\":\"" + String(repeating: "word ", count: 120) + "\",\"uuid\""))); #expect(await f.index() == 1); #expect(try await f.find("orchard").count == 1)
    }
    @Test func aDamagedLineCannotRaiseACount() async throws {
        let m = try await UsageMac(), wrong = reply("1", "2026-05-01T10:00:00Z", out: 99), right = reply("1", "2026-05-01T10:00:00Z", out: 3)
        try m.write([wrong + "junk", wrong.replacingOccurrences(of: "\"output_tokens\":99,", with: "\"output_tokens\":99,?,"), wrong + wrong, right, reply("2", "2026-05-01T10:01:00Z", out: 4)])
        #expect(try await m.total().output == 7); #expect(try await m.report().total.requests == 2)
    }
    @Test func aChildStartsFromItsParentsTotalAndDoesNotPayForIt() async throws {
        // As Codex writes it: no copied header, and the parent's total in the first moment. The child's own first reply comes seconds later.
        let m = try await UsageMac(); try m.write([meta("c9", "2026-05-01T10:00:00Z", session: "c1", parent: "c1"), total("2026-05-01T10:00:00Z", [9000, 0, 0, 900, 0], last: [500, 0, 0, 50, 0]), turn("2026-05-01T10:00:01Z"),
                     total("2026-05-01T10:00:03Z", [9030, 0, 0, 903, 0], last: [30, 0, 0, 3, 0]), record("resp_1", "2026-05-01T10:01:00Z", [20, 0, 0, 2, 0], thread: "c9"), total("2026-05-01T10:01:00Z", [9050, 0, 0, 905, 0], last: [20, 0, 0, 2, 0])])
        #expect(try await m.total() == UsageTokens(newInput: 50, output: 5)); #expect(try await m.report().total.requests == 2)
    }
    @Test(arguments: [false, true]) func aCacheWriteIsForOneLengthOfTimeOnly(_ swapped: Bool) async throws {
        let split = reply("1", "2026-05-01T10:00:00Z", new: 0, w1: 100, out: 1), plain = split.replacingOccurrences(of: #""cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":100},"#, with: ""); #expect(plain != split)
        let two = swapped ? [split, plain] : [plain, split], want = UsageTokens(cacheWrite1h: 100, output: 1)
        let m = try await UsageMac(); try m.write(two); #expect(try await m.total() == want, "in one block")
        let n = try await UsageMac("two"); try n.write([two[0]]); try await n.count(); try n.append(two[1] + "\n"); #expect(try await n.total() == want, "one after the other")
        let a = try await UsageMac("a"), b = try await UsageMac("b"); try a.write([two[0]]); try b.write([two[1]]); try await a.count(); try await b.count(); try await a.send(to: b); #expect(try await b.report().total.tokens == want, "from another Mac")
    }
    @Test func aTurnInAnotherFolderOrAtAnotherSpeedIsKeptApart() async throws {
        func set(_ t: String, _ tier: String) -> String { #"{"timestamp":"\#(t)","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{\#(tier)"model":"mint"}}}"# }
        func go(_ t: String, _ f: String) -> String { turn(t).replacingOccurrences(of: #""model""#, with: #""cwd":"/work/\#(f)","model""#) }
        let m = try await UsageMac(); try m.write([meta("c1", "2026-05-01T10:00:00Z"), set("2026-05-01T10:00:00Z", #""service_tier":"priority","#), go("2026-05-01T10:00:01Z", "Old"), record("resp_1", "2026-05-01T10:00:05Z", [10, 0, 0, 1, 0])]); try await m.count()
        try m.append([set("2026-05-01T11:00:00Z", ""), go("2026-05-01T11:00:01Z", "New"), record("resp_2", "2026-05-01T11:00:05Z", [20, 0, 0, 2, 0])].joined(separator: "\n") + "\n"); try await m.count()
        let r = try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .project, zone: "UTC"), prices: FakePrices(models: ["mint": [(at("2026-01-01T00:00:00Z"), [1, 1, 1, 1, 1])]], step: nil))
        #expect(r.rows.map(\.id) == ["New", "Old"] && r.rows.map(\.figures.tokens.total) == [22, 11]); #expect(r.total.cost.fast == 11)
    }
    @Test(arguments: [false, true]) func theModelThatAnsweredNamesTheRunAndNotTheOneThatAdvised(_ adviceLast: Bool) async throws {
        let m = try await UsageMac(), store = await m.engine.usageCounter().store; try await m.engine.usageCounter().prepare()
        let line = reply("1", "2026-05-01T10:00:00Z", more: #","iterations":[{"type":"advisor_message","model":"opal","input_tokens":400,"output_tokens":60}]"#).replacingOccurrences(of: #""requestId""#, with: #""requestedModel":"amber","effort":"high","requestId""#)
        var p = UsageParser(state: UsageState(tool: .claude), path: "/work/a.jsonl", places: UsagePlaces()); Array(line.utf8).withUnsafeBufferPointer { p.line(UsageBytes(p: $0.baseAddress!, end: $0.count)) }
        let own = p.items.values.filter { $0.model == "amber" }, advice = p.items.values.filter { $0.model == "opal" }; #expect(own.count == 1 && advice.count == 1)
        for i in adviceLast ? own + advice : advice + own { try await store.save([.init(items: [i], folder: "claude:default")], [], me: "one", signIns: .init()) }
        let r = try await m.context.db.run("SELECT model,asked,effort FROM usage_run"); #expect(r.count == 1 && r[0]["model"]?.string == "amber" && r[0]["asked"]?.string == "amber" && r[0]["effort"]?.string == "high")
    }
    @Test func aReplyJustBeforeMidnightStaysOnItsDay() throws {
        func time(_ s: String) -> Double? { Array("\"\(s)\"".utf8).withUnsafeBufferPointer { UsageBytes(p: $0.baseAddress!, end: $0.count).time(0, $0.count) } }
        let day = at("2026-10-07T00:00:00Z").timeIntervalSince1970
        for s in ["2026-10-06T23:59:59.999600Z", "2026-10-06T23:59:59.9999999Z", "2026-10-07T05:29:59.999600+05:30", "2026-10-06T19:59:59.9996-04:00"] { #expect(time(s) == day - 1 + 999.0 / 1000, "\(s)") }
        #expect(time("2026-10-07T00:00:00Z") == day && time("2026-10-07T05:30:00+05:30") == day && time("2026-10-07T00:00:00.5Z") == day + 0.5 && time("2026-10-07T00:00:00.123Z") == day + 0.123)
        for s in ["", "soon", "2026-13-07T00:00:00Z", "2026-10-07T00:00:00", "2026-10-07T00:00:00.12345"] { #expect(time(s) == nil, "\(s)") }
    }
    @Test func aReplyExactlyBetweenTwoWeeksIsInTheSecond() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-08T00:00:00Z", out: 30)]); _ = await m.engine.index(deadline: 60)
        let a = try await m.engine.week(ending: at("2026-05-08T00:00:00Z")), b = try await m.engine.week(ending: at("2026-05-15T00:00:00Z")); #expect(a.tokensOut == 0 && b.tokensOut == 30); #expect(a.runs == 0 && b.runs == 1)
    }
    @Test func figuresThatCouldNotBeRefreshedAreNotCalledLive() async throws {
        let m = try await UsageMac(); #expect(try await m.report(now: Date()).coverage.macs.first?.state == .unknown); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count()
        #expect(try await m.report(now: Date()).coverage.macs.first?.state == .live); #expect(try await m.report(now: Date().addingTimeInterval(3600)).coverage.macs.first?.state == .lastKnown)
        #expect(try await m.report(now: Date().addingTimeInterval(-3600)).coverage.macs.first?.state == .lastKnown, "counted before the clock was put back")
    }
    @Test func aFileThatCannotBeReadLeavesAGapUntilItCan() async throws {
        let m = try await UsageMac(), day = at("2026-05-02T12:00:00Z"), f = m.chats.appending(path: "a.jsonl").path; func days(_ now: Date = Date()) async throws -> UsageReport { try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-05T00:00:00Z"), by: .day, zone: "UTC"), now: now) }
        try m.write([reply("1", "2026-05-01T10:00:00Z")]); try m.date("a.jsonl", day); try m.write([reply("2", "2026-05-04T10:00:00Z")], "b.jsonl"); try m.date("b.jsonl", day + 2 * 86400)
        chmod(f, 0); try await m.count(); var r = try await days(), mac = try #require(r.coverage.macs.first)
        #expect(!mac.complete && mac.failed == 1 && mac.notRead == 1 && mac.from == day && mac.filesLeft == 0); #expect(r.bars.map(\.counted) == [false, false, true, true] && r.previous == nil)
        chmod(f, 0o600); try await m.count(); r = try await days(); mac = r.coverage.macs[0]; #expect(mac.complete && mac.failed == 0 && r.total.requests == 2 && r.bars.allSatisfy(\.counted))
        // The folder itself cannot be opened: what is missing could be from any day.
        try m.write([reply("3", "2026-05-03T10:00:00Z")], "in/c.jsonl"); chmod(m.chats.appending(path: "in").path, 0); try await m.count(); r = try await days(); chmod(m.chats.appending(path: "in").path, 0o700)
        #expect(!r.coverage.macs[0].complete && r.bars.allSatisfy { !$0.counted })
    }
    @Test func newChatsNotYetReadDoNotCallTheOldOnesUnread() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); let c = await m.engine.usageCounter(), roots = await m.engine.countedRoots()
        try m.write([reply("2", "2026-05-02T10:00:00Z")], "b.jsonl"); _ = try await c.count(roots, until: .infinity, rest: 0, atMost: 0)
        let mac = try #require(try await m.report(now: Date()).coverage.macs.first), to = try #require(mac.to); #expect(mac.complete && mac.filesLeft == 1)
        #expect(mac.covers(at("2026-05-01T00:00:00Z"), to, now: Date()) && !mac.covers(to, to + 9000, now: to + 9000), "read up to then, and not after")
    }
    @Test func daysAfterAMacWasLastReachedAreNotCounted() {
        let monday = at("2026-05-04T12:00:00Z"), m = UsageCoverage.Mac(id: "x", title: "X", complete: true, to: monday, state: .lastKnown), now = monday + 2 * 86400
        #expect(m.covers(monday - 86400, monday - 3600, now: now) && !m.covers(monday - 3600, monday + 3600, now: now) && !m.covers(monday + 43200, monday + 86400, now: now))
        #expect(!UsageCoverage.Mac(id: "x", title: "X", complete: true, state: .live).covers(monday, now, now: now)); var live = m; live.state = .live; #expect(live.covers(monday - 60, monday + 600, now: monday + 600))
    }
    @Test func aReplyTooLongToReadStaysMissing() async throws {
        let m = try await UsageMac(), long = reply("9", "2026-05-02T10:00:00Z").replacingOccurrences(of: "say ", with: String(repeating: "x", count: 5 << 20)); try m.write([reply("1", "2026-05-01T10:00:00Z"), long, reply("2", "2026-05-03T10:00:00Z")])
        for _ in 0..<2 { try await m.count(); let mac = try #require(try await m.report(now: Date()).coverage.macs.first); #expect(mac.failed == 1 && !mac.complete) }; #expect(try await m.report().total.requests == 2)
    }
    @Test func aSavingThatIsPartlyUnknownIsNotGivenAsAFigure() async throws {
        let day = at("2026-01-01T00:00:00Z"), prices = FakePrices(models: ["amber": [(day, [10, 1, 20, 40, 50])], "opal": [(day, [2, nil, nil, nil, 10])], "mint": [(day, [10, 1, 20, 40, 50])]], step: nil)
        let a = reply("1", "2026-05-01T10:00:00Z", new: 0, read: 100_000), b = reply("2", "2026-05-02T10:00:00Z", new: 0, read: 100_000, model: "opal"), words = reply("3", "2026-05-03T10:00:00Z", model: "nobody"), c = reply("4", "2026-05-04T10:00:00Z", new: 0, read: 100_000)
        func saved(_ lines: [String]) async throws -> Double? { let m = try await UsageMac(); try m.write(lines); try await m.count(); return try await m.report(prices: prices).total.cost.savedByCache.map { ($0 * 100).rounded() / 100 } }
        #expect(try await saved([a]) == 0.9); #expect(try await saved([a, words]) == 0.9, "words alone save nothing, whoever wrote them"); #expect(try await saved([a, words, c]) == 1.8); #expect(try await saved([a, b]) == nil); #expect(try await saved([a, b, c]) == nil)
        // Codex does not say how long a cache write lasts, so no price fits it.
        let m = try await UsageMac(); try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:00Z"), record("resp_1", "2026-05-01T10:00:05Z", [2400, 1600, 400, 10, 0])]); try await m.count(); let t = try await m.report(prices: prices).total
        #expect(t.tokens.input == 2400 && t.cost.unpriced == 400 && t.cost.priced == 2010 && t.cost.savedByCache == nil)
    }
    @Test func aReportIsTakenFromOneMoment() async throws {
        let m = try await UsageMac(); try await m.engine.usageCounter().prepare(); let q = UsageQuery(.custom, from: at("2025-05-01T00:00:00Z"), by: .chat, zone: "UTC")
        let peer = Task { for i in 1...150 { try await m.engine.addUsage(UsagePage(book: "b", names: ["claude", "amber", "s\(i)"], rows: "\(i) 1777629600000 0 1 -1 2 2 -1 1 0 0 0 0 0 10 0", next: i, more: true, coverage: .init(id: "x", title: "X")), from: "x", now: at("2026-12-01T00:00:00Z")) } }
        var n = 0
        repeat { let r = try await m.report(q); n = r.total.requests; #expect(r.total.chats == n && r.total.tokens.output == n * 10 && r.rows.count + r.rowsLeftOut == n) } while n < 150 && !Task.isCancelled
        try await peer.value; #expect(try await m.report(q).total.chats == 150)
    }
    @Test func oldFiguresStayUntilTheWholeRunIsCountedAgain() async throws {
        let m = try await UsageMac(), db = m.context.db, t = at("2026-05-01T10:00:00Z").timeIntervalSince1970, lines = (1...8).map { reply("\($0)", "2026-05-01T10:0\($0):00Z", new: 0, out: 5) }
        try await db.run("CREATE TABLE history_usage(run TEXT,mid TEXT,tool TEXT,at REAL,hour INTEGER,model TEXT,input INTEGER,output INTEGER,PRIMARY KEY(run,mid))"); try await db.run("INSERT INTO history_usage VALUES('s1','m','claude',?,?,'amber',0,40)", [.real(t + 60), .real(t)])
        try m.write(lines); let c = await m.engine.usageCounter(); try await c.prepare()
        try await db.run("INSERT INTO history_runs(id,path,tool,started,last_seen,title,author) VALUES('s1',?,'claude',?,?,'Made up','owner')", [.text(m.chats.appending(path: "a.jsonl").path), .real(t), .real(t)])
        func figures() async throws -> [Int] {
            let day = at("2026-05-01T00:00:00Z"), p = try await m.engine.runPage(from: day, after: nil, limit: 9), w = try await m.engine.week(ending: at("2026-05-02T00:00:00Z")); try await c.store.sumHours(me: "one")
            return [p.runs.first?.outputTokens ?? -1, p.outputTokens, w.tokensOut, Int(try await db.points("tokens/claude", from: at("2026-05-01T10:00:00Z"), to: at("2026-05-01T10:30:00Z")).compactMap(\.value).reduce(0, +))]
        }
        try await db.run("INSERT OR IGNORE INTO usage_dirty VALUES(?)", [.int(Int64(t))]); #expect(try await figures() == [40, 40, 40, 40], "nothing counted yet")
        // Half of it, as when the time is up inside a long chat.
        let part = lines[..<4].joined(separator: "\n") + "\n", f = TranscriptFile(url: m.chats.appending(path: "a.jsonl"), size: 9999, modified: 1); var parser = UsageParser(state: UsageState(tool: .claude), path: f.url.path, places: UsagePlaces())
        for l in part.split(separator: "\n") { Array(l.utf8).withUnsafeBufferPointer { parser.line(UsageBytes(p: $0.baseAddress!, end: $0.count)) } }
        try await c.store.save([.init(items: Array(parser.items.values), folder: "claude:default")], [.init(file: f, mark: UsageMark(state: parser.state), finished: false)], me: "one", signIns: .init()); #expect(try await figures() == [40, 40, 40, 40], "half counted")
        // The file moves before it is finished, and the text index has not seen the new place yet.
        try FileManager.default.createDirectory(at: m.chats.appending(path: "archive"), withIntermediateDirectories: true); try FileManager.default.moveItem(at: f.url, to: m.chats.appending(path: "archive/a.jsonl"))
        try await m.count(); #expect(try await figures() == [40, 40, 40, 40], "counted in its new place"); _ = await m.engine.index(deadline: 20); #expect(try await figures() == [40, 40, 40, 40], "found there by the text index too")
    }
    @Test func anAccountChangeLooksAtEachRequestOnceAndInPages() async throws {
        let m = try await UsageMac(home: "/work"), db = m.context.db; try await db.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)")
        let day = at("2026-05-02T00:00:00Z").timeIntervalSince1970; try await db.run("INSERT INTO usage_signin VALUES('claude:default','claude/a',?,NULL)", [.real(day)])
        func when(_ i: Int) -> String { Date(timeIntervalSince1970: day + Double(i / 3) - 300).formatted(.iso8601) }      // three at the same second, some before the first sign-in
        for c in 0..<30 { try m.write((0..<200).map { reply("\(c * 200 + $0)", when(c * 200 + $0), new: 0, out: 1, session: "s\(c)") }, "\(c).jsonl"); try await m.engine.noteSession("s\(c)", account: "claude/a", entry: nil, at: Date(timeIntervalSince1970: day + Double(c))) }
        try await m.count(); func rows() async throws -> [String: Int] { Dictionary(uniqueKeysWithValues: try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .account, zone: "UTC")).rows.map { ($0.id, $0.figures.tokens.output) }) }
        let first = try await rows(); #expect(first.values.reduce(0, +) == 6000)
        try await db.run("UPDATE usage_signin SET account='claude/b'"); try await db.run("DELETE FROM usage_session"); try await m.count(); #expect(try await rows() == ["claude/b": 5100, "": 900])
    }
    @Test func aNoticeThatArrivesLateStillMovesItsReplies() async throws {
        let m = try await UsageMac(home: "/work"), db = m.context.db; try await db.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)"); try await db.run("CREATE TABLE usage_account(id TEXT PRIMARY KEY, provider TEXT NOT NULL)")
        try await db.run("INSERT INTO usage_signin VALUES('claude:default','claude/a',?,NULL)", [.real(at("2026-05-01T00:00:00Z").timeIntervalSince1970)]); for a in ["claude/a", "claude/b"] { try await db.run("INSERT INTO usage_account VALUES(?,'claude')", [.text(a)]) }
        func say(_ s: String, _ a: String, _ t: String) async throws { try await m.engine.noteSession(s, account: "claude/" + a, entry: nil, at: at("2026-05-02T10:0\(t)Z")) }
        func whose() async throws -> [String] { try await m.count(); return try await db.run("SELECT a.text t FROM usage_request r JOIN usage_name a ON a.id=r.account ORDER BY r.at").compactMap { $0["t"]?.string.map { String($0.suffix(1)) } } }
        try m.write([reply("1", "2026-05-02T10:00:30Z", session: "x"), reply("2", "2026-05-02T10:01:30Z", session: "x"), reply("3", "2026-05-02T10:02:30Z", session: "x")]); #expect(try await whose() == ["a", "a", "a"])
        try await say("y", "a", "2:00"); #expect(try await whose() == ["a", "a", "a"]); try await say("x", "b", "0:00"); #expect(try await whose() == ["b", "b", "b"], "older than what another session had said by then")
        try await say("x", "a", "0:10"); try await say("x", "a", "2:00"); try await say("x", "b", "1:00"); #expect(try await whose() == ["a", "b", "a"], "in the order they happened, not the order they came")
        let rev = try await db.run("SELECT max(rev) r FROM usage_copy").first?["r"]?.int; try await say("x", "b", "1:00"); #expect(try await whose() == ["a", "b", "a"]); #expect(try await db.run("SELECT max(rev) r FROM usage_copy").first?["r"]?.int == rev)
    }
    @Test func namesOfAnyLengthDoNotFillTheMemory() {
        let p = UsagePlaces(); for i in 0..<40 { #expect(p.label(String(repeating: "word ", count: 20_000) + "\(i)") == nil); #expect(p.look("/work/" + String(repeating: "a", count: 90_000) + "\(i)").project == nil) }
        #expect(p.remembered < 200_000, "the names kept, in bytes")
        let id = String(repeating: "ab-", count: 40); #expect(p.label(id)?.count ?? 0 <= 81); #expect(p.label(id, limit: 160) == id, "a chat id is not cut because a model name was")
    }
    @Test func theNextCommandHoldsNoOutsideText() async throws {
        let m = try await UsageMac(); for i in 0..<5 { try m.write([reply("\(i)", "2026-05-01T10:00:00Z", session: i == 2 ? "two words" : "s\(i); x")], "\(i).jsonl") }
        _ = await m.engine.index(deadline: 20); var ids: [String] = [], after: String?
        for _ in 0..<9 { let p = try await m.engine.runPage(from: .distantPast, after: after, limit: 1); ids += p.runs.map(\.id); after = p.next; if let after { #expect(after.allSatisfy { "0123456789._".contains($0) }) } else { break } }
        #expect(ids.count == 5 && Set(ids).count == 5 && !ids.contains { $0.contains(" ") }); await #expect(throws: Failure.self) { try await m.engine.runPage(from: .distantPast, after: "17_two words", limit: 3) }
    }
    @Test func everyFolderThatIsCountedCanBeSearched() async throws {
        let f = try Fixture(), home = f.directory.appending(path: "home"), extra = f.directory.appending(path: "home/.codex-work/sessions"), claude = f.directory.appending(path: "home/.claude-two/projects/p"); for d in [extra, claude] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try f.write(codex, to: extra.appending(path: "r.jsonl")); try f.write(prompt + assistant(3), to: claude.appending(path: "s.jsonl"))
        let e = HistoryEngine(f.context, home: home, rest: 0); #expect(await e.index(deadline: 60) == 2); #expect(try await e.search("bridge", limit: 9).count == 1); #expect(try await e.search("orchard", limit: 9).count == 1)
        #expect(try await e.runPage(from: .distantPast, after: nil, limit: 9).outputTokens == 13)
    }
    @Test func anEmptyFullTranscriptDoesNotHideTheOther() async throws {
        let m = try await UsageMac(folderName: "antigravity:default"), logs = "id/.system_generated/logs/"; func step(_ i: Int) -> String { #"{"type":"PLANNER_RESPONSE","step_index":\#(i),"created_at":"2026-05-01T10:00:00Z","model":"sky","input_tokens":8,"output_tokens":3,"content":"Beside the pond."}"# }
        try m.write([step(1)], logs + "transcript.jsonl"); try m.write([], logs + "transcript_full.jsonl", end: ""); _ = await m.engine.index(deadline: 20)
        #expect(try await m.report().total.requests == 1); #expect(try await m.engine.search("pond", limit: 9).count == 1)
        try m.write([step(1), step(2)], logs + "transcript_full.jsonl"); _ = await m.engine.index(deadline: 20); #expect(try await m.report().total.requests == 2)
    }
    @Test func aChatThatGoesOnFromAnotherIsItsOwnRun() async throws {
        let f = try Fixture(), old = "0a1b2c3d-0000-4000-8000-00000000000a", new = "0a1b2c3d-0000-4000-8000-00000000000b"
        func chat(_ id: String, _ text: String) -> String { prompt.replacingOccurrences(of: #""sessionId":"s""#, with: "\"sessionId\":\"\(id)\"").replacingOccurrences(of: "orchard", with: text) }
        try f.write(chat(old, "orchard"), to: f.directory.appending(path: old + ".jsonl")); try f.write(chat(old, "orchard") + chat(new, "lagoon"), to: f.directory.appending(path: new + ".jsonl"))
        _ = await f.index(); #expect(Set(try await f.runs().map(\.id)) == [old, new]); #expect(try await f.find("lagoon").count == 1)
    }
    @Test func anOlderCopyIsFoundAgainWhenTheNewerOneBecomesAnotherChat() async throws {
        let f = try Fixture(), a = f.directory.appending(path: "a.jsonl"), b = f.directory.appending(path: "b.jsonl"); func date(_ u: URL, _ n: Double) throws { try FileManager.default.setAttributes([.modificationDate: f.date.addingTimeInterval(n)], ofItemAtPath: u.path) }
        try f.write(codex.replacingOccurrences(of: "bridge", with: "mountain"), to: a); try date(a, 10); try f.write(codex, to: b); try date(b, 20); _ = await f.index(); #expect(try await f.find("mountain").isEmpty)
        try f.write(codex.replacingOccurrences(of: "\"id\":\"c\"", with: "\"id\":\"d\""), to: b); try date(b, 30); _ = await f.index(); _ = await f.index()
        #expect(try await f.find("mountain").count == 1); #expect(try await f.find("bridge").count == 1); #expect(try await f.runs().count == 2); #expect(await f.index() == 0)
    }
    @Test func aRunWithNoFiguresIsNotARunWithNone() async throws {
        let f = try Fixture(); try f.write(prompt); try f.write((prompt + assistant(0)).replacingOccurrences(of: "\"s\"", with: "\"zero\""), to: f.directory.appending(path: "z.jsonl")); #expect(await f.index() == 2)
        #expect(Dictionary(uniqueKeysWithValues: try await f.runs().map { ($0.id, $0.counted) }) == ["s": false, "zero": true])
    }
    @Test func aModelTheReplyNamedBeatsOneThatWasAskedFor() async throws {
        func named(_ l: String, _ m: String) -> String { l.replacingOccurrences(of: #""model":null"#, with: #""model":"\#(m)""#) }
        let m = try await UsageMac(), bare = record("", "2026-05-01T10:01:00Z", [20, 0, 0, 2, 0]), same = record("resp_1", "2026-05-01T10:03:00Z", [30, 0, 0, 3, 0])
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z", model: "asked"), named(bare, "answered"), record("", "2026-05-01T10:02:00Z", [21, 0, 0, 2, 0]), same]); try await m.count()
        func models() async throws -> [String] { try await m.context.db.run("SELECT n.text t,p.bits FROM usage_request r JOIN usage_name n ON n.id=r.model JOIN usage_proof p ON p.key=r.key ORDER BY at").map { "\($0["t"]?.string ?? "") \(($0["bits"]?.int ?? 0) & 4 == 4 ? 1 : 0)" } }
        #expect(try await models() == ["answered 1", "asked 0", "asked 0"])
        // The same reply again, now with its model: in either order the named one stays.
        try m.write([meta("c2", "2026-05-01T11:00:00Z"), named(same, "answered"), same], "b.jsonl"); try await m.count(); #expect(try await models() == ["answered 1", "asked 0", "answered 1"]); #expect(try await m.report().total.requests == 3)
    }
    @Test func firstUsesAreOfAnswersThatRanHere() async throws {
        let m = try await UsageMac("one", home: "/work"); func v(_ l: String, _ n: String) -> String { l.replacingOccurrences(of: #""requestId""#, with: #""version":"\#(n)","requestId""#) }
        try m.write([v(reply("2", "2026-05-02T10:00:00Z", more: #","iterations":[{"type":"advisor_message","model":"opal","input_tokens":400,"output_tokens":60}]"#), "2.0"), v(reply("3", "2026-05-03T10:00:00Z"), "2.0")])
        try m.write([v(reply("9", "2026-05-01T10:00:00Z", session: "far", model: "jade", cwd: "/Users/nobody-here/Park"), "2.0")], "far.jsonl"); try await m.count()
        #expect(try await m.engine.firstUses() == [FirstUse(tool: .claude, model: "amber", version: "2.0", at: at("2026-05-02T10:00:00Z"), reported: true)])
        try m.write([v(reply("1", "2026-04-01T10:00:00Z", session: "old"), "1.0"), v(reply("0", "2026-05-01T10:00:00Z", session: "early"), "2.0")], "late.jsonl"); try await m.count()
        #expect(try await m.engine.firstUses().map { "\($0.version ?? "") \($0.at.formatted(.iso8601))" } == ["1.0 2026-04-01T10:00:00Z", "2.0 2026-05-01T10:00:00Z"])
    }
    /// The same reply seen twice, in either order, in one go or over a restart, or from another Mac.
    @Test func aCorrectionReplacesWhatItCorrects() async throws {
        let start = [meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z", model: "asked")]
        let was = record("r", "2026-05-01T10:01:00Z", [10, 0, 0, 2, 0]), now = record("r", "2026-05-01T10:01:05Z", [10, 4, 0, 2, 0]), less = record("r", "2026-05-01T10:01:09Z", [9, 4, 0, 1, 0])
        func sum(_ m: UsageMac) async throws -> [Int] { let t = try await m.report().total; return [t.requests, t.tokens.newInput, t.tokens.cacheRead, t.tokens.output] }
        for (a, b) in [(was, now), (now, was)] {
            let one = try await UsageMac(); try one.write(start + [a, b]); try await one.count(); #expect(try await sum(one) == [1, 6, 4, 2], "in one go")
            let two = try await UsageMac(); try two.write(start + [a], "a.jsonl"); try await two.count(); try two.write(start + [b], "b.jsonl"); try await two.count(); #expect(try await sum(two) == [1, 6, 4, 2], "a file at a time")
            let page = try await two.engine.usagePage(after: 0, book: nil, limit: 100), far = try await UsageMac("far"); try far.write(start + [a]); try await far.count(); try await far.engine.addUsage(page, from: "one", now: Date()); #expect(try await sum(far) == [1, 6, 4, 2], "from another Mac")
            var old = page; old.proof = nil; try await far.engine.addUsage(old, from: "one", now: Date()); #expect(try await sum(far) == [1, 6, 4, 2], "a version that does not say when it was written settles nothing")
            old.proof = "1 99"; await #expect(throws: (any Error).self) { try await far.engine.addUsage(old, from: "one", now: Date()) }
        }
        let m = try await UsageMac(); try m.write(start + [now]); try await m.count(); let rev = try await m.engine.usagePage(after: 0, book: nil, limit: 9).next
        try m.append(less + "\n"); try await m.count(); #expect(try await sum(m) == [1, 5, 4, 1], "a later, lower figure is right too")
        let next = try await m.engine.usagePage(after: rev, book: try await m.engine.usagePage(after: 0, book: nil, limit: 9).book, limit: 9); #expect(next.rows.split(separator: "\n").count == 1, "and other Macs are told")
    }
    @Test func theFiguresOfOneReplyComeFromOneLine() async throws {
        func line(_ t: String, _ u: String, model: String = "amber", stop: String = "null") -> String { #"{"type":"assistant","requestId":"q","sessionId":"s","timestamp":"\#(t)","message":{"id":"m","model":"\#(model)","stop_reason":\#(stop),"usage":{\#(u)}}}"# }
        let t = "2026-05-01T10:00:00Z"
        for flip in [false, true] {
            // 90,000 written to the cache, first without and then with how long for.
            let m = try await UsageMac(), a = line(t, #""input_tokens":10000,"cache_creation_input_tokens":90000,"output_tokens":5"#, stop: "\"end_turn\""), b = line(t, #""input_tokens":10000,"cache_creation_input_tokens":90000,"cache_creation":{"ephemeral_5m_input_tokens":60000,"ephemeral_1h_input_tokens":30000},"output_tokens":5"#, stop: "\"end_turn\"")
            try m.write(flip ? [b, a] : [a, b]); try await m.count(); var x = try await m.report().total; #expect(x.requests == 1 && x.tokens.newInput == 10000 && x.tokens.cacheWrite5m == 60000 && x.tokens.cacheWrite1h == 30000)
            // A reply that is still being written never beats the finished one, whatever its clock says.
            let n = try await UsageMac(), part = line("2026-05-01T10:00:09Z", #""input_tokens":50,"output_tokens":9"#, model: "asked"), whole = line(t, #""input_tokens":20,"output_tokens":7"#, stop: "\"end_turn\"")
            try n.write(flip ? [whole, part] : [part, whole]); try await n.count(); x = try await n.report().total; #expect(x.tokens.newInput == 20 && x.tokens.output == 7); #expect(try await n.engine.firstUses().map(\.model) == ["amber"])
        }
    }
    /// The helper of 26 December (dffaa77) adds rows by position, so one more column would stop it. It must be able to come back.
    @Test func theVersionBeforeCanStillOpenTheDatabase() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); let db = m.context.db
        let known = ["usage_name": 2, "usage_request": 17, "usage_copy": 7, "usage_session": 4, "usage_hour": 15, "usage_dirty": 1, "usage_run": 7, "usage_file": 4, "usage_peer": 4, "history_files": 5, "history_runs": 11, "history_claims": 3, "history_verdicts": 3, "history_messages": 6]
        for (t, n) in known { #expect(try await db.run("SELECT count(*) n FROM pragma_table_info('\(t)')").first?["n"]?.int == Int64(n), "\(t)") }
        // What it does: it asks for every file again and merges in its own way. Then this version is back.
        try await db.run("DELETE FROM usage_file"); try await db.set("usage_version", "2"); try await db.run("INSERT INTO usage_request VALUES(7,1777629600,1,0,0,1,1,0,0,0,0,5,0,0,0,2,0)")
        let again = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "claude:default")], home: m.home, rest: 0); _ = await again.countUsage(deadline: 60)
        let r = try await again.usage(UsageQuery(.custom, from: at("2026-04-01T00:00:00Z"), zone: "UTC"), prices: nil, macs: [:], now: at("2026-06-01T00:00:00Z")); #expect(r.total.requests == 2); #expect(try await db.run("SELECT 1 x FROM usage_proof WHERE key=7").isEmpty)
    }
    /// An index whose table of runs also has a column called `modified`, in another order. Making a table only when it is missing leaves it as it is.
    @Test func anOlderTableOfRunsIsStillIndexed() async throws {
        let f = try Fixture(), db = f.context.db
        try await db.run("CREATE TABLE history_runs(id TEXT PRIMARY KEY,tool TEXT,path TEXT,project TEXT,title TEXT,started REAL,ended REAL,last_seen REAL,model TEXT,effort TEXT,author TEXT,modified REAL)")
        try await db.run("CREATE TABLE history_verdicts(run TEXT PRIMARY KEY,value TEXT,relay TEXT)"); try await db.run("INSERT INTO history_verdicts VALUES('s','accepted',NULL)")
        try await db.run("INSERT INTO history_runs(id,tool,path,title,started,last_seen,modified) VALUES('s','claude','/gone/s.jsonl','Earlier',1,1,1)")
        try f.write(prompt); _ = await f.index(); #expect(await f.engine.indexFailures == 0); #expect(try await f.find("orchard").count == 1)
        try f.write(prompt.replacingOccurrences(of: #""s""#, with: #""new""#).replacingOccurrences(of: "orchard", with: "windmill"), to: f.directory.appending(path: "new.jsonl")); _ = await f.index()
        let again = HistoryEngine(f.context, roots: [f.directory], rest: 0); _ = await again.index(deadline: 60); #expect(await again.indexFailures == 0); #expect(try await again.search("windmill", limit: 9).count == 1); #expect(try await again.runs(from: .distantPast, limit: 9).filter { $0.id == "new" && $0.tool == "claude" }.count == 1)
        let run = try #require(try await f.runs().first { $0.id == "s" }); #expect(run.tool == "claude" && run.verdict == nil && run.title.contains("orchard"))
        #expect(try await db.run("SELECT value FROM history_verdicts WHERE run='s'").first?["value"]?.string == "accepted")
    }
    @Test func figuresThatMakeNoSenseAreMissingAndSaidSo() async throws {
        let good = reply("1", "2026-05-01T10:00:00Z")
        func one(_ line: String) async throws -> (Int, Int) { let m = try await UsageMac(); try m.write([good, line, good]); try await m.count(); let r = try await m.report(); return (r.total.requests, r.coverage.macs[0].notRead) }
        let claude = { (u: String) in #"{"type":"assistant","requestId":"q","sessionId":"s","timestamp":"2026-05-01T11:00:00Z","message":{"id":"m","model":"amber","stop_reason":"end_turn","usage":{\#(u)}}}"# }
        #expect(try await one(claude(#""input_tokens":5,"output_tokens":2"#)) == (2, 0))
        #expect(try await one(claude(#""input_tokens":-5,"output_tokens":2"#)) == (1, 1)); #expect(try await one(claude(#""input_tokens":5,"output_tokens":"2""#)) == (1, 1))
        #expect(try await one(claude(#""input_tokens":5,"cache_read_input_tokens":null,"output_tokens":2"#)) == (2, 0)); #expect(try await one(String(claude(#""input_tokens":5,"output_tokens":2"#).dropLast(3))) == (1, 1))
        #expect(try await one(claude(#""input_tokens":5,"output_tokens":2"#).replacingOccurrences(of: "05-01T11", with: "02-31T11")) == (1, 1), "31 February is no day")
        func codex(_ u: String) async throws -> (Int, Int) { let m = try await UsageMac(); try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), #"{"timestamp":"2026-05-01T10:01:00Z","type":"token_usage_record","payload":{"response_id":"r","usage":{\#(u)}}}"#]); try await m.count(); let r = try await m.report(); return (r.total.requests, r.coverage.macs[0].notRead) }
        #expect(try await codex(#""input_tokens":5,"output_tokens":2"#) == (1, 0)); #expect(try await codex(#""input_tokens":5,"input_tokens":6"#) == (0, 1), "one of them twice is not both"); #expect(try await codex(#""input_tokens":5,"cached_input_tokens":1.5,"output_tokens":2"#) == (0, 1))
        // Only how the cache writes split.
        let m = try await UsageMac(); try m.write([claude(#""input_tokens":5,"cache_creation":{"ephemeral_5m_input_tokens":3,"ephemeral_1h_input_tokens":4},"output_tokens":2"#)]); #expect(try await m.total() == UsageTokens(newInput: 5, cacheWrite5m: 3, cacheWrite1h: 4, output: 2))
    }
    @Test func daysThatDoNotExistAreNotRead() {
        for s in ["2026-02-31T10:00:00Z", "2026-02-29T10:00:00Z", "2026-04-31T10:00:00Z", "2026-12-20T29:00:00Z", "2026-12-20T10:61:00Z", "2026/12/20T10:00:00Z", "2026-12-20T10.00.00Z", "2026-12-20"] { #expect(UsageBytes.time(s) == nil, "\(s)") }
        #expect(UsageBytes.time("2024-02-29T10:00:00Z") == 1_709_200_800); #expect(UsageBytes.time("2026-12-20T23:59:59.9999Z") == 1_797_811_199.999); #expect(UsageBytes.time("2026-12-21T01:00:00+01:00") == 1_797_811_200)
    }
    @Test func aRequestWrittenDownTwiceDoesNotHideTheNextOne() async throws {
        let m = try await UsageMac(), start = [meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z")], r = record("r", "2026-05-01T10:01:00Z", [10, 0, 0, 2, 0])
        try m.write(start + [r]); try await m.count(); try m.append([r, turn("2026-05-01T10:02:00Z"), total("2026-05-01T10:03:00Z", [25, 0, 0, 5, 0])].joined(separator: "\n") + "\n"); #expect(try await m.total().total == 30)
    }
    @Test func aHelpersOwnLinesAreKnownByTheirNumber() async throws {
        func n(_ i: Int, _ s: String) -> String { #"{"ordinal":\#(i),"# + s.dropFirst() }
        let m = try await UsageMac(), head = meta("d", "2026-05-01T10:00:00Z", session: "c", parent: "c").replacingOccurrences(of: #""cwd""#, with: #""subagent_history_start_ordinal":8,"cwd""#)
        try m.write([n(0, head), n(1, turn("2026-05-01T10:00:00Z")), n(7, total("2026-05-01T10:00:10Z", [10, 0, 0, 2, 0])), n(8, total("2026-05-01T10:00:10.5Z", [14, 0, 0, 3, 0], last: [4, 0, 0, 1, 0]))])
        #expect(try await m.total().total == 5, "ten seconds later is still the parent's, half a second later is its own")
    }
    @Test func aRemovedMacOwesNothingAfterItsLastFigures() async throws {
        let a = try await UsageMac("a"), b = try await UsageMac("b"); try b.write([reply("1", "2026-05-01T10:00:00Z")]); try await b.count(); try await a.count(); try await b.send(to: a)
        func covers(_ from: String, _ to: String, macs: [String: String]) async throws -> Bool { let now = Date().addingTimeInterval(86400 * 40), r = try await a.report(macs: macs, now: now); var mine = r.coverage; mine.macs = mine.macs.filter { $0.id == "b" }; return mine.covers(at(from), at(to), now: now) }
        let year = Calendar.current.component(.year, from: Date()) + 1
        #expect(try await covers("\(year)-06-01T00:00:00Z", "\(year)-06-02T00:00:00Z", macs: [:])); #expect(try await covers("2026-05-01T00:00:00Z", "2026-05-02T00:00:00Z", macs: [:])); #expect(try await !covers("\(year)-06-01T00:00:00Z", "\(year)-06-02T00:00:00Z", macs: ["b": "B"]), "one that is only away does")
        #expect(try await a.report().total.requests == 1, "its figures stay")
    }
    @Test func aRunShowsTheTokensOfThePeriodAndAllItsProjects() async throws {
        let m = try await UsageMac(); try m.write([said("Paint it"), reply("1", "2026-05-01T10:00:00Z", out: 2, cwd: "/work/Zoo"), reply("2", "2026-05-02T10:00:00Z", out: 3, cwd: "/work/Park"), reply("3", "2026-05-02T11:00:00Z", out: 4, cwd: "/work/Park"), reply("4", "2026-05-02T12:00:00Z", out: 5, cwd: "/work/Zoo")]); _ = await m.engine.index(deadline: 60)
        let p = try await m.engine.runPage(from: at("2026-05-02T00:00:00Z"), after: nil, limit: 9); #expect(p.runs.map(\.outputTokens) == [12] && p.outputTokens == 12); #expect(try await m.engine.runs(from: .distantPast, limit: 9).map(\.outputTokens) == [14])
        let none = try await m.engine.runs(from: at("2026-05-02T12:00:00Z").addingTimeInterval(-1), limit: 9); #expect(none.first?.counted == true)
        #expect(try await m.report(UsageQuery(.custom, from: at("2026-05-02T00:00:00Z"), by: .chat, zone: "UTC")).rows.first?.detail == "Park, Zoo"); #expect(try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-02T00:00:00Z"), by: .chat, zone: "UTC")).rows.first?.detail == "Zoo")
    }
    @Test func whatWasTypedWhileTheAgentWorkedIsFound() async throws {
        let f = try Fixture()
        func queued(_ text: String, _ id: String, _ more: String = "", kind: String? = nil) -> String { #"{"type":"attachment","uuid":"\#(id)","sessionId":"s","entrypoint":"claude-desktop","timestamp":"2025-01-01T00:06:00Z","attachment":{"type":"queued_command","commandMode":"prompt","prompt":"\#(text)"\#(kind.map { #","origin":{"kind":"\#($0)"}"# } ?? "")\#(more)}}"# + "\n" }
        let padding = #","pad":""# + String(repeating: "x ", count: 400) + #"""#
        try f.write(prompt + assistant(5) + queued("Add a pond", "q1", padding, kind: "human") + queued("Message from another chat", "q2", kind: "peer") + queued("A note", "q3", #","isMeta":true"#))
        _ = await f.index(); #expect(try await f.find("pond").count == 1); #expect(try await f.find("note").isEmpty); #expect(try await f.week().ownerPrompts == 2)
    }
    @Test func aPromptIsFoundWithoutTheToolsOwnNotes() async throws {
        let f = try Fixture()
        try f.write(#"{"type":"user","uuid":"u","sessionId":"s","entrypoint":"claude-desktop","origin":{"kind":"human"},"timestamp":"2025-01-01T00:05:00Z","message":{"role":"user","content":"<system-reminder>secretive</system-reminder>\nPaint the fence"}}"# + "\n" + #"{"type":"user","uuid":"v","sessionId":"s","entrypoint":"claude-desktop","origin":{"kind":"peer"},"timestamp":"2025-01-01T00:06:00Z","message":{"role":"user","content":"From a colleague"}}"# + "\n")
        _ = await f.index(); #expect(try await f.runs().first?.title == "Paint the fence"); #expect(try await f.find("secretive").isEmpty); #expect(try await f.week().ownerPrompts == 1)
        let g = try Fixture(), folder = g.directory.appending(path: "g/.system_generated/logs"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func ag(_ i: Int, _ t: String) -> String { #"{"step_index":\#(i),"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2025-01-01T00:05:0\#(i)Z","content":"\#(t)"}"# + "\n" }
        try g.write(ag(1, "<USER_REQUEST>\\nBlue door\\n</USER_REQUEST>\\n<ADDITIONAL_METADATA>\\nhidden\\n</ADDITIONAL_METADATA>") + ag(2, "<USER_REQUEST>\\nCut short\\n<ADDITIONAL_METADATA>\\nhidden"), to: folder.appending(path: "transcript.jsonl"))
        _ = await g.index(); #expect(try await g.runs().first?.title == "Blue door"); #expect(try await g.find("hidden").isEmpty); #expect(try await g.find("short").count == 1)
    }
    @Test func aChatHasTheNameItWasGiven() async throws {
        let f = try Fixture(); func title(_ k: String, _ v: String) -> String { #"{"type":"\#(k)-title","sessionId":"s","\#(k)Title":"\#(v)"}"# + "\n" }
        func now() async throws -> String? { _ = await f.index(); return try await f.runs().first?.title }
        try f.write(prompt); #expect(try await now()?.contains("orchard") == true); try f.append(title("ai", "Colour")); #expect(try await now() == "Colour")
        try f.append(title("custom", "Paint")); #expect(try await now() == "Paint"); try f.append(title("custom", "")); #expect(try await now() == "Colour")
        // Codex keeps names in a list beside its chats, and only that list changes with a new name.
        let home = f.directory.appending(path: ".codex"), chats = home.appending(path: "sessions"); try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true); try f.write(codex, to: chats.appending(path: "c.jsonl"))
        let e = HistoryEngine(f.context, roots: [chats], rest: 0); func name(_ n: String) throws { try f.write(#"{"id":"c","thread_name":"Old"}"# + "\n" + #"{"id":"c","thread_name":"\#(n)"}"# + "\n", to: home.appending(path: "session_index.jsonl")) }
        for n in ["Bridge", "Ferry"] { try name(n); _ = await e.index(deadline: 60); #expect(try await e.runs(from: .distantPast, limit: 9).first { $0.id == "c" }?.title == n) }
    }
    @Test func aCodexMessageInAnyFormIsFoundOnce() async throws {
        let head = #"{"ordinal":0,"timestamp":"2025-01-01T00:00:00Z","type":"session_meta","payload":{"id":"p","source":"cli","cwd":"/work/one"}}"#
        func item(_ i: Int, _ who: String, _ t: String) -> String { #"{"ordinal":\#(i),"timestamp":"2025-01-01T00:00:0\#(i)Z","type":"event_msg","payload":{"type":"item_completed","thread_id":"p","turn_id":"t","item":{"type":"\#(who)Message","id":"i\#(i)","phase":\#(who == "User" ? "null" : "\"final_answer\""),"content":[{"type":"\#(who == "User" ? "text" : "Text")","text":"\#(t)"}]}}}"# }
        func raw(_ i: Int, _ role: String, _ t: String) -> String { #"{"ordinal":\#(i),"timestamp":"2025-01-01T00:00:0\#(i)Z","type":"response_item","payload":{"type":"message","role":"\#(role)","phase":\#(role == "user" ? "null" : "\"final_answer\""),"content":[{"type":"input_text","text":"<recommended_plugins>x</recommended_plugins>"},{"type":"input_text","text":"\#(t)"}]}}"# }
        func event(_ i: Int, _ k: String, _ t: String) -> String { #"{"ordinal":\#(i),"timestamp":"2025-01-01T00:00:0\#(i)Z","type":"event_msg","payload":{"type":"\#(k)","message":"\#(t)"}}"# }
        for (lines, prompts, answers) in [([item(1, "User", "Blue"), item(2, "Agent", "Done")], 1, 1), ([raw(1, "user", "Blue"), item(2, "User", "Blue"), event(3, "user_message", "Blue"), item(4, "Agent", "Done")], 1, 1), ([raw(1, "user", "Blue"), item(2, "User", "Blue"), raw(3, "user", "Blue"), item(4, "User", "Blue")], 2, 0)] {
            let f = try Fixture(); try f.write(([head] + lines).joined(separator: "\n") + "\n"); _ = await f.index()
            let n = try await f.context.db.run("SELECT kind,count(*) n FROM history_messages GROUP BY kind"); #expect(n.first { $0["kind"]?.string == "prompt" }?["n"]?.int ?? 0 == prompts); #expect(n.first { $0["kind"]?.string == "answer" }?["n"]?.int ?? 0 == answers); #expect(try await f.runs().first?.title == "Blue")
        }
        // A helper's file: its parent's header and prompt come first, and are not its own.
        let f = try Fixture(), child = #"{"ordinal":0,"timestamp":"2025-01-01T00:00:00Z","type":"session_meta","payload":{"id":"k","session_id":"p","thread_source":"subagent","subagent_history_start_ordinal":3,"source":{"subagent":{}}}}"#
        try f.write([child, head.replacingOccurrences(of: #""ordinal":0"#, with: #""ordinal":1"#), raw(2, "user", "Blue"), raw(3, "user", "Review")].joined(separator: "\n") + "\n"); _ = await f.index(); #expect(try await f.find("Blue").isEmpty); #expect(try await f.find("Review").count == 1); #expect(try await f.week().ownerPrompts == 0)
    }
    @Test func anErrorNoticeIsNobodysAnswer() async throws {
        let f = try Fixture(); try f.write(prompt + #"{"type":"assistant","sessionId":"s","isApiErrorMessage":true,"timestamp":"2025-01-01T00:06:00Z","message":{"id":"e","model":"<synthetic>","stop_reason":"stop_sequence","content":[{"type":"text","text":"Limit reached"}]}}"# + "\n" + assistant(5).replacingOccurrences(of: "end_turn", with: "max_tokens"))
        _ = await f.index(); #expect(try await f.find("reached").isEmpty); #expect(try await f.context.db.run("SELECT 1 x FROM history_messages WHERE kind='answer'").count == 1, "an answer cut short is still one")
    }
    @Test func chatsAreReadAgainWhenTheReaderChanges() async throws {
        let f = try Fixture(); try f.write(prompt); _ = await f.index(); try await f.context.db.run("DELETE FROM history_messages"); _ = await f.index(); #expect(try await f.find("orchard").isEmpty)
        try await f.context.db.set("history_version", "1"); let e = HistoryEngine(f.context, roots: [f.directory], rest: 0); _ = await e.index(deadline: 60); #expect(try await e.search("orchard", limit: 9).count == 1)
    }
    /// The version before had read these chats without looking at their limits, and nothing in them has changed since.
    @Test func afterAnUpgradeARecentLimitIsStillFound() async throws {
        let m = try await UsageMac(), db = m.context.db, now = Date(), stamp = { (d: Date) in d.formatted(.iso8601) }
        let limit = #"{"timestamp":"\#(stamp(now.addingTimeInterval(-60)))","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":20.0,"window_minutes":300,"resets_at":1797800000},"secondary":{"used_percent":95.0,"window_minutes":10080,"resets_at":1798300000}}}}"#
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), record("r", "2026-05-01T10:01:00Z", [10, 0, 0, 2, 0]), limit]); try await m.count(); let before = try await m.report().total.tokens
        try await db.run("DELETE FROM usage_seen_limit"); try await db.run("DELETE FROM usage_proof"); try await db.set("usage_version", "2")
        let e = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "codex:default")], home: m.home, rest: 0); _ = await e.countUsage(deadline: 60)
        #expect(try await db.run("SELECT 1 x FROM usage_seen_limit WHERE body LIKE '%95%'").count == 1); #expect(try await m.report().total.tokens == before)
    }
    @Test func aLimitFromTheFutureIsNotKept() async throws {
        let m = try await UsageMac(), now = Date(), e = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "codex:default")], home: m.home, rest: 0)
        func limit(_ d: Date, _ used: Int, _ more: String = "") -> String { #"{"timestamp":"\#(d.formatted(.iso8601))","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex"\#(more),"primary":{"used_percent":\#(used).0,"window_minutes":300,"resets_at":1797800000}}}}"# }
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), limit(now.addingTimeInterval(-60), 40, #","spend_control_reached":true"#), limit(now.addingTimeInterval(7200), 10)]); _ = await e.countUsage(deadline: 60)
        #expect(try await m.context.db.run("SELECT body FROM usage_seen_limit").map { try JSONDecoder().decode(SeenLimit.self, from: Data($0["body"]!.string!.utf8)) }.map { [$0.primary!.usedPercent == 40, $0.spendControlReached == true] } == [[true, true]])
        for (said, meant) in [("false", false), ("null", nil), ("1", nil)] as [(String, Bool?)] {
            try m.write([meta("c1", "2026-05-01T10:00:00Z"), limit(Date(), 41, #","spend_control_reached":"# + said)]); try await m.context.db.run("DELETE FROM usage_seen_limit"); _ = await e.countUsage(deadline: 60)
            #expect(try await m.context.db.run("SELECT body FROM usage_seen_limit").map { try JSONDecoder().decode(SeenLimit.self, from: Data($0["body"]!.string!.utf8)).spendControlReached } == [meant], "\(said)")
        }
        try await m.context.db.run("INSERT INTO usage_seen_limit VALUES('codex:default','x',1,?,'{}')", [.real(now.timeIntervalSince1970 + 9999)]); try m.append(limit(Date(), 42) + "\n"); _ = await e.countUsage(deadline: 60); #expect(try await m.context.db.run("SELECT 1 x FROM usage_seen_limit WHERE name='x'").isEmpty)
    }
}
