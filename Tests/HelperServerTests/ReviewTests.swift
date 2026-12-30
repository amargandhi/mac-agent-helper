import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

/// Made-up chats, in pages, as the helper's own record gives them.
final class MadeUp: FactSource, @unchecked Sendable {
    var all: [RunFact], limits: [LimitPeriod]?, macs: [MacSpec]?, coverage: FactCoverage, asked: [RunQuery] = []
    init(_ all: [RunFact] = [], limits: [LimitPeriod]? = [], macs: [MacSpec]? = nil, coverage: FactCoverage = .init(macs: [.init(mac: "pro", title: "Pro", to: Date(), complete: true), .init(mac: "mini", title: "Mini", to: Date(), complete: true)])) { self.all = all; self.limits = limits; self.macs = macs; self.coverage = coverage }
    func runs(_ q: RunQuery, titles: Bool) async throws -> RunFactPage {
        asked.append(q); let list = all.filter { r in (q.runs == nil || q.runs!.contains(r.id) || q.runs!.contains(r.run)) && (q.project == nil || r.project == q.project) && (q.mac == nil || r.mac == q.mac) && (q.app == nil || r.app == q.app) && (q.subagents || r.parent == nil) }
        let from = q.after.flatMap(Int.init) ?? 0, to = min(list.count, from + q.limit); return RunFactPage(runs: Array(list[from..<to]), next: to < list.count ? String(to) : nil, total: list.count, coverage: coverage, titles: titles ? Dictionary(uniqueKeysWithValues: list[from..<to].filter { $0.mac == "pro" }.map { ($0.run, "Title of \($0.run)") }) : nil)
    }
    func periods(from: Date, to: Date) async throws -> [LimitPeriod]? { limits }
    func specs() async throws -> [MacSpec]? { macs }
    static func run(_ i: Int, mac: String? = "pro", account: String? = "claude/a", stop: RunStop = .finished, tokens: Int = 100, _ change: (inout RunFact) -> Void = { _ in }) -> RunFact {
        var r = RunFact(mac: mac, run: "run-\(i)", provider: .claude, models: [RunModel(id: "claude-opus-5-6", requests: 1, tokens: tokens)], accountProof: account == nil ? .unknown : .session, stop: stop)
        r.account = account; r.project = "alpha"; r.app = "claude-desktop"; r.effort = "high"; r.tokens = RunTokens(input: tokens); r.requests = 1; r.activeSeconds = 60; r.started = Date().addingTimeInterval(-86400 + Double(i) * 60); r.ended = r.started!.addingTimeInterval(30); change(&r); return r
    }
    static func week(_ i: Int, _ most: Double, account: String = "claude/a", complete: Bool = true) -> LimitPeriod {
        let from = Date().addingTimeInterval(-Double(i) * 7 * 86400); var p = LimitPeriod(account: account, window: "week", from: from, resetsAt: from.addingTimeInterval(7 * 86400)); p.most = most; p.last = most; p.complete = complete; if most >= 100 { p.first100 = from.addingTimeInterval(86400); p.hoursFull = 20 }; return p
    }
}

