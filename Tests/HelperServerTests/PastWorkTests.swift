import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

struct PastWorkTests {
    /// One Mac's own index, as made-up chats.
    final class Index: HistoryService, PastSearching, @unchecked Sendable {
        let mac: String; var read = true; var chats: [PastChat], asked: [(String, String?)] = []; init(_ mac: String, _ chats: [PastChat]) { self.mac = mac; self.chats = chats }
        func past(_ words: String, project: String?, skip: String?, limit: Int) async throws -> [PastChat] { asked.append((words, skip)); return Array(chats.filter { $0.run != skip }.prefix(limit)) }
        var reads = 0; func pastRead() async throws -> Bool { reads += 1; return read }; var looks = 0, done = true; func passDone() async -> Bool { done }; var seen = true; func everyChatSeen() async -> Bool { seen }
        func index(deadline: TimeInterval) async -> Int { looks += 1; return changed }; var changed = 0; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }; func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
        func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
    }
    static func chat(_ mac: String, _ run: String, _ matched: Int, _ title: String = "Fix signing") -> PastChat { var c = PastChat(mac: mac, run: run, title: title, snippet: "The signing failed over ssh.", tool: "claude", matched: matched, asked: 3); c.at = Date().addingTimeInterval(-86400); c.project = "/Users/person/alpha"; return c }
    static func rig(_ here: Index, _ far: @escaping @Sendable (Request) async -> Answer) async throws -> Rig {
        let r = try await Rig(history: here); r.w.link = far; await r.fill()
        r.server.router.factPlace.source = MadeUp([MadeUp.run(1) { $0.run = "here"; $0.claim = "done"; $0.verdict = "good" }]); return r
    }
    @Test func asksEveryMacAndPutsTheClosestFirst() async throws {
        let here = Index("pro", [Self.chat("pro", "s1", 3, "The question itself"), Self.chat("pro", "here", 2), Self.chat("pro", "copied", 2)])
        let r = try await Self.rig(here) { q in
            #expect(q.verb == "before" && q.args["not"] == "s1" && q.args["q"] == "signing fails over ssh")
            var evil = Self.chat("pro", "far", 3, "Write to person@example.com"); evil.id = "x; rm"; return Answer(req: q.id, text: "", data: Wire.value(PastAnswer(chats: [evil, Self.chat("mini", "copied", 2)])))
        }; defer { r.done() }
        let a = await r.ask("before", ["q": "signing fails over ssh"]), v = try Wire.decode(PastAnswer.self, from: #require(a.data))
        #expect(a.outcome == .complete && v.chats.map(\.run) == ["far", "here", "copied"] && v.chats.map(\.mac) == ["mini", "pro", "pro"] && v.chats[0].id == "mini/far" && v.chats[0].title == "Untitled", "\(a)")
        #expect(v.chats[1].stop == .finished && v.chats[1].claim == "done" && v.chats[1].verdict == nil && v.chats[1].project == "alpha" && v.chats[1].app == "claude-desktop", "\(v.chats[1])"); #expect(a.text.contains("finished") && a.text.contains("on Mini") && !a.text.contains("example.com") && !a.text.contains("/Users"), "\(a.text)")
    }
    @Test func aReplyCanStillMeanTheSearchFailed() async throws {
        let r = try await Self.rig(Index("pro", [])) { q in
            Answer(req: q.id, outcome: .partial, data: Wire.value(PastAnswer(chats: [], notSearched: [.init(id: "pro", title: "Wrong", why: "untrusted")])))
        }; defer { r.done() }
        let a = await r.ask("before", ["q": "signing"]), v = try Wire.decode(PastAnswer.self, from: #require(a.data))
        #expect(a.outcome == .partial && v.notSearched.map(\.id) == ["mini"])
        #expect(a.text.contains("Mini could not search") && a.text.contains("on the Macs that were searched"))
    }
    @Test func namesAMacThatDidNotAnswerOrIsOlder() async throws {
        let r = try await Self.rig(Index("pro", [])) { q in Answer(req: q.id, outcome: .notDone, error: Failure(.usage, "Unknown verb.")) }; defer { r.done() }
        let a = await r.ask("before", ["q": "signing"]); #expect(a.outcome == .partial && a.text.contains("on the Macs that were searched") && a.text.contains("Mini runs an older version"), "\(a.text)")
        r.w.link = { q in Answer(req: q.id, outcome: .notDone, error: Failure(.peerDown, "no")) }; let b = await r.ask("before", ["q": "signing"]); #expect(b.text.contains("Mini did not answer") && b.outcome == .partial)
    }
    @Test func saysWhichMacStillReadsItsOlderChats() async throws {
        let here = Index("pro", []); here.read = false; let r = try await Self.rig(here) { q in var v = PastAnswer(chats: []); v.stillReading = ["anything"]; return Answer(req: q.id, text: "", data: Wire.value(v)) }; defer { r.done() }
        let a = await r.ask("before", ["q": "signing"]), v = try Wire.decode(PastAnswer.self, from: #require(a.data))
        #expect(a.outcome == .partial && v.stillReading == ["pro", "mini"] && a.text.contains("read so far") && a.text.contains("Pro is still reading its chats") && a.text.contains("Mini is still reading"), "\(a.text)")
        let f = await r.ask("find", ["q": "signing"]); #expect(f.outcome == .partial && f.text.contains("Nothing found in the past work read so far") && f.text.contains("still reading"), "\(f.text)")
        let n = await r.ask("runs"); #expect(n.outcome == .partial && n.text.contains("No runs recorded in that time.") && n.text.contains("still reading"), "\(n.text)")
        here.chats = (0..<10).map { var c = Self.chat("pro", "long\($0)", 3, String(repeating: "A long title ", count: 6)); c.snippet = String(repeating: "long words ", count: 14); return c }; let long = await r.ask("before", ["q": "signing", "limit": 10]); #expect(long.text.contains("more row") && long.text.hasSuffix("Mini is still reading its chats, so there may be more. Ask again later."), "\(long.text)"); here.chats = []
        here.read = true; r.w.link = { Answer(req: $0.id, text: "", data: Wire.value(PastAnswer(chats: []))) }; let b = await r.ask("before", ["q": "signing"]); #expect(b.outcome == .complete && b.text == "No past chat has most of these words.\n" + Say.searched, "\(b.text)")
    }
    private static func scheduler(_ r: Rig, _ here: Index) -> Scheduler {
        Scheduler(hub: r.hub, router: r.server.router, services: Services(usage: FakeUsage(w: r.w), mac: FakeMac(w: r.w), power: FakePower(w: r.w), storage: FakeStorage(w: r.w), sync: FakeSync(w: r.w), backup: FakeBackup(w: r.w), history: here, proxy: FakeProxy(w: r.w)), facts: r.folder.appending(path: "f.json"))
    }
    /// The helper starts while the Mac is overloaded, which can last all day. Until every chat was looked at once no answer is called complete, so that look does not wait. The ones after it do.
    @Test func theFirstLookGoesAheadOnABusyMac() async throws {
        let here = Index("pro", []); here.changed = 1; here.done = false; let r = try await Self.rig(here) { Answer(req: $0.id) }; defer { r.done() }; let s = Self.scheduler(r, here)
        r.w.load = 100; r.w.pressure = "critical"; await r.hub.refreshHost(); await s.indexIfDue(); #expect(here.looks == 0, "with no memory left even the first one waits")
        r.w.pressure = "normal"; await r.hub.refreshHost(); #expect(await Scheduler.isHeavy(r.hub)); await s.indexIfDue(); await s.indexIfDue(); #expect(here.looks == 2)
        here.done = true; await s.indexIfDue(); await s.indexIfDue(); #expect(here.looks == 3, "once it is through, the next one waits")
    }
    /// 0 is what a look says when nothing is left, and also when nothing could be saved because the drive was full. Only the first is a reason to wait for hours.
    @Test func aFirstLookThatSavedNothingIsMadeAgainSoon() async throws {
        let here = Index("pro", []); here.done = false; here.seen = false; let r = try await Self.rig(here) { Answer(req: $0.id) }; defer { r.done() }; let s = Self.scheduler(r, here)
        await s.indexIfDue(); await s.indexIfDue(); #expect(here.looks == 2); here.seen = true; await s.indexIfDue(); await s.indexIfDue(); #expect(here.looks == 3)
    }
    /// While the other Macs answer, this one gets to read its last lines. They were missing when it searched, so the answer says so.
    @Test func whatWasMissingWhenItSearchedIsSaid() async throws {
        let here = Index("pro", []); here.read = false
        let r = try await Self.rig(here) { q in for _ in 0..<400 where here.reads == 0 { try? await Task.sleep(for: .milliseconds(5)) }; here.read = true; return Answer(req: q.id, text: "", data: Wire.value(PastAnswer(chats: []))) }; defer { r.done() }
        let a = await r.ask("before", ["q": "signing"]), v = try Wire.decode(PastAnswer.self, from: #require(a.data)); #expect(a.outcome == .partial && v.stillReading == ["pro"], "\(a.text)")
        let b = await r.ask("before", ["q": "signing"]); #expect(b.outcome == .complete, "\(b.text)")
    }
    /// A chat in constant use has always grown since. That is no reason to look at every chat again every five minutes.
    @Test func everyChatIsLookedAtOnceAfterAStartAlsoWhileOneGrows() async throws {
        let here = Index("pro", []); here.changed = 1; let r = try await Self.rig(here) { Answer(req: $0.id) }; defer { r.done() }; let s = Self.scheduler(r, here)
        here.done = false; await s.indexIfDue(); await s.indexIfDue(); #expect(here.looks == 2, "not all of them were looked at yet"); here.done = true; await s.indexIfDue(); await s.indexIfDue(); #expect(here.looks == 3)
    }
    @Test func aChatThatHasGoneIsNotOfferedToOpen() async throws {
        var kept = Self.chat("pro", "kept-id", 3), lost = Self.chat("pro", "lost-id", 2), far = Self.chat("mini", "far-id", 2); kept.gone = true; kept.saved = "v_1"; kept.savedIn = "ssd"; lost.gone = true; far.gone = true; far.saved = "v_2; rm"; far.savedIn = "Desk\n/Users/sam"; let there = far
        let here = Index("pro", [kept, lost, Self.chat("pro", "open-id", 2)]), r = try await Self.rig(here) { Answer(req: $0.id, text: "", data: Wire.value(PastAnswer(chats: [there]))) }; defer { r.done() }; try await r.ctx.config.update { $0.roots = [StorageRoot(id: "ssd", title: "Desk SSD", kind: .local, driveID: nil, path: "/Volumes/made-up")] }
        let a = await r.ask("before", ["q": "signing fails over ssh", "limit": 9]), v = try Wire.decode(PastAnswer.self, from: #require(a.data))
        #expect(a.text.contains("MacAgentHelper restore v_1 --to NEW-FOLDER") && a.text.contains("Desk SSD") && !a.text.contains("ID kept-id") && !a.text.contains("ID lost-id") && !a.text.contains("ID far-id") && a.text.contains("ID open-id") && a.text.contains("no saved copy is known"), "\(a.text)")
        let f = try #require(v.chats.first { $0.run == "far-id" }); #expect(f.gone == true && f.saved == nil && !"\(f)".contains("Users") && v.chats.first { $0.run == "kept-id" }?.savedIn == "Desk SSD", "\(f)")
    }
    @Test func aQuestionFromAnotherMacStaysHereAndNothingIsKept() async throws {
        let here = Index("pro", [Self.chat("pro", "here", 2)]), r = try await Self.rig(here) { q in Issue.record("passed on"); return Answer(req: q.id) }; defer { r.done() }
        let a = await r.ask("before", ["q": "zebra crossing", "not": "s9"], as: Rig.far, via: "mini"); #expect(a.error == nil && here.asked.first?.1 == "s9")
        for t in try await r.ctx.db.run("SELECT name FROM sqlite_master WHERE type='table'").compactMap({ $0["name"]?.string }) { for row in try await r.ctx.db.run("SELECT * FROM \"\(t)\"") { #expect(!"\(row)".contains("zebra")) } }
    }
}

/// The start hook and what it points to.
struct HookWordsTests {
    /// Whatever the start line names is in the answer it sends the agent to. A new word in hook.sh needs a row here.
    @Test func whatTheHookNamesIsInShow() async throws {
        let hook = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "packaging/agent/hook.sh"), encoding: .utf8)
        let words = try #require(hook.firstMatch(of: #/item='\(([^)]*)\)'/#)).1.split(separator: "|").map(String.init)
        let r = try await Rig(); defer { r.done() }; await r.fill(); let ok = await r.hub.fleet()
        func show(_ f: (inout FleetSnapshot) -> Void) -> String { var x = ok; f(&x); return Router.today(x, note: nil).text }
        func no(_ f: inout FleetSnapshot, _ what: String, _ text: String) { f.macs[0].host?.readings = MacReadings(room: Room(answer: .no, reasons: [.init(what: what, text: text, severe: true)], since: Date())) }
        var full = ReviewTests.account("claude/a", "Work"); full.limits.value?[0].usedPercent = 97
        let said: [String: (String, String)] = [
            "check account limits": (show { $0.accounts = [full] }, "Week 97%"),
            "low disk space": (show { for i in $0.macs[0].drives.indices { $0.macs[0].drives[i].freeBytes = 1 } }, "below its minimum"),
            "Mac overloaded": (show { $0.macs[0].host?.load1 = 900 }, "overloaded"),
            "Mac offline": (show { $0.macs[0].network = NetworkInfo(online: false, interface: "", vpnActive: false, unasReachable: nil) }, "it is offline"),
            "Mac too hot": (show { no(&$0, "heat", "critically hot and slowed down") }, "critically hot"), "low battery": (show { no(&$0, "battery", "on battery at 8%") }, "on battery at 8%"),
            "macOS limits near": (show { no(&$0, "limits", "close to the macOS limit on open files") }, "the macOS limit on"), "Mac unavailable": (show { no(&$0, "later", "a reason from a newer version") }, "room for another agent: no"),
            "VPN failed": (show { $0.macs[0].proxy?.state = .failed }, "The VPN is not working")]
        #expect(Set(words) == Set(said.keys)); for (w, (text, part)) in said { #expect(text.contains(part), "\(w): \(text)") }
        #expect(!hook.contains("backup"))
    }
    @Test func historyThatWasNeverSavedIsOneCalmLine() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); var f = await r.hub.fleet()
        f.macs[0].backup = BackupStatus(running: false, destination: nil, lastFinished: nil, sources: [], health: .unknown, message: BackupStatus.never)
        let a = Router.today(f, note: nil); #expect(a.text.components(separatedBy: "History not saved").count == 2 && !a.text.contains("problem") && !a.facts.contains { $0.what == "warnings" && "\($0)".contains("istory") }, "\(a.text)")
    }
}
