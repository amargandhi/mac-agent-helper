import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct ChatOwnerTests {
    private let a = "11111111-aaaa-4aaa-8aaa-111111111111", b = "33333333-cccc-4ccc-8ccc-333333333333"
    private let org = "22222222-bbbb-4bbb-8bbb-222222222222", email = "sam@example.com"
    private let ten = "2026-05-01T10:00:00Z", eleven = "2026-05-01T11:00:00Z", desktop = "claude-desktop"
    private func id(_ address: String) -> String { "claude/" + Text.shortHash(address + "|" + org) }
    private func owner(_ chat: String, _ who: String) -> String {
        #"{"type":"session-owner","accountUuid":"\#(who)","organizationUuid":"\#(org)","via":"login","sessionId":"\#(chat)"}"#
    }
    private func context(_ chat: String, _ address: String, _ from: String = "t3-code") -> String {
        #"{"attachment":{"type":"session_context","context":{"userEmail":"The user's email address is \#(address). More words follow."}},"type":"attachment","timestamp":"2026-05-01T09:00:00.000Z","entrypoint":"\#(from)","sessionId":"\#(chat)"}"#
    }
    private func credential(_ chat: String, _ who: String? = nil, organisation: String? = nil, agent: String? = nil) -> String {
        let account = who.map { ",\"accountUuid\":\"\($0)\"" } ?? "", run = agent.map { ",\"agentId\":\"\($0)\"" } ?? ""
        return #"{"parentUuid":null,"isSidechain":\#(agent != nil)\#(run),"attachment":{"type":"credential_org","organizationUuid":"\#(organisation ?? org)"\#(account)},"type":"attachment","uuid":"u","timestamp":"2026-05-01T09:00:00.000Z","entrypoint":"claude-desktop","cwd":"/work/Park","sessionId":"\#(chat)","version":"2.1.357"}"#
    }
    private func mac(_ folder: String = "claude:default") async throws -> UsageMac {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        return try await UsageMac(home: base.path, folderName: folder, in: base)
    }
    private func record(_ m: UsageMac, _ who: String, _ chat: String, prior: String = "old") throws {
        let folder = m.folder.appending(path: "Library/Application Support/Claude/claude-code-sessions/\(who)/\(org)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"nested":{"cliSessionId":"nested"},"cliSessionId":"\#(chat)","priorCliSessionIds":["\#(prior)"]}"#.utf8).write(to: folder.appending(path: "local_\(chat).json"))
    }
    private func accounts(_ m: UsageMac, _ chat: String = "s1") async throws -> [String] {
        try await m.context.db.run("SELECT a.text account FROM usage_request r JOIN usage_name a ON a.id=r.account JOIN usage_name c ON c.id=r.chat WHERE c.text=? ORDER BY r.at", [.text(chat)]).compactMap { $0["account"]?.string }
    }
    private func signedIn(_ m: UsageMac) async throws {
        try await m.context.db.run("CREATE TABLE usage_signin(folder TEXT,account TEXT,since REAL,until REAL)")
        try await m.context.db.run("INSERT INTO usage_signin VALUES('claude:default','claude/folder',0,NULL)")
    }

    @Test func desktopAndItsHelpersUseTheChat() async throws {
        let m = try await mac()
        try m.write([owner("link", a), context("link", email)], "link.jsonl")
        try m.write([credential("s1"), reply("1", ten).from(desktop)])
        try m.write([credential("s1", agent: "a7"), reply("2", eleven, agent: "a7").from(desktop)], "s1/subagents/agent-a7.jsonl")
        try m.write([credential("old", a), reply("3", ten, session: "old").from(desktop)], "old.jsonl")
        try m.write([reply("4", ten, session: "nested").from(desktop)], "nested.jsonl")
        try record(m, a, "s1"); try await m.count()
        #expect(try await accounts(m) == [id(email), id(email)])
        #expect(try await accounts(m, "old") == [id(email)])
        #expect(try await accounts(m, "nested") == [""])
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_told WHERE how='record'").count == 2)
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_told WHERE chat='s1' AND how='line'").count == 1)
        let runs = try await m.facts { $0.subagents = true }.runs
        #expect(runs.first { $0.run == "s1" }?.accountFrom == "app-record+org")
        #expect(runs.first { $0.run == "old" }?.accountFrom == "chat")
        for run in ["s1", "a7", "old"] { #expect(runs.first { $0.run == run }?.accountProof == .session) }
    }
    @Test func accountSourcesFollowEachRequest() async throws {
        let m = try await mac()
        try m.write([owner("link", a), context("link", email)], "link.jsonl")
        try record(m, a, "s1", prior: "both")
        try m.write([reply("1", ten).from(desktop)])
        let later = credential("both", a).replacingOccurrences(of: "09:00:00", with: "10:30:00")
        try m.write([reply("2", ten, session: "both").from(desktop), later, reply("3", eleven, session: "both").from(desktop)], "both.jsonl")
        try await m.count()
        let runs = try await m.facts().runs
        #expect(runs.first { $0.run == "s1" }?.accountFrom == "app-record")
        #expect(runs.first { $0.run == "both" }?.accountFrom == "mixed")
        var note = RunNote(run: "s1", provider: .claude)
        for value in ["chat", "mixed", "app-record", "app-record+org", "made-up"] {
            note.accountFrom = value
            let expected = value == "made-up" ? nil : value
            #expect(note.plain.accountFrom == expected && note.checked(Date())?.accountFrom == expected)
        }
    }

    @Test func credentialsAreGoneBeforeParsing() throws {
        let fields = #""credential" : "ZZZZZZ","nested":[{"credential":{"Z":[1,"ZZ"]}},{"credential":77},{"credential":12345}],"text":"\"credential\":ZZ""#
        let line = "{" + fields + "," + String(reply("1", ten).dropFirst())
        var bytes = Array(line.utf8)
        try bytes.withUnsafeMutableBufferPointer { p in
            let b = try #require(UsageBytes.scrub(p.baseAddress!, p.count))
            #expect(b.end == line.utf8.count)
            var parser = UsageParser(state: UsageState(), path: "/made-up/a.jsonl", places: UsagePlaces(home: "/made-up"))
            parser.line(b)
            let item = try #require(parser.items.values.first)
            #expect(item.model == "amber" && item.at == at(ten).timeIntervalSince1970)
            #expect(item.tokens.newInput == 10 && item.tokens.output == 5)
        }
        let clean = String(decoding: bytes, as: UTF8.self)
        #expect(clean.hasPrefix(#"{"credential" : null    ,"nested":[{"credential":null          },{"credential":0 },{"credential":null }],"text":"\"credential\":ZZ""#))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any])
        #expect(json["credential"] is NSNull)
        var broken = Array(#"{"credential":"ZZZ}"#.utf8)
        let skipped = broken.withUnsafeMutableBufferPointer { UsageBytes.scrub($0.baseAddress!, $0.count) == nil }
        #expect(skipped)
    }

    @Test func onlyChangedRegularDesktopRecordsAreRead() async throws {
        let m = try await mac(), fm = FileManager.default
        let root = m.folder.appending(path: "Library/Application Support/Claude/claude-code-sessions"), place = root.appending(path: "\(a)/\(org)")
        try record(m, a, "desk")
        let file = place.appending(path: "local_desk.json")
        try fm.createSymbolicLink(at: place.appending(path: "local_link.json"), withDestinationURL: file)
        try fm.createSymbolicLink(at: root.appending(path: b), withDestinationURL: root.appending(path: a))
        try fm.copyItem(at: file, to: place.appending(path: "other.json"))
        try record(m, "no", "wrong")
        var records = DesktopChats(folder: root)
        let first = records.changes(), second = records.changes()
        #expect(first.map(\.chat).sorted() == ["desk", "old"]); #expect(second.isEmpty)
        try record(m, a, "desk", prior: "changed")
        let next = records.changes(); #expect(next.map(\.chat).sorted() == ["changed", "desk"])
    }
    @Test func aLineWinsBeforeAndAfterTheFolderSignedIn() async throws {
        let m = try await mac()
        try m.write([owner("s1", a), context("s1", email), reply("1", ten).from("t3-code")])
        try await m.count(); #expect(try await accounts(m) == [id(email)])
        try await signedIn(m)
        try m.append([owner("s1", a), credential("s1"), #"{"type":"progress","timestamp":"2026-05-01T10:00:00Z"}"#, owner("s1", b), reply("2", eleven)].joined(separator: "\n") + "\n")
        try await m.count(); #expect(try await accounts(m) == [id(email), ""])
        try m.write([owner("two", b), context("two", "jo@example.com")], "two.jsonl")
        try await m.count(); #expect(try await accounts(m) == [id(email), id("jo@example.com")])
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_told WHERE chat='s1'").count == 2)
    }
    @Test func aDesktopContextAndOtherPeoplesWordsNeverLink() async throws {
        let m = try await mac(); try await signedIn(m)
        try m.write([owner("s1", a), context("s1", email, desktop), context("s1", email), reply("1", ten).from(desktop)])
        let quote = [owner("fake", a), credential("fake", b), context("fake", email)].joined().replacingOccurrences(of: "\"", with: "\\\"")
        try m.write([said(quote), owner("fake", a).replacingOccurrences(of: "session-owner", with: "other"), credential("fake", b).replacingOccurrences(of: "credential_org", with: "other"), reply("2", ten, session: "fake")], "fake.jsonl")
        try m.write([credential("only", a), context("only", email)], "only.jsonl")
        try m.write([owner("two", a), owner("two", b), context("two", email)], "two.jsonl")
        try m.write([owner("bad", a), context("bad", email + " and jo@example.com")], "bad.jsonl")
        try m.write([owner("short", String(a.dropLast())), context("short", email)], "short.jsonl")
        try m.write([owner("split", a)], "split.jsonl")
        try await m.count(); try m.append(context("split", email) + "\n", "split.jsonl"); try await m.count()
        #expect(try await accounts(m) == [""]); #expect(try await accounts(m, "fake") == ["claude/folder"])
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_link").isEmpty)
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_told WHERE chat IN ('fake','short')").isEmpty)
    }
    @Test func disagreementLeavesTheAccountUnknown() async throws {
        let m = try await mac()
        try m.write([owner("link", a), context("link", email)], "link.jsonl")
        try m.write([owner("s1", a), credential("s1", organisation: b), reply("1", ten).from(desktop)])
        try m.write([credential("wrong", organisation: b), reply("2", ten, session: "wrong").from(desktop)], "wrong.jsonl")
        try m.write([reply("3", ten, session: "twice").from(desktop)], "twice.jsonl")
        try record(m, a, "wrong"); try record(m, a, "twice"); try record(m, b, "twice"); try await m.count()
        for chat in ["s1", "wrong", "twice"] { #expect(try await accounts(m, chat) == [""]) }
    }
    @Test func theLineBeatsAHookAndTheHookBeatsTheRecord() async throws {
        let m = try await mac(); try await signedIn(m)
        try m.write([owner("link", a), context("link", email)], "link.jsonl")
        try m.write([credential("s1", a), reply("1", ten).from(desktop)])
        try m.write([reply("2", ten, session: "desk").from(desktop)], "desk.jsonl")
        try record(m, a, "desk")
        try await m.count()
        for chat in ["s1", "desk"] { try await m.engine.noteSession(chat, account: "claude/folder", entry: nil, at: at(ten)) }
        try await m.count()
        #expect(try await accounts(m) == [id(email)])
        #expect(try await accounts(m, "desk") == ["claude/folder"])
    }
    @Test func aShortPassFinishesOneChatAndLeavesTheOthers() async throws {
        let m = try await mac(); try await m.count()
        let store = await m.engine.usageCounter().store
        try await store.change { db in
            try store.saveOwners(["x", "y"].map { ChatOwner(chat: $0, at: 0, who: "w", org: "o") }, [], db)
        }
        let more = try await store.apply(.init(), me: m.id, until: 0)
        #expect(more); #expect(try await m.context.db.run("SELECT 1 x FROM usage_heard").count == 1)
        try await m.count(); #expect(try await m.context.db.run("SELECT 1 x FROM usage_heard").isEmpty)
    }
    @Test func aPairNeedsNineteenChatsInTwenty() async throws {
        let m = try await mac()
        try m.write([credential("s1", a), reply("1", ten).from(desktop)])
        try m.write([owner("first", a), context("first", email)], "first.jsonl")
        try await m.count(); #expect(try await accounts(m) == [id(email)])
        try m.write([owner("other", a), context("other", "jo@example.com")], "other.jsonl")
        try await m.count(); #expect(try await accounts(m) == [""])
        for i in 1...18 { try m.write([owner("s-\(i)", a), context("s-\(i)", email)], "s-\(i).jsonl") }
        try await m.count(); #expect(try await accounts(m) == [id(email)])
    }
    @Test func oldMarksAreReadOnceWithoutRecounting() async throws {
        let m = try await mac(), db = m.context.db
        try m.write([owner("s1", a), context("s1", email), reply("1", ten)])
        let total = try await m.total()
        for sql in ["DROP TABLE usage_told", "DROP TABLE usage_link", "DELETE FROM kv WHERE k='usage_owners'", "UPDATE usage_request SET account=0", "UPDATE usage_copy SET account=0",
                    "UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.who','$.state.org','$.state.lastTime','$.state.contextSeen','$.state.firstWho','$.state.ownersFromStart') AS BLOB)"] { try await db.run(sql) }
        try await db.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<200) INSERT INTO run_again SELECT 'away/'||i,1e11 FROM n")
        let c = UsageCounter(db: db, me: m.id, title: "One", home: m.home), roots = await m.engine.countedRoots()
        _ = try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0)
        #expect(try await accounts(m) == [id(email)]); #expect(try await m.report().total.tokens == total)
        #expect(try await db.run("SELECT 1 x FROM run_again WHERE path NOT LIKE 'away/%' UNION ALL SELECT 1 FROM past_end UNION ALL SELECT 1 FROM usage_heard").isEmpty)
        let bytes = await c.bytesRead, size = try await db.run("SELECT size FROM usage_file").first?["size"]?.int
        #expect(bytes == size)
        let changes = try await db.run("SELECT total_changes() n").first?["n"]?.int
        _ = try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0)
        #expect(await c.bytesRead == bytes); #expect(try await db.run("SELECT total_changes() n").first?["n"]?.int == changes)
    }
    private let one = String(repeating: "4a", count: 32), two = String(repeating: "BF", count: 32), noon = "2026-05-01T12:00:00Z"
    private func api(_ value: String, _ t: String, _ chat: String = "s1") -> String {
        #"{"type":"api-request","account":"\#(value)","timestamp":"\#(t)","sessionId":"\#(chat)","agentId":null}"#
    }
    @Test func onlyRequestsCanBreakTheSignIn() async throws {
        let m = try await mac(), db = m.context.db
        try await signedIn(m)
        try m.write([owner("s1", a), context("s1", email), api(one, ten), reply("1", ten)])
        try await m.count()
        let early = "2026-05-01T10:15:00Z", next = api(two, early)
        try m.append([api(one, ten), next.replacingOccurrences(of: "api-request", with: "api-request-route"),
                      api(String(two.dropFirst()), early), api("Z" + String(two.dropFirst()), early),
                      #"{"type":"progress","nested":\#(next)}"#, next.replacingOccurrences(of: "\"account\"", with: "\"other\""),
                      api(two, "bad"), reply("2", "2026-05-01T10:30:00Z"), api(two, eleven), reply("3", eleven),
                      credential("s1").replacingOccurrences(of: "09:00", with: "11:01"), reply("4", noon),
                      #"{"type":"progress","timestamp":"2026-05-01T18:00:00Z"}"#, owner("s1", a), reply("5", "2026-05-01T13:00:00Z")].joined(separator: "\n") + "\n")
        try await m.count()
        #expect(try await accounts(m) == [id(email), id(email), "", "", id(email)])
        let changes = try await db.run("SELECT at FROM usage_told WHERE who='' AND org=''")
        #expect(changes.compactMap { $0["at"]?.double } == [at(eleven).timeIntervalSince1970])
        #expect(try await db.run("SELECT json_extract(CAST(mark AS TEXT),'$.state.signIn') h FROM usage_file").first?["h"]?.string == Text.shortHash(two))
    }
    @Test func aLaterHookOrTheSameOwnerCanSpeakAgain() async throws {
        let m = try await mac(); try await signedIn(m)
        try m.write([owner("s1", a), context("s1", email), api(one, ten), reply("1", ten), api(two, eleven), reply("2", eleven), reply("3", noon), owner("s1", a), reply("4", "2026-05-01T13:00:00Z")])
        try await m.count(); #expect(try await accounts(m) == [id(email), "", "", id(email)])
        try await m.engine.noteSession("s1", account: "claude/folder", entry: nil, at: at(eleven).addingTimeInterval(30))
        try await m.count(); #expect(try await accounts(m) == [id(email), "", "claude/folder", id(email)])
    }
    @Test func aChangeCancelsTheRecordFolderAndEarlierHook() async throws {
        let m = try await mac(); try await signedIn(m)
        try m.write([owner("link", a), context("link", email)], "link.jsonl")
        try record(m, a, "s1")
        try m.write([api(one, ten), reply("1", ten).from(desktop), api(two, eleven), credential("s1").replacingOccurrences(of: "09:00", with: "11:01"), reply("2", noon).from(desktop)])
        try m.write([api(one, ten, "cli"), api(two, eleven, "cli"), reply("3", noon, session: "cli")], "cli.jsonl")
        try await m.count()
        #expect(try await accounts(m) == [id(email), ""]); #expect(try await accounts(m, "cli") == [""])
        try await m.engine.noteSession("s1", account: "claude/folder", entry: nil, at: at(ten))
        try await m.count(); #expect(try await accounts(m) == ["claude/folder", ""])
        try await m.engine.noteSession("s1", account: "claude/folder", entry: nil, at: at(eleven).addingTimeInterval(30))
        try await m.count(); #expect(try await accounts(m) == ["claude/folder", "claude/folder"])
        try m.append(api(one, "2026-05-01T12:01:00Z") + "\n" + reply("4", "2026-05-01T12:02:00Z") + "\n")
        try await m.count(); #expect(try await accounts(m).last == "")
    }

    /// The mark differs from session to session for one and the same account.
    @Test func aNewSessionInTheSameFileIsNoOtherSignIn() async throws {
        let m = try await mac(), db = m.context.db; try await signedIn(m)
        try m.write([owner("link", a), context("link", email)], "link.jsonl")
        try record(m, a, "s1")
        try m.write([api(one, ten, "old"), api(two, "2026-05-01T10:30:00Z"), reply("1", eleven).from(desktop), api(two, noon), reply("2", noon).from(desktop)])
        try await m.count(); #expect(try await accounts(m) == [id(email), id(email)])
        // Within the new session another mark still counts.
        try m.append(api(one, "2026-05-01T12:30:00Z") + "\n" + reply("3", "2026-05-01T13:00:00Z").from(desktop) + "\n")
        try await m.count(); #expect(try await accounts(m) == [id(email), id(email), ""])
        #expect(try await db.run("SELECT 1 x FROM usage_told WHERE who='' AND org=''").count == 1)
    }
    @Test func whatANewSessionTookAwayComesBackAndARealChangeStays() async throws {
        let m = try await mac(), db = m.context.db; try await signedIn(m)
        try m.write([owner("link", a), context("link", email)], "link.jsonl")
        for chat in ["s1", "s2", "gone"] { try record(m, a, chat, prior: "p-" + chat) }
        try m.write([api(one, ten, "old"), api(two, "2026-05-01T10:30:00Z"), reply("1", eleven).from(desktop)], "s1.jsonl")
        try m.write([api(one, ten, "s2"), reply("2", ten, session: "s2").from(desktop), api(two, eleven, "s2"), reply("3", noon, session: "s2").from(desktop)], "s2.jsonl")
        try await m.count(); let total = try await m.total()
        #expect(try await accounts(m) == [id(email)]); #expect(try await accounts(m, "s2") == [id(email), ""])
        // As an older version left it, with a chat whose file has gone since.
        try await db.run("INSERT INTO usage_told VALUES('s1',?,'','','line'),('gone',1,'','','line')", [.real(at("2026-05-01T10:30:00Z").timeIntervalSince1970)])
        try await db.run("UPDATE usage_copy SET account=0 WHERE key IN (SELECT r.key FROM usage_request r JOIN usage_name n ON n.id=r.chat WHERE n.text='s1')")
        try await db.run("UPDATE usage_request SET account=0 WHERE chat=(SELECT id FROM usage_name WHERE text='s1')")
        try await db.run("DELETE FROM kv WHERE k='usage_sessions'")
        let c = UsageCounter(db: db, me: m.id, title: "One", home: m.home), roots = await m.engine.countedRoots()
        for _ in 0..<2 { _ = try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0) }
        #expect(try await accounts(m) == [id(email)]); #expect(try await accounts(m, "s2") == [id(email), ""])
        #expect(try await db.run("SELECT chat FROM usage_told WHERE who='' AND org='' ORDER BY chat").compactMap { $0["chat"]?.string } == ["gone", "s2"])
        #expect(try await db.run("SELECT 1 x FROM run_again UNION ALL SELECT 1 FROM usage_heard").isEmpty); #expect(try await m.total() == total)
    }

    private func creator(_ chat: String, _ uuid: String, _ scoped: String = "true") -> String {
        #"{"timestamp":"\#(ten)","type":"session_meta","payload":{"id":"\#(chat)","creator_account_id":"\#(uuid)","creator_user_id":"ignored-user","account_scoped":\#(scoped)}}"#
    }
    private func native(_ m: UsageMac, _ uuid: String, _ account: String = "codex/me") async throws {
        let db = m.context.db
        try await db.run("CREATE TABLE IF NOT EXISTS usage_account(id TEXT PRIMARY KEY,provider TEXT,email TEXT)")
        try await db.run("CREATE TABLE IF NOT EXISTS usage_terms(account TEXT PRIMARY KEY,native TEXT,resets TEXT)")
        try await db.run("INSERT INTO usage_account VALUES(?,'codex',?)", [.text(account), .text(email)])
        try await db.run("INSERT INTO usage_terms VALUES(?,?,NULL)", [.text(account), .text(Text.shortHash(email + "|" + uuid))])
    }
    @Test func onlyTheFirstScopedMetaCanNameTheCreator() async throws {
        let m = try await mac("codex:default"), db = m.context.db
        try await native(m, b, "codex/other"); try await native(m, a)
        for (i, line) in [creator("c", a), creator("no", a, "false"), creator("bad", String(a.dropLast())), meta("plain", ten), creator("string", a, "\"true\"")].enumerated() {
            try m.write([line, creator("parent", b), total(ten, [20, 0, 0, 1, 0])], "\(i).jsonl")
        }
        try await m.count()
        #expect(try await accounts(m, "c") == ["codex/me"])
        let rows = try await db.run("SELECT * FROM usage_told")
        #expect(rows.count == 1); #expect(rows.first?["who"]?.string == Text.shortHash(a)); #expect(rows.first?["org"]?.string == "codex")
        #expect(rows.first?["at"]?.double == 0); #expect(rows.first?["how"]?.string == "line")
        #expect(try await m.facts().runs.first { $0.run == "c" }?.accountProof == .session)
        try await db.run("CREATE TABLE usage_signin(folder TEXT,account TEXT,since REAL,until REAL)")
        try await db.run("INSERT INTO usage_signin VALUES('codex:default','codex/me',0,NULL)")
        try await m.count(); #expect(try await m.facts().runs.first { $0.run == "c" }?.accountProof == .folder)
    }
    @Test func creatorFillsGapsButCannotSettleASwitch() async throws {
        let m = try await mac("codex:default"), db = m.context.db
        try await native(m, a)
        let t = at(ten).timeIntervalSince1970, reset = 1_778_400_000
        try await db.run("CREATE TABLE usage_signin(folder TEXT,account TEXT,since REAL,until REAL)")
        try await db.run("INSERT INTO usage_signin VALUES('codex:default','codex/old',?,?),('codex:default','codex/new',?,NULL)", [.real(t+60), .real(t+120), .real(t+7200)])
        try m.write([creator("c", a), total(ten, [10,0,0,1,0]), total("2026-05-01T10:01:00Z", [20,0,0,2,0]), total(eleven, [30,0,0,3,0]), total(noon, [40,0,0,4,0])])
        try await m.count(); #expect(try await accounts(m, "c") == ["codex/me", "codex/old", "codex/me", ""])
        try await db.record("resets/codex/new/week", Double(reset), at: at(ten), src: "test")
        try m.append(#"{"timestamp":"\#(noon)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":4,"window_minutes":10080,"resets_at":\#(reset)}}}}"# + "\n")
        try await m.count(); #expect(try await accounts(m, "c").last == "codex/new")
    }
    @Test func newNativesRetryOnlyUnlinkedFilesOnce() async throws {
        let m = try await mac("codex:default"), counter = await m.engine.usageCounter()
        try m.write([creator("c", a), total(ten, [20,0,0,1,0])])
        try m.write([meta("plain", ten)], "plain.jsonl")
        let tokens = try await m.total(), bytes = await counter.bytesRead
        #expect(try await accounts(m, "c") == [""])
        try await native(m, b, "codex/other"); try await m.count()
        let size = Int64(creator("c", a).utf8.count + total(ten, [20,0,0,1,0]).utf8.count + 2)
        #expect(await counter.bytesRead == bytes + size); try await m.count(); #expect(await counter.bytesRead == bytes + size)
        try await native(m, a); try await m.count()
        #expect(try await accounts(m, "c") == ["codex/me"]); #expect(try await m.report().total.tokens == tokens)
        #expect(await counter.bytesRead == bytes + 2 * size)
        try await native(m, org, "codex/third"); try await m.count(); #expect(await counter.bytesRead == bytes + 2 * size)
        #expect(try await m.context.db.run("SELECT * FROM run_again").isEmpty)
    }
    @Test func oldCodexMarksGetCreatorProofOnce() async throws {
        let m = try await mac("codex:default"), db = m.context.db
        try m.write([creator("c", a), total(ten, [20,0,0,1,0])])
        let tokens = try await m.total()
        try await db.set("usage_owners", "1"); try await db.run("DELETE FROM usage_told")
        try await db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.who','$.state.ownersFromStart') AS BLOB)")
        try await native(m, a)
        let c = UsageCounter(db: db, me: m.id, title: "One", home: m.home), roots = await m.engine.countedRoots()
        _ = try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0)
        let bytes = await c.bytesRead
        #expect(bytes > 0); #expect(try await accounts(m, "c") == ["codex/me"]); #expect(try await m.report().total.tokens == tokens)
        _ = try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0)
        #expect(await c.bytesRead == bytes)
    }
    @Test func onlyHashesReachTheDatabaseAndMarks() async throws {
        let m = try await mac(), db = m.context.db
        try m.write([owner("s1", a), context("s1", email), reply("1", ten)])
        try m.write([credential("desk"), reply("2", ten, session: "desk").from(desktop)], "desk.jsonl")
        try m.write([creator("c", a)], "c.jsonl"); try m.write([api(one, ten)], "api.jsonl")
        try record(m, b, "desk"); try await m.count()
        var data = try await db.run("SELECT mark FROM usage_file").compactMap { row -> Data? in if case .blob(let d) = row["mark"] { return d }; return nil }
        for name in ["db.sqlite", "db.sqlite-wal"] {
            let file = m.folder.appending(path: name)
            if FileManager.default.fileExists(atPath: file.path) { data.append(try Data(contentsOf: file)) }
        }
        #expect(data.count >= 3)
        for d in data { for raw in [a, b, org, email, one, "ignored-user"] { #expect(d.range(of: Data(raw.utf8)) == nil) } }
    }
}

extension ChatOwnerTests {
    private func old(_ m: UsageMac) async throws -> UsageStore {
        try await m.count()
        let db = m.context.db, store = UsageStore(db: db)
        try await db.set("usage_owners", "2")
        for sql in ["DELETE FROM usage_told", "DELETE FROM usage_link", "UPDATE usage_copy SET account=0", "UPDATE usage_request SET account=0",
                    "UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.who','$.state.org','$.state.lastTime','$.state.contextSeen','$.state.firstWho','$.state.signIn','$.state.ownersFromStart') AS BLOB)"] {
            try await db.run(sql)
        }
        try await store.prepare()
        return store
    }

    private func ends(_ m: UsageMac, _ name: String = "a.jsonl", codex: Bool = false) throws -> PastEnds {
        let path = m.chats.appending(path: name).path
        let file = try #require(UsageFiles.list(UsageRoot(url: m.chats, folder: "")).files.first { $0.file.url.path == path }?.file)
        let places = UsagePlaces(home: m.home)
        let result = try PastEnds(file, codex: codex, places: places, until: .infinity)
        let reader = try UsageFileReader(file, last: nil, buffer: UsageBuffer(), places: places, until: .infinity)
        while !reader.done { _ = try reader.step() }
        func rows(_ owners: [ChatOwner]) -> [String] { owners.map { "\($0.chat)|\($0.at)|\($0.who)|\($0.org)" } }
        #expect(rows(result.owners) == rows(reader.parser.owners))
        #expect(result.links.map(\.account) == reader.parser.links.map(\.account))
        #expect(result.state.tally == nil)
        return result
    }

    @Test func wholeLinesAtBothEnds() async throws {
        let m = try await mac(), start = [owner("s1", a), context("s1", email)]
        try m.write(start, end: "")
        let short = try ends(m)
        #expect(!short.wantsWhole && short.bytes == short.file.size)
        #expect(short.links.first?.account == id(email))
        try m.write(start + [reply("1", ten), String(repeating: " ", count: 700_000), owner("s1", a), String(owner("s1", b).dropLast())], end: "")
        let long = try ends(m)
        #expect(!long.wantsWhole && long.bytes == 512 << 10)
        #expect(long.owners.map(\.who) == [Text.shortHash(a)])
        try m.write([reply("1", ten), String(repeating: " ", count: 600_000), owner("s1", b)], end: "")
        let late = try ends(m)
        #expect(late.wantsWhole && late.owners.count == 1)
    }

    @Test func changeBetweenMatchingEnds() async throws {
        let m = try await mac()
        // Each border cuts a line. Only the middle window sees the second account.
        var text = [owner("s1", a), context("s1", email), api(one, ten), reply("1", ten)].joined(separator: "\n") + "\n"
        func cross(_ border: Int) {
            text += String(repeating: " ", count: border - text.utf8.count - 30) + context("s1", email) + "\n"
        }
        cross(256 << 10); cross(1 << 20)
        text += api(two, eleven) + "\n"
        cross((1 << 20) + (64 << 10)); cross(1500000)
        text += api(one, noon)
        text += String(repeating: " ", count: 1500000 + (256 << 10) - text.utf8.count)
        try m.write([text], end: "")
        let result = try ends(m)
        #expect(result.wantsWhole && result.bytes == 576 << 10)
        #expect(result.owners.map(\.who) == [Text.shortHash(a), "", ""])
    }

    @Test func changedTailWaitsForTheWholeFileEvenAfterAnAppend() async throws {
        let m = try await mac(), db = m.context.db
        try m.write([owner("s1", a), context("s1", email), reply("a", ten), String(repeating: " ", count: 600_000), owner("s1", b), reply("b", eleven)])
        let store = try await old(m), result = try ends(m)
        #expect(result.wantsWhole)
        try await store.saveEnds([result], gone: [], me: m.id)
        #expect(try await db.run("SELECT 1 FROM usage_told UNION ALL SELECT 1 FROM usage_link").isEmpty)
        try m.append(reply("c", noon) + "\n")
        await m.engine.countUsage(deadline: 60)
        #expect(try await db.run("SELECT 1 FROM run_again").count == 1)
        try await m.count()
        #expect(try await db.run("SELECT 1 FROM run_again").isEmpty)
        #expect(try await accounts(m) == [id(email), "", ""])
    }

    @Test func aMainFileSpeaksForItsHelpers() async throws {
        let m = try await mac(), db = m.context.db
        try m.write([owner("s1", a), context("s1", email), reply("1", ten)], "s1.jsonl")
        try m.write([reply("2", eleven, agent: "sub")], "s1/subagents/agent-sub.jsonl")
        try m.write([reply("3", eleven, session: "other", agent: "alone")], "other/subagents/agent-alone.jsonl")
        _ = try await old(m)
        let paths = try await db.run("SELECT path FROM past_end").compactMap { $0["path"]?.string }
        #expect(paths.count == 2 && paths.contains { $0.hasSuffix("/agent-alone.jsonl") })
        let counter = await m.engine.usageCounter(), before = await counter.bytesRead
        await m.engine.countUsage(deadline: 60)
        #expect(await counter.bytesRead == before)
        #expect(try await db.run("SELECT 1 FROM past_end").count == 2)
        try await m.count()
        let bytes = try await db.run("SELECT sum(size) n FROM usage_file WHERE path NOT LIKE '%agent-sub.jsonl'").first?["n"]?.int
        #expect(await counter.bytesRead - before == bytes)
        #expect(try await accounts(m) == [id(email), id(email)])
    }

    @Test func restartAfterOneFileAndGrowthBeforeSaving() async throws {
        let m = try await mac(), db = m.context.db
        try m.write([owner("s1", a), context("s1", email), reply("1", ten)])
        try m.write([owner("other", a), reply("2", ten, session: "other")], "other.jsonl")
        let store = try await old(m)
        try m.append(api(one, eleven) + "\n")
        let grown = try ends(m)
        try await store.saveEnds([grown], gone: [], me: m.id)
        let mark = try await db.run("SELECT json_extract(CAST(mark AS TEXT),'$.state.ownersFromStart') done,json_extract(CAST(mark AS TEXT),'$.state.who') who,json_extract(CAST(mark AS TEXT),'$.state.signIn') signIn FROM usage_file WHERE path LIKE '%/a.jsonl'").first
        #expect(mark?["done"]?.int == 1 && mark?["who"]?.string == nil && mark?["signIn"]?.string == nil)
        #expect(try await db.run("SELECT 1 FROM usage_heard").isEmpty)
        #expect(try await db.run("SELECT 1 FROM past_end").count == 1)
        let restarted = UsageCounter(db: db, me: m.id, title: "One", home: m.home)
        _ = try await restarted.count(m.engine.countedRoots(), until: .infinity, rest: 0)
        #expect(try await accounts(m) == [id(email)])
        #expect(try await accounts(m, "other") == [id(email)])
        #expect(try await db.run("SELECT 1 FROM past_end").isEmpty)
        #expect(try await db.run("SELECT json_extract(CAST(mark AS TEXT),'$.state.signIn') h FROM usage_file WHERE path LIKE '%/a.jsonl'").first?["h"]?.string == Text.shortHash(one))
    }

    @Test func restartBetweenPagesKeepsLaterEvidence() async throws {
        let m = try await mac(), db = m.context.db
        try m.write([owner("s1", a), context("s1", email)] + (0...1000).map { reply("r\($0)", ten) })
        try await m.count()
        let store = await m.engine.usageCounter().store
        try await db.run("UPDATE usage_request SET account=0"); try await db.run("UPDATE usage_copy SET account=0")
        try await db.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<201) INSERT INTO usage_heard SELECT 's'||i FROM n")
        try await m.engine.noteSession("live", account: "claude/live", entry: nil, at: Date())
        await m.engine.countUsage(deadline: 60)
        #expect(try await db.run("SELECT 1 FROM usage_heard WHERE session='live'").isEmpty)
        #expect(try await db.get("usage_whole") == String(Int64.min))
        #expect(try await db.run("SELECT 1 FROM usage_heard").count == 201)
        #expect(try await store.wholePage(.init(), me: m.id))
        #expect(try await accounts(m).filter { $0 == id(email) }.count == 1000)
        let next = try await db.get("usage_whole")
        #expect(next != nil && next != String(Int64.min))
        try await m.engine.noteSession("live", account: "claude/next", entry: nil, at: Date().addingTimeInterval(1))
        await m.engine.countUsage(deadline: 60)
        #expect(try await db.get("usage_whole") == next)
        let restarted = UsageStore(db: db)
        try await restarted.prepare()
        try await restarted.change { db in
            try restarted.saveOwners([ChatOwner(chat: "s1", at: 1, who: "new", org: "org")], [], db)
        }
        #expect(try await !restarted.wholePage(.init(), me: m.id))
        #expect(try await db.get("usage_whole") == nil)
        #expect(try await db.run("SELECT session FROM usage_heard ORDER BY session").compactMap { $0["session"]?.string } == ["live", "s1"])
        try await restarted.apply(restarted.signIns(), me: m.id)
        #expect(try await db.run("SELECT 1 FROM usage_heard").isEmpty)
        #expect(try await accounts(m) == Array(repeating: "", count: 1001))
    }

    @Test func oneHeaderPerUnlinkedCreator() async throws {
        let m = try await mac("codex:default"), db = m.context.db
        for (name, who) in [("old", a), ("new", a), ("other", b)] {
            try m.write([creator(name, who), total(ten, [20,0,0,1,0])], "\(name).jsonl")
        }
        try m.date("old.jsonl", at(ten)); try m.date("new.jsonl", at(eleven))
        try await m.count(); try await native(m, a)
        let store = await m.engine.usageCounter().store
        try await store.retryCreators(Set(["old", "new", "other"].map { m.chats.appending(path: "\($0).jsonl").path }))
        let paths = try await db.run("SELECT path FROM past_end").compactMap { $0["path"]?.string }
        #expect(paths.count == 2 && !paths.contains { $0.hasSuffix("/old.jsonl") })
        try await m.count()
        #expect(try await accounts(m, "old") == ["codex/me"])
        #expect(try await accounts(m, "new") == ["codex/me"])
        #expect(try await accounts(m, "other") == [""])
    }

    @Test func codexStopsAtThePrefix() async throws {
        let m = try await mac("codex:default"), line = creator("c", a)
        let text = line + "\n" + total(ten, [10,0,0,1,0]) + "\n" + String(repeating: " ", count: 600_000)
        try m.write([text])
        let plain = try ends(m, codex: true)
        #expect(plain.bytes == 256 << 10 && plain.owners.first?.who == Text.shortHash(a))
        try m.write([turn(ten), line, total(eleven, [10,0,0,1,0])], "late.jsonl")
        let lateFile = try #require(UsageFiles.one(m.chats.appending(path: "late.jsonl").path, [UsageRoot(url: m.chats, folder: "")])?.file)
        let late = try PastEnds(lateFile, codex: true, places: UsagePlaces(home: m.home), until: .infinity)
        #expect(late.owners.isEmpty && late.state.who == nil && late.state.routes?.first?.ends == true)
        try m.write([String(repeating: " ", count: 300_000) + line], "large.jsonl")
        let large = try #require(UsageFiles.list(UsageRoot(url: m.chats, folder: "")).files.first { $0.file.url.lastPathComponent == "large.jsonl" }?.file)
        let capped = try PastEnds(large, codex: true, places: UsagePlaces(home: m.home), until: .infinity)
        #expect(capped.bytes == capped.file.size)
        // The first count often stands after the first piece. It is looked for, but not through a whole big file.
        let pad = String(repeating: " ", count: 400_000)
        try m.write([line, pad, turn(ten), total(eleven, [10,0,0,1,0]), pad, pad, pad], "deep.jsonl")
        let deep = try ends(m, "deep.jsonl", codex: true)
        #expect(deep.state.routes?.count == 1 && deep.bytes == 512 << 10 && deep.owners.first?.who == Text.shortHash(a))
        try m.write([line] + Array(repeating: pad, count: 15) + [total(eleven, [10,0,0,1,0])], "far.jsonl")
        let far = try ends(m, "far.jsonl", codex: true)
        #expect(far.state.routes?.isEmpty == true && far.bytes == 4 << 20)
        try m.write([reply("1", ten, agent: "x").replacingOccurrences(of: "say ", with: pad)] + [pad, pad, reply("2", eleven, agent: "x")], "bare.jsonl")
        let bare = try ends(m, "bare.jsonl")
        #expect(bare.state.routes?.isEmpty == false && bare.bytes < 1_100_000)
        guard let zstd = TranscriptReader.decoder else { return }
        let name = "c.jsonl.zst"
        try #require(await Shell.run(zstd, ["-q", "-o", m.chats.appending(path: name).path], input: text).ok)
        let compressed = try ends(m, name, codex: true)
        #expect(compressed.bytes == plain.bytes && compressed.owners.first?.who == Text.shortHash(a))
    }
}