struct ReviewTests {
    static func account(_ id: String, _ name: String) -> AccountUsage { var a = AccountUsage(id: id, provider: .claude, displayName: name, limits: Reading([LimitWindow(id: "week", title: "Week", usedPercent: 40, resetsAt: Date().addingTimeInterval(86400), durationSeconds: 604800)], state: .live, source: "test")); a.email = "\(id.suffix(1))-person@example.com"; a.signedInOn = ["pro"]; return a }
    func rig(_ m: MadeUp) async throws -> Rig { let r = try await Rig(); r.w.accounts = [Self.account("claude/a", "Work"), Self.account("claude/b", "person@example.com")]; await r.fill(); r.server.router.factPlace.source = m; return r }
    let good = Self.json(#"{"summary":"Two chats.","findings":[{"claim":"One was stopped.","suggestion":"Use Mini.","evidence":["run:pro/run-1","mac:mini"]}]}"#)
    static func json(_ s: String) -> JSONValue { try! Wire.decoder().decode(JSONValue.self, from: Data(s.utf8)) }
    static func one(_ claim: String, _ evidence: [String]? = ["mac:mini"], _ more: [String: JSONValue] = [:]) -> JSONValue { var f: [String: JSONValue] = ["claim": .string(claim)].merging(more) { a, _ in a }; f["evidence"] = evidence.map { .array($0.map(JSONValue.string)) }; return .object(["findings": .array([.object(f)])]) }

    // MARK: The review
    @Test func cleansRepeatedNamesOncePerTally() throws {
        var tally = ReviewTally()
        for i in 0..<1000 { tally.add(MadeUp.run(i)) }
        let bad = MadeUp.run(1000) { $0.project = "/work/alpha"; $0.app = "person@example.com" }
        tally.add(bad)
        let by = tally.by
        #expect(tally.looked <= 8)
        #expect(by.app.map(\.app) == ["claude-desktop", nil])
        #expect(by.app.map(\.chats) == [1000, 1])
        #expect(by.project.map(\.project) == ["alpha"])
        #expect(by.project.map(\.chats) == [1001])
        #expect(!String(decoding: try Wire.encoder().encode(by), as: UTF8.self).contains("person@example.com"))
        let looked = tally.looked
        tally.add(bad)
        #expect(tally.looked == looked)
    }

    @Test func addsUpPagesAndGivesLimitsToAdvice() async throws {
        var all = (0..<1100).map { MadeUp.run($0) }; all.append(MadeUp.run(2000, stop: .limit, tokens: 5000)); all.append(MadeUp.run(2001, mac: "mini", account: nil, stop: .unknown) { $0.verdict = "wasted" }); all.append(MadeUp.run(2002) { $0.parent = "run-1" })
        let m = MadeUp(all, limits: [MadeUp.week(4, 100), MadeUp.week(3, 100), MadeUp.week(2, 60), MadeUp.week(1, 100)]), r = try await rig(m); defer { r.done() }
        let a = await r.ask("review", ["range": "30d"]); let d = try #require(a.data)
        #expect(a.error == nil && d["totals"]?["chats"] == 1102 && d["totals"]?["subagents"] == 1 && d["totals"]?["chat_tokens"] == .number(Double(1100 * 100 + 5000 + 200)), "\(a.text)")
        #expect(m.asked.count >= 3)
        #expect(d["waste"]?["stopped_by_limit"]?["count"] == 1 && d["waste"]?["stopped_by_limit"]?["evidence"] == .array(["run:pro/run-2000"]) && d["waste"]?["rated_wasted"] == nil && d["totals"]?["rated"] == nil)
        guard case .array(let l)? = d["limits"] else { Issue.record("no limits"); return }
        #expect(l.first?["reached"] == 3 && l.first?["whole"] == 4 && l.first?["name"] == "Work")
        #expect(a.text.contains("Work used its week allowance in full in 3 of 4 known periods. Do not advise more agents on it."), "\(a.text)")
        #expect(a.text.contains("Past limits are not known for Claude"), "\(a.text)"); #expect(!String(decoding: try a.written(), as: UTF8.self).contains("example.com"))
    }
    @Test func neverInventsAFindingOrRoom() async throws {
        let r = try await rig(MadeUp([MadeUp.run(1)], limits: nil, coverage: .init(macs: [.init(mac: "pro", title: "Pro", to: Date(), complete: true)]))); defer { r.done() }
        let a = await r.ask("review"), d = try #require(a.data)
        #expect(a.outcome == .partial && d["totals"]?["period_tokens"] == nil && a.text.contains("Chats are missing from Mini"), "\(a.text)")
        guard case .array(let l)? = d["advice_limits"] else { Issue.record("none"); return }; #expect(!l.contains { $0.string?.contains("allowance in full") == true }); #expect(l.contains { $0.string?.contains("Do not say there was room to spare") == true })
        guard case .array(let macs)? = d["coverage"]?["macs"] else { return }; #expect(macs.first { $0["id"] == "mini" }?["behind"] == true && macs.first { $0["id"] == "mini" }?["to"] == nil)
    }
    @Test func tenThousandChatsFitInEightKilobytes() async throws {
        let all = (0..<10_000).map { i in MadeUp.run(i, mac: ["pro", "mini", nil][i % 3], account: i % 7 == 0 ? nil : "claude/\(i % 9)", stop: [.finished, .limit, .error, .interrupted, .unknown][i % 5], tokens: i) { $0.project = "project number \(i % 400) with a long name"; $0.app = "app-\(i % 40)"; $0.effort = ["low", "high", "xhigh"][i % 3]; $0.models = [RunModel(id: "model-with-a-long-name-\(i % 30)", requests: 1, tokens: i)]; if i % 11 == 0 { $0.verdict = "wasted" }; $0.tools = RunTools(used: 20, failed: i % 13) } }
        let m = MadeUp(all, limits: (0..<9).flatMap { a in (1..<6).map { MadeUp.week($0, Double(60 + a * 5), account: "claude/\(a)") } }), r = try await rig(m); defer { r.done() }
        r.w.accounts = (0..<9).map { Self.account("claude/\($0)", "Account number \($0) with a long name") }; await r.hub.refreshAccounts()
        let a = await r.ask("review"), size = try a.written().count; #expect(a.error == nil && size < 8192, "\(size)")
        let d = try #require(a.data); #expect(d["left_out"]?["project"] != nil && d["totals"]?["chats"] == 10_000 && d["coverage"]?["macs"] != nil && d["advice_limits"] != nil)
    }
    @Test func namesThatArePathsOrAddressesStayOut() async throws {
        let bad = MadeUp.run(1) { $0.project = "/Users/person/Secret plan/alpha"; $0.app = "person@example.com"; $0.models = [RunModel(id: "/Users/person/model", requests: 1, tokens: 1)] }
        let r = try await rig(MadeUp([bad])); defer { r.done() }; let s = String(decoding: try await r.ask("review").written(), as: UTF8.self)
        #expect(!s.contains("/Users") && !s.contains("Secret plan") && !s.contains("example.com") && s.contains("alpha"))
    }

    // MARK: Chats on all Macs, and the Macs
    /// The words are cut at the end when there are many rows. What is missing is said before them.
    @Test func aLongListStillSaysWhichMacIsNotComplete() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        r.server.router.factPlace.source = MadeUp((0..<20).map { MadeUp.run($0) { $0.app = "An app with a rather long name"; $0.models = [RunModel(id: "a-model-with-a-rather-long-name-2026-12", requests: 1, tokens: 100)] } }, coverage: .init(macs: [.init(mac: "pro", title: "Pro", to: Date(), complete: true), .init(mac: "mini", title: "Mini", to: nil, complete: false)]))
        let a = await r.ask("runs", ["all": true, "days": 7]); #expect(a.outcome == .partial && a.text.contains("more row") && a.text.split(separator: "\n").dropFirst().first == "Not complete for Mini.", "\(a.text)")
    }
    @Test func chatsOfAllMacsWithoutTitlesWhenAsked() async throws {
        let m = MadeUp([MadeUp.run(1), MadeUp.run(2, mac: "mini", stop: .limit) { $0.project = "/Users/person/beta" }, MadeUp.run(3) { $0.parent = "run-1" }]), r = try await rig(m); defer { r.done() }
        let a = await r.ask("runs", ["all": true, "days": 7]); #expect(a.text.contains("Title of run-1") && a.text.contains("on Mini") && a.text.contains("stopped by a limit") && !a.text.contains("sub-agent of"), "\(a.text)")
        let b = await r.ask("runs", ["all": true, "titles": false, "subagents": true, "stop": "limit", "mac": "Mini", "account": "Work"]), s = String(decoding: try b.written(), as: UTF8.self)
        #expect(!s.contains("Title of") && !s.contains("/Users") && s.contains("beta")); let q = try #require(m.asked.last); #expect(q.stop == "limit" && q.mac == "mini" && q.account == "claude/a" && q.subagents)
        #expect(!String(decoding: try await r.ask("runs", ["all": true, "days": 7], as: Rig.far, via: "mini").written(), as: UTF8.self).contains("Title of"))
        #expect(await r.ask("runs", ["days": 7]).error == nil); #expect(m.asked.count == 3)
    }
    @Test func theFleetInOneAnswer() async throws {
        let r = try await rig(MadeUp()); defer { r.done() }; var far = await r.hub.me(); far.id = "mini"; far.title = "Mini"; far.tools = [ToolVersion(id: "claude", title: "Claude Code", version: "2.1", kind: .command)]; far.state = .live; far.appVersion = "0.9"; far.agents = []
        var gone = far; gone.id = "air"; gone.title = "Air"; gone.state = .lastKnown; gone.takenAt = Date().addingTimeInterval(-7200); r.w.peers = [far, gone]; await r.hub.refreshPeers()
        let a = await r.ask("show", ["topic": "fleet"]); #expect(a.error == nil && a.text.contains("room for another agent") && a.text.contains("\"Work\" on Pro: Week 40%") && a.text.contains("Air: did not reply. Last known") && a.text.contains("Different versions: Mac Agent Helper") && a.text.count < 1300, "\(a.text)")
        #expect(!String(decoding: try a.written(), as: UTF8.self).contains("example.com")); #expect(a.data?["no_reply"] != nil || a.data?["noReply"] == .array(["air"]))
    }

    // MARK: Saved reviews
    @Test func savesAnswersDeletesAndPutsBack() async throws {
        let r = try await rig(MadeUp([MadeUp.run(1)])); defer { r.done() }
        let a = await r.ask("review-save", ["title": "This month", "range": "30d", "review": good]); let id = try #require(a.data?["id"]?.string, "\(a)")
        #expect(a.data?["by"] == "claude"); #expect(await r.ask("reviews").text.contains("This month"))
        #expect(await r.ask("review-answer", ["id": .string(id), "finding": "f1", "answer": "agreed"]).error?.code == .ownerOnly)
        #expect(await r.ask("review-answer", ["id": .string(id), "finding": "f1", "answer": "agreed", "owner_said": "Yes, do that"], as: Rig.far, via: "mini").error?.code == .ownerOnly)
        #expect(await r.ask("review-answer", ["id": .string(id), "finding": "f1", "answer": "agreed", "owner_said": "Yes, do that"], as: PeerInfo(pid: 51, agent: "claude", agentPid: 41, overSSH: true)).error?.code == .ownerOnly)
        let b = await r.ask("review-answer", ["id": .string(id), "finding": "f1", "answer": "not-useful", "owner_said": "No use to me"]); guard case .array(let f)? = b.data?["findings"] else { Issue.record("\(b)"); return }; #expect(f.first?["answer"] == "not_useful")
        let next = await r.ask("review"); guard case .array(let e)? = next.data?["earlier_answers"] else { return }; #expect(e.first?["answer"] == "not_useful" && e.first?["claim"] == "One was stopped.")
        #expect(await r.ask("review-delete", ["id": .string(id), "owner_said": "Delete it"]).error?.code == .ownerOnly)
        #expect(await r.ask("review-delete", ["id": .string(id)], as: Rig.app).error == nil); #expect(await r.ask("reviews", ["id": .string(id)]).error?.code == .notFound)
        #expect(await r.ask("review-restore", ["id": .string(id)], as: Rig.app).error == nil); #expect(await r.ask("reviews", ["id": .string(id)]).error == nil)
        #expect(await r.ask("review-answer", ["id": .string(id), "finding": "f9", "answer": "done"], as: Rig.app).error?.code == .notFound)
    }
    /// A clock that jumps ahead for a while has not let 30 days go by.
    @Test func aDeletedReviewOutlivesAWrongClock() async throws {
        let f = FileManager.default.temporaryDirectory.appending(path: "reviews-\(UUID().uuidString).sqlite"); defer { for e in ["", "-wal", "-shm"] { unlink(f.path + e) } }; let db = try Database(path: f.path), s = ReviewStore(db: db), at = Date(); try await s.prepare(); func left() async throws -> Int { try await db.run("SELECT id FROM server_review").count }
        try await db.run("INSERT INTO server_review VALUES('v1',0,'{}',?),('v2',0,'{}',NULL)", [.real(at.timeIntervalSince1970)]); try await s.prune(now: at.addingTimeInterval(400 * 86400)); #expect(try await left() == 2)
        for (day, n) in [(29.5, 2), (30.2, 2), (30.6, 1), (900, 1)] { try await s.prune(now: at.addingTimeInterval(day * 86400)); #expect(try await left() == n, "day \(day)") }
    }
    @Test func saysWhichEvidenceHasGone() async throws {
        let m = MadeUp([MadeUp.run(1)]), r = try await rig(m); defer { r.done() }; let id = try #require(await r.ask("review-save", ["title": "x", "review": good]).data?["id"]); m.all = []
        let a = await r.ask("reviews", ["id": id]); #expect(a.data?["missing_evidence"] == .array(["run:pro/run-1"]) && a.text.contains("1 no longer here"), "\(a.text)")
    }
    @Test(arguments: ["Look in /Users/person/work", "See ~/notes", "Write to person@example.com", "Sources/App/main.swift is slow", "password=hunter22222", "It read CustomerPlan.pdf twice", "See \"Customer plan.numbers\".", "Changed main.c", "It opened .env.local", "The film is cut2.mp4"]) func refusesWhatDoesNotBelong(_ s: String) async throws {
        let r = try await rig(MadeUp([MadeUp.run(1)])); defer { r.done() }
        let a = await r.ask("review-save", ["title": "x", "review": Self.one(s, ["run:pro/run-1"])]); #expect(a.error != nil && !(a.error?.message.contains(s) ?? true), "\(a)")
        #expect(await r.ask("review-save", ["title": .string(s), "review": good]).error != nil); #expect(try await r.hub.reviewStore.list().isEmpty)
    }
    /// Words that only look a little like a file, and a project named after its site.
    @Test func ordinaryWordsAreNotFileNames() async throws {
        let r = try await rig(MadeUp([MadeUp.run(1)])); defer { r.done() }
        for s in ["Opus 4.5 used 1.2M tokens, e.g. at 2.30 a.m.", "gpt-5.1-codex on macOS 26.1", "waste.triedAgain and totals.chats grew", "A Node.js project on .NET", "It stopped. Then it began again."] { let a = await r.ask("review-save", ["title": "x", "review": Self.one(s, ["run:pro/run-1"])]); #expect(a.error == nil, "\(s): \(a.text)") }
        #expect(await r.ask("review-save", ["title": "x", "project": "example.com", "review": good]).error == nil)
    }
    /// A program can call itself anything. Only a plain name is kept with the review.
    @Test func theAuthorIsAPlainNameOrUnknown() async throws {
        let r = try await rig(MadeUp([MadeUp.run(1)])); defer { r.done() }
        for (said, kept) in [("CustomerPlan.pdf", "unknown"), ("person@example.com", "unknown"), ("/Users/person/x", "unknown"), ("Jo Person", "unknown"), ("owner", "unknown"), ("cursor", "cursor")] {
            let a = await r.server.router.answer(Request(verb: "review-save", args: ["title": "x", "review": good], caller: Caller(agent: said, pid: 1)), peer: PeerInfo(pid: 9)); #expect(a.data?["by"] == .string(kept), "\(said): \(a)")
        }
        #expect(await r.ask("review-save", ["title": "x", "review": good]).data?["by"] == "claude")
    }
    /// 99.5% is close to a limit, not at it. A period that was not read to its end stays apart from the whole ones.
    @Test func onlyALimitThatWasReachedCounts() async throws {
        let m = MadeUp([MadeUp.run(1)], limits: [MadeUp.week(4, 99.5), MadeUp.week(3, 99.9, complete: false), MadeUp.week(2, 99.6), MadeUp.week(1, 100, complete: false)]), r = try await rig(m); defer { r.done() }
        let a = await r.ask("review"); guard case .array(let l)? = a.data?["limits"] else { Issue.record("no limits"); return }
        #expect(l[0]["reached"] == 1 && l[0]["whole"] == 2 && l[0]["periods"] == 4 && l[0]["evidence"] == .array([.string("limit:" + m.limits![3].id)]), "\(l)"); #expect(!a.text.contains("allowance in full"), "\(a.text)")
        m.limits = [MadeUp.week(2, 40), MadeUp.week(1, 100, complete: false)]; #expect(await !r.ask("review").text.contains("allowance in full")); m.limits = [MadeUp.week(1, 100, complete: false)]; #expect(await r.ask("review").text.contains("in 1 of 1 known period."))
    }
    @Test func refusesUnknownEvidenceAndPlantedAnswers() async throws {
        let r = try await rig(MadeUp([MadeUp.run(1)])); defer { r.done() }
        func save(_ f: JSONValue) async -> Failure? { await r.ask("review-save", ["title": "x", "review": f]).error }
        #expect(await save(Self.one("a", ["run:pro/other"]))?.code == .notFound); #expect(await save(Self.one("a", ["limit:none"]))?.code == .notFound); #expect(await save(Self.one("a", nil))?.code == .usage); #expect(await save(Self.one("a", ["../x"]))?.code == .usage)
        #expect(await save(Self.one("a", ["mac:mini"], ["answer": "agreed"]))?.code == .usage); #expect(await save(Self.one(String(repeating: "a b ", count: 200)))?.code == .limit)
        #expect(await save(Self.one("Use 24/7 and either/or, at 50 tokens/s.")) == nil)
    }
}
