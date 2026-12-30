import Foundation
import Testing
@testable import AppUI
import HelperCore

/// History and Reviews: what a chat is said to be, what is asked for, and what is never guessed.
@Suite @MainActor struct ChatTests {
    let now = Date(timeIntervalSince1970: 1_798_300_800 + 43_200)
    private func fact(_ id: String = "r", _ change: (inout RunFact) -> Void = { _ in }) -> RunFact { var f = RunFact(mac: "pro", run: id, provider: .claude); f.lastRequest = now.addingTimeInterval(-600); f.started = now.addingTimeInterval(-4200); change(&f); return f }
    private let names = ChatLine.Names(accounts: ["claude/a": "Studio"], macs: ["pro": "Pro", "mini": "mini"], me: "pro")
    private func detail(_ f: RunFact, copies: HistoryReport? = nil, live: [AgentRun] = []) -> ChatDetail { ChatDetail(f, title: "T", names: names, subs: nil, live: live, accounts: [], copies: copies, now: now) }

    // MARK: One chat in words
    @Test func whatIsNotKnownIsSaid() {
        let l = ChatLine(fact(), title: nil, names: names, now: now)
        #expect(l.account == ChatWords.notKnown && l.model == ChatWords.notKnown && l.app == ChatWords.notKnown && l.tokens == ChatWords.notKnown && l.reason == say("Chat.stop.unknown") && l.isUntitled && l.count == -1)
        let d = detail(fact()); #expect(d.about.contains { $0.contains(ChatWords.noReport) } && d.accountNote == ChatWords.accountUnknown && d.limitNotes == [ChatWords.noLimits] && d.loadNote == ChatWords.noLoad && d.cost == nil && d.saved == ChatWords.savedUnknown)
        #expect(d.work.contains { $0.value == ChatWords.tokensNotKnown + "." })
    }
    @Test func aStopIsSaidBeforeAClaim() {
        #expect(ChatLine.result(fact { $0.stop = .limit; $0.claim = "done" }) == (say("Chats.result.stopped"), .used)); #expect(ChatLine.result(fact { $0.stop = .finished; $0.claim = "done" }) == ("Done", .plain)); #expect(ChatLine.reason(fact { $0.stop = .limit; $0.claim = "done" }) == say("Chat.stop.limit") && ChatLine.reason(fact { $0.stop = .finished; $0.claim = "done" }) == "Reported done")
        #expect(ChatLine.result(fact { $0.stop = .finished; $0.claim = "needs-owner" }).1 == .asks); #expect(ChatLine.result(fact { $0.stop = .finished }) == ("Done", .plain))
        // The column is read at a glance: nothing in it is longer than a few words.
        for s in [RunStop.finished, .limit, .error, .interrupted, .open, .unknown] { for c in [nil, "done", "failed", "partial", "needs-owner"] { #expect(ChatLine.result(fact { $0.stop = s; $0.claim = c }).0.split(separator: " ").count <= 3) } }
        #expect(detail(fact { $0.stop = .finished; $0.claim = "done" }).about == ["The agent reported it done."])
    }
    @Test func priceFloorsReachTheHeaderGroupAndTimeline() throws {
        let a = fact("a") { $0.tokens = .init(input: 100); $0.usd = 12.99 }
        let b = fact("b") { $0.tokens = .init(input: 20) }
        var p = a; p.usdPartial = true
        let floor = say("Panel.money.atLeast", Figures.dollars(12))
        func group(_ f: [RunFact]) -> String? {
            ChatGroup(f, title: { _ in nil }, names: names, now: now).facts.first { $0.id == DashWords.estimate }?.value
        }
        #expect(group([a, b]) == floor && group([p]) == floor && group([b]) == nil)
        #expect(group([a]) == Figures.dollars(12.99))
        #expect(ChatWords.estimate(0.002, partial: true).contains(say("Usage.partial")))
        let q = ChatQuery(), store = DashPreview.agents.store(at: now), reads = store.chats.reads
        var s = ChatPreview.summary([p], q, now); s.total.usd = 12.99; s.total.usdPartial = true
        reads.keep(s, for: q, now: now)
        let days = try #require(ChatDays(q, reads, now: now))
        #expect(days.under(nil).contains(floor))
        let story = try #require(ChatStory(p, line: nil, subs: [], called: [:], hue: .orange, now: now))
        #expect(story.caption.contains(floor))
    }

    @Test func onlyTheErrorCountsAsBad() {
        let limit = fact("l") { $0.stop = .limit }, error = fact("e") { $0.stop = .error }
        #expect(ChatLine.result(error).1 == .bad && ChatGroup([limit, error], title: { _ in nil }, names: names, now: now).facts.contains { $0.id == say("ChatDetail.stoppedOrFailed") && $0.value == 1.formatted() })
    }
    @Test func theLimitBelongsToTheAccount() {
        let d = detail(fact { $0.account = "claude/a"; $0.accountProof = .session; $0.limits = [RunLimit(account: "claude/a", window: "week", before: 42, after: 51, others: 3)] })
        #expect(d.limits.map(\.words) == ["Week limit went from 42% to 51% during this chat."] && d.limitNotes == ["3 other chats used this account."])
        let r = detail(fact { $0.account = "claude/a"; $0.accountProof = .session; $0.limits = [RunLimit(account: "claude/a", window: "week", before: 96, after: 4, reset: true)] }); #expect(r.limits[0].wasReset && !r.limits[0].words.contains("96") && r.limits[0].words.contains("reset during this chat"))
        #expect(r.limitNotes == [ChatWords.others(nil)])
        let m = detail(fact { $0.account = "claude/a"; $0.accountProof = .mixed; $0.limits = [RunLimit(account: "claude/a", window: "week", before: 1, after: 2, others: 0), RunLimit(account: "claude/b", window: "week", before: 3, after: 4, others: 0)] })
        #expect(m.account == say("Chat.twoAccounts") && m.accountNote == ChatWords.mixed(2) && !m.isAccountKnown && m.limits[0].words.hasPrefix("Studio: "))
        // What is known of the accounts is said, in the table and beside it.
        func used(_ ids: String..., proof: AccountProof) -> RunFact { fact { f in f.accountProof = proof; f.accounts = ids.map { .init(id: $0, requests: 1, tokens: 1) } } }
        func said(_ f: RunFact) -> [String?] { let d = detail(f); return [ChatLine(f, title: nil, names: names, now: now).account, d.account, d.accountNote] }
        #expect(said(used("claude/a", "", proof: .unknown)) == ["Partly Studio", "Partly Studio", ChatWords.restUnknown])
        #expect(said(used("claude/a", "claude/b", proof: .mixed)) == ["Studio and claude/b", "Studio and claude/b", ChatWords.mixed(2)])
        #expect(said(used("claude/b", "", "claude/a", "claude/c", proof: .mixed)) == ["Partly claude/b +2", "Partly claude/b, Studio and claude/c", ChatWords.restUnknown])
        #expect(detail(fact { $0.usd = 3.2 }).cost == ChatWords.cost("$3.20")); #expect(detail(fact { $0.usd = 3.2; $0.usdPartial = true }).cost == ChatWords.costAtLeast("$3.20"))
    }
    @Test func onlyThisMacsChatsCanBeCarriedOn() {
        let id = "5b1c7a90-1f7e-4c38-9a40-7d2f0a5c1e01"
        #expect(detail(fact(id) { $0.app = "Claude Code" }).way.resume == "claude --resume \(id)"); #expect(detail(fact(id) { $0.mac = "mini"; $0.app = "Claude Code" }).way == .init())
        #expect(detail(fact("x; rm -rf ~")).way.resume == nil); #expect(detail(fact(id) { $0.parent = "p" }).way.resume == nil); #expect(detail(fact(id) { $0.app = "T3 Code" }).way.bundle == "com.t3tools.t3code")
        // One live agent fits, two do not.
        func live(_ n: Int32) -> AgentRun { var r = AgentRun(id: "\(n)", pid: n, tool: "claude", host: "Terminal", project: "P", startedAt: now, cpuPercent: 0, busy: true); r.product = nil; return r }
        #expect(detail(fact { $0.stop = .open; $0.project = "P" }, live: [live(7)]).way.pid == 7); #expect(detail(fact { $0.stop = .open; $0.project = "P" }, live: [live(7), live(8)]).way.pid == nil)
    }

    // MARK: The list
    @Test func titlesAreSortedAsMacOSDoesAndFoundInAnyForm() {
        let all = ["Zebra", "éclair", "chat 10", "chat 9", "內存洩漏", "ﾒﾓﾘ"].enumerated().map { i, t in ChatLine(fact("r\(i)"), title: t, names: names, now: now) }
        var r = ChatRows(); r.key = .title; r.isUp = true; #expect(r(all).map(\.title).filter { $0 != "內存洩漏" && $0 != "ﾒﾓﾘ" } == ["chat 9", "chat 10", "éclair", "Zebra"])
        for (q, t) in [("内存", "內存洩漏"), ("メモリ", "ﾒﾓﾘ"), ("ECLAIR", "éclair")] { r.search = q; #expect(r(all).map(\.title) == [t], "\(q)") }
    }
    @Test func tenThousandAreFoundAndSortedQuickly() {
        let all = ChatPreview.facts(now, count: 10_000, days: 300), t = ChatPreview.titles(all), n = names, at = now, c = ContinuousClock()
        var lines: [ChatLine] = []; let made = c.measure { lines = all.map { ChatLine($0, title: t[$0.run], names: n, now: at) } }
        var r = ChatRows(); r.key = .tokens; var out: [ChatLine] = []; let sorted = c.measure { out = r(lines) }; r.search = "EXPORT"; let found = r(lines)
        #expect(out.count == 10_000 && zip(out, out.dropFirst()).allSatisfy { $0.count >= $1.count }); #expect(!found.isEmpty && found.allSatisfy { $0.title.lowercased().contains("export") })
        #expect(made < .seconds(10) && sorted < .seconds(5), "\(made) and \(sorted), away from the main thread")
    }
    @Test func subAgentsStandUnderTheirChat() throws {
        let s = DashPreview.agents.store, c = s.chats, id = try #require(c.rows.first?.id), n = c.rows.count; #expect(!c.rows.contains { $0.isSub })
        c.unfold(id); #expect(c.rows.count == n + 4 && c.rows[1...4].allSatisfy { $0.isSub }); c.sort = [KeyPathComparator(\ChatLine.count, order: .reverse)]; let i = try #require(c.rows.firstIndex { $0.id == id }); #expect(c.rows[i + 1].isSub)
        c.unfold(id); #expect(c.rows.count == n)
    }
    @Test func filtersComeFromTheWholePeriodAndCanBeCleared() throws {
        let s = DashPreview.narrowed.store, c = s.chats; #expect(!c.rows.isEmpty && c.rows.allSatisfy { $0.reason == say("Chat.stop.limit") } && Set(c.rows.map(\.account)).count == 1)
        let app = try #require(c.menus.first { $0.id == .app }), stop = try #require(c.menus.first { $0.id == .stop }); #expect(app.choices.count > 2 && app.chosen == nil && stop.title == say("Chat.stop.limit") && stop.choices.count > 2)
        #expect(ReviewRequest.shown(.month, only: ["result is “Reached a limit”"]).text.contains("only where result is")); c.clear(); #expect(!s.place.chats.isNarrowed && s.place.chats.span == .month)
    }
    @Test func aPartlyKnownAccountIsFoundUnderBoth() {
        let s = DashPreview.agents.store, c = s.chats, f = ChatPreview.facts(now)
        for v in ["claude/a", ChatQuery.unknown] { var q = ChatQuery(); q.only = [.account: v]; #expect(ChatPreview.matching(f, q, now).contains { $0.run == "r8" }) }
        #expect(c.rows.contains { $0.account == "Partly Team A" } && c.rows.contains { $0.account == "Team A and Team B" })
        c.only(.account, ChatQuery.unknown); #expect(c.menus.first { $0.id == .account }?.title == say("Chat.accountNotWhole") && c.request.text.contains(say("Chat.accountNotWhole")))
    }
    @Test func backBringsTheFiltersBack() { let s = DashPreview.agents.store; s.chats.only(.app, "T3 Code"); s.go(.accounts); s.back(); #expect(s.part == .chats && s.place.chats.only == [.app: "T3 Code"]) }
    @Test func anEmptyPeriodAndNothingAtAllDiffer() { let none = DashPreview.noChats.store, s = DashPreview.noMatch.store, c = s.chats; #expect(!none.chats.hasAny); #expect(c.hasAny && c.isAnswered && c.rows.isEmpty) }
    @Test func theQuestionNamesWhatIsUnknown() {
        var q = ChatQuery(); q.only = [.account: ChatQuery.unknown, .stop: "limit"]; let a = q.asked(now); #expect(a.account == "unknown" && a.stop == "limit" && a.to.timeIntervalSince(a.from) > 6.9 * 86400 && !a.subagents)
        q = ChatQuery(); q.picked = ["pro/a"]; q.pickedSpan = now..<now.addingTimeInterval(1); let b = q.asked(now); #expect(b.runs == ["pro/a"] && b.subagents)
    }
    @Test func aGapInTheFiguresIsNamed() { let s = DashPreview.agents.store, f = s.chats.foot; #expect(f.notes.contains { $0.contains("Air") } && f.notes.contains { $0.contains("92%") } && f.notes.count > 2) }

    @Test func theStoryCursorBelongsToOneChat() throws {
        let s = DashPreview.run.store(at: now), c = s.chats, cursor = c.storyCursor
        let first = try #require(c.detail), other = try #require(c.reads.lists[c.query]?.facts.first { $0.id != first.id })
        cursor.preview = 0.8; cursor.anchor = 0.1; cursor.pinned = 0.3
        c.named(first.run, "A new title")
        #expect(c.detail?.title == "A new title" && cursor.at == 0.3)
        c.choose([other.id])
        #expect(c.detail?.id == other.id && cursor.at == nil && cursor.anchor == nil)
        cursor.pinned = 0.6; cursor.preview = 0.2
        s.chats.choose([])
        #expect(c.detail == nil && cursor.at == nil)
    }

    // MARK: The days
    @Test func theDaysAddUpToEveryChat() throws {
        let s = DashPreview.agents.store, c = s.chats, d = try #require(c.days), all = try #require(c.reads.sums[ChatQuery()]).value; #expect(d.bars.count == 7 && d.bars.reduce(0) { $0 + $1.chats } == all.total.chats && d.total == all.total.chats && d.marked == nil)
        #expect(ChatDays.day("2026-12-24", .current) == Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24)))
    }
    @Test func aDayIsPickedAndTheWholePeriodStaysDrawn() throws {
        let s = DashPreview.oneDay.store(at: now), c = s.chats, d = try #require(c.days); #expect(d.marked != nil && d.bars.count == 30 && d.total == c.rows.count { !$0.isSub } && d.total < d.bars.reduce(0) { $0 + $1.chats })
        let day = d.bars[try #require(d.marked)], last = try #require(d.bars.last)
        #expect(day.sum < last.sum)
        #expect(d.spoken(nil) == PanelWords.join([day.title, ChatWords.chats(day.chats), Figures.tokens(day.sum)]))
        #expect(d.spoken(last.id) == PanelWords.join([last.title, ChatWords.chats(last.chats), Figures.tokens(last.sum)]))
        c.day(nil); #expect(!s.place.chats.isNarrowed && s.place.chats.span == .month)
    }
    @Test func aMissingCountAndARecordedZeroSoundDifferent() throws {
        let s = DashPreview.agents.store(at: now), r = s.chats.reads, q = ChatQuery(), start = q.range(now).lowerBound
        let first = fact("missing") { $0.started = start; $0.lastRequest = start + 60 }
        let last = fact("zero") { $0.started = self.now; $0.lastRequest = self.now; $0.tokens = RunTokens() }
        r.keep(ChatPreview.summary([first, last], q, now), for: q, now: now)
        let d = try #require(ChatDays(q, r, now: now)), end = try #require(d.bars.last)
        #expect(d.question == say("Chats.head.question"))
        #expect(d.spoken(0) == PanelWords.join([d.bars[0].title, ChatWords.chats(1), ChatWords.tokensNotKnown]))
        #expect(d.spoken(end.id) == PanelWords.join([end.title, ChatWords.chats(1), Figures.tokens(0)]))
    }
    @Test func theDayActionMatchesTheFilterAndSkipsEmptyDays() throws {
        let s = DashPreview.agents.store(at: now), c = s.chats, cursor = c.dayCursor, q = ChatQuery()
        let only = fact { $0.lastRequest = self.now }
        c.reads.keep(ChatPreview.summary([only], q, now), for: q, now: now)
        let d = try #require(ChatDays(q, c.reads, now: now)), day = try #require(d.bars.last)
        let stops = d.points(d.bars.map(\.sum)).map(\.x)
        cursor.preview = 0
        let empty = d.input(cursor, stops: stops, pick: c.day)
        #expect(empty.question == say("Chats.head.chatsQuestion") && empty.clickTitle == nil)
        cursor.preview = 1
        let show = d.input(cursor, stops: stops, pick: c.day)
        #expect(show.clickTitle == DashWords.showDay)
        show.click?(1)
        #expect(c.query.day == day.from..<day.to)
        let filtered = try #require(ChatDays(c.query, c.reads, now: now))
        cursor.pinned = 1; cursor.preview = 0
        let remove = filtered.input(cursor, stops: stops, pick: c.day)
        #expect(remove.clickTitle == DashWords.remove(day.title))
        remove.click?(1)
        #expect(s.place.chats.day == nil)
    }
    @Test func aYearIsDrawnByTheWeek() throws {
        let f = ChatPreview.facts(now, count: 400, days: 300), r = ChatReads(model: AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), series: [:])); var q = ChatQuery(); q.span = .year
        r.keep(ChatPreview.summary(f, q, now), for: q, now: now); let d = try #require(ChatDays(q, r, now: now)); #expect(d.bars.count == 53 && d.bars.reduce(0) { $0 + $1.chats } == ChatPreview.matching(f, q, now).count)
    }

    // MARK: Projects
    @Test func aProjectIsShownWithWhatItUsedAndKeepsItsColour() throws {
        let s = DashPreview.agents.store, c = s.chats, p = try #require(c.projects.first { $0.name == "Agent Helper" }); #expect(p.name == "Agent Helper" && !p.isFolder && p.tokens > 0 && c.canSort && c.projects.contains { $0.isFolder } && c.noProject ?? 0 > 0)
        #expect(Set(c.projects.map { c.colour(of: $0.name) }).count == c.projects.count); #expect(ProjectInk.chosen("#3B82F6") == ProjectInk.chosen("#3B82F6") && ProjectInk.chosen("nonsense") == nil)
        let a = ProjectInk.colours([("A", nil), ("B", nil)]), b = ProjectInk.colours([("B", nil), ("A", nil)]); #expect(a == b && a["A"] != a["B"])
    }
    /// Many at once, in the list and in the totals, before the helper has answered.
    @Test func chatsMoveAtOnceEverywhere() throws {
        let s = DashPreview.agents.store, c = s.chats, to = try #require(c.projects.first { $0.name == "Agent Helper" }), from = try #require(c.projects.first { $0.name == "Website" }), ids = Set(c.rows.filter { $0.project == "Website" }.prefix(3).map(\.id)), sum = ids.compactMap { c.known($0)?.tokens?.total }.reduce(0, +)
        s.chats.choose(ids); #expect(c.group?.projects == ["Website"]); _ = c.drag(try #require(ids.first)); #expect(c.dragging == ids); #expect(c.dropped(into: to))
        #expect(c.rows.filter { ids.contains($0.id) }.allSatisfy { $0.project == "Agent Helper" } && c.moved?.count == 3 && c.group?.projects == ["Agent Helper"] && c.dragging.isEmpty)
        #expect(c.projects.first { $0.id == to.id }?.tokens == to.tokens + sum && c.projects.first { $0.id == from.id }?.tokens == from.tokens - sum)
        #expect(!c.dropped(into: to), "nothing is under the pointer any more")
    }
    /// Beside "3 chats" the projects say what those three used, and never what the whole period did.
    @Test func projectsFollowTheOtherFilters() throws {
        let s = DashPreview.narrowed.store, c = s.chats, p = try #require(c.projects.first { $0.name == "Website" }), mine = c.rows.filter { $0.project == "Website" && !$0.isSub }
        #expect(!mine.isEmpty && c.tokens(of: p) == mine.compactMap { c.known($0.id)?.tokens?.total }.reduce(0, +) && c.tokens(of: p) != p.tokens)
        let all = DashPreview.agents.store; #expect(all.chats.projects.allSatisfy { all.chats.tokens(of: $0) == $0.tokens })
    }
    @Test func aWholeAnswerTakesThePlaceOfTheOldOne() throws {
        let r = ChatReads(model: AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), series: [:])), q = ChatQuery()
        r.keep(RunFactPage(runs: [fact("a"), fact("b")], next: nil, total: 2), for: q, now: now); r.keep(RunFactPage(runs: [fact("b")], next: nil, total: 1), for: q, now: now); #expect(r.lists[q]?.facts.map(\.run) == ["b"])
        r.keep(RunFactPage(runs: [fact("b"), fact("a")], next: "older", total: 300), for: q, now: now)
        r.keep(RunFactPage(runs: [fact("c"), fact("b")], next: "x", total: 301), for: q, now: now)
        #expect(r.lists[q]?.facts.map(\.run) == ["c", "b", "a"] && r.lists[q]?.next == "older")
        r.keep(RunFactPage(runs: [fact("b"), fact("c")], next: "y", total: 301), for: q, now: now)
        #expect(r.lists[q]?.facts.map(\.run) == ["b", "c", "a"] && r.lists[q]?.next == "older")
    }
    @Test func aBurstLargerThanOnePageLeavesNoGap() throws {
        let r = ChatReads(model: AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), series: [:])), q = ChatQuery()
        let all = (0..<420).map { fact("r\($0)") }
        r.keep(RunFactPage(runs: Array(all[201..<401]), next: "old", total: 219), for: q, now: now)
        r.keep(RunFactPage(runs: Array(all.prefix(200)), next: "fresh", total: 420), for: q, now: now)
        #expect(r.lists[q]?.next == "fresh")
        #expect(!r.append(RunFactPage(runs: Array(all.suffix(19))), for: q, after: "old"))
        #expect(r.append(RunFactPage(runs: Array(all.dropFirst(200)), total: 420), for: q, after: "fresh"))
        #expect(r.lists[q]?.facts.map(\.id) == all.map(\.id))
    }
    @Test func aFinishedChatLeavesTheOpenFilterEvenWithMorePages() {
        let r = ChatReads(model: AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), series: [:]))
        var q = ChatQuery(); q.only[.stop] = "open"
        let all = (0..<202).map { i in fact("r\(i)") { $0.stop = .open } }
        r.keep(RunFactPage(runs: all, total: 202, titles: ["r0":"Finished"]), for: q, now: now)
        let first = RunFactPage(runs: Array(all[1...200]), next: "fresh", total: 201)
        r.keep(first, for: q, now: now)
        #expect(r.lists[q]?.titles.isEmpty == true)
        #expect(r.append(RunFactPage(runs: [all[201]], total: 201), for: q, after: "fresh"))
        r.keep(first, for: q, now: now)
        #expect(r.lists[q]?.facts.map(\.id) == all.dropFirst().map(\.id))
    }
    @Test func trimmingHistoryKeepsTheOriginalTitleActionForASeparateChat() {
        let store = DashPreview.agents.store, chats = store.chats, reads = chats.reads, q = chats.query
        var separate = RunFactPage(runs: [fact("separate")], titles: ["separate":"Chosen"])
        separate.named = ["separate"]; reads.keep(extra: separate)
        reads.keep(RunFactPage(runs: [fact("a")]), for: q, now: now)
        reads.keep(RunFactPage(runs: []), for: q, now: now)
        #expect(chats.isNamed("pro/separate"))
        reads.rename(chat: "separate", to: nil)
        #expect(!chats.isNamed("pro/separate"))
        reads.rest()
        #expect(chats.known("pro/separate") == nil)
    }
    @Test func refreshingAFullHistoryKeepsOnlyTheNewestRowsAndTheirTitles() throws {
        let r = ChatReads(model: AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), series: [:])), q = ChatQuery()
        let all = (0..<ChatReads.most).map { fact("r\($0)") }
        r.keep(RunFactPage(runs: all, next: "old", titles: ["r0":"First", "r9999":"Oldest"]), for: q, now: now)
        r.rename(chat: "r9999", to: "Gone")
        r.keep(RunFactPage(runs: [fact("new"), all[0]], next: "fresh", titles: ["new":"New", "r0":"Changed"]), for: q, now: now)
        let list = try #require(r.lists[q])
        #expect(list.facts.count == ChatReads.most && list.facts.first?.run == "new" && list.facts.last?.run == "r9998")
        #expect(list.next == "fresh" && list.titles == ["new":"New", "r0":"Changed"] && !r.named.contains("r9999"))
        r.keep(RunFactPage(runs: [fact("new")], titles: ["new":"Only"]), for: q, now: now)
        #expect(r.lists[q]?.facts.count == 1 && r.lists[q]?.next == nil && r.lists[q]?.titles == ["new":"Only"])
    }
    @Test func aRequestPromisesNoMoreThanItsFactsReach() {
        #expect(ReviewRequest.shown(.year, only: []).text.contains(ChatWords.span(.quarter)) && ReviewRequest.shown(.year, only: []).text.contains("--range 90d")); #expect(ReviewRequest.chats(["pro/a"], from: Date().addingTimeInterval(-200 * 86400 - 60)).text.contains("--days 202"))
    }
    @Test func aMovedChatLeavesTheListOfItsOldProject() throws {
        let s = DashPreview.agents.store, c = s.chats, f = ChatPreview.facts(now); var q = ChatQuery(); q.only = [.project: "Website"]; ChatPreview.fill(c.reads, q, f, s.clock()); s.narrow { $0 = q }
        let n = c.rows.count, id = try #require(c.rows.first?.id); c.put([id], into: c.projects.first { $0.name == "Agent Helper" }); #expect(c.rows.count == n - 1 && !c.rows.contains { $0.id == id })
    }
    /// The question comes first, with the last copies in it, and only what was shown is cleared.
    @Test func savedCopiesGoOnlyAfterTheQuestionAndComeBack() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chc\(getpid()).s", at = now, saved = Wire.value(DashPreview.copies(at)), facts = [fact("a"), fact("b") { $0.mac = "mini" }]
        let server = try TinyHelper(path) { r in
            seen.add(r)
            switch r.verb {
            case "run-facts": return Answer(req: r.id, data: Wire.value(RunFactPage(runs: facts, next: nil, total: 2)))
            case "run-summary": return Answer(req: r.id, data: Wire.value(RunFactSummary(from: at, to: at, zone: "UTC", total: .init(id: "", chats: 2))))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false)))
            case "history" where r.args["what"] == "clear":
                var p = ClearPlan(place: "unas", title: "UNAS", choice: (try? Wire.decode(ClearChoice.self, from: r.args["choice"] ?? .null)) ?? ClearChoice()); p.last.files = 2; p.last.chats = 1; p.last.bytes = 1000
                if p.choice.lastOnes { p.goes = p.last; p.mark = "m1"; p.from = at; p.to = at }; return Answer(req: r.id, data: Wire.value(p))
            case "history": return Answer(req: r.id, data: saved)
            case "history-set": return Answer(req: r.id, data: Wire.value(ClearedHistory(id: "c1", place: "unas", title: "UNAS", at: at, until: at + 86400, state: r.args["action"] == "clear" ? "held" : "restored", chats: 1, files: 2, bytes: 1000)))
            default: return Answer(req: r.id)
            }
        }
        defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let s = DashStore(model: m, part: .chats), c = s.chats; s.clock = { at }; s.seen(true); await s.reads.loadCopies(); await c.read()
        #expect(c.canClear(["pro/a"]) && !c.canClear(["pro/a", "mini/b"]), "another Mac's copies are its own")
        c.askToClear(["pro/a"]); #expect(try await soon { c.clearing != nil }); let q = try #require(c.clearing); #expect(q.plan.mark == "m1" && q.plan.choice.chats == ["a"] && q.plan.choice.lastOnes && q.words.split(separator: "\n").count == 4 && seen.last("history-set") == nil)
        c.clear(q); #expect(c.clearing == nil); #expect(try await soon { c.cleared != nil }); #expect(seen.last("history-set")?.args["mark"] == "m1" && c.cleared?.isHeld == true && c.cleared?.words.contains("UNAS") == true)
        c.undoClear(); #expect(try await soon { seen.last("history-set")?.args["action"] == "put-back" }); #expect(seen.last("history-set")?.args["id"] == "c1" && c.cleared == nil)
        withExtendedLifetime(s) {}
    }
    /// Copies that one click puts back go at once, as a review does. Nobody is asked first.
    @Test func copiesThatAreNotTheLastGoAtOnceAndComeBack() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chg\(getpid()).s", at = now, saved = Wire.value(DashPreview.copies(at)), facts = [fact("a"), fact("b") { $0.mac = "mini" }]
        let server = try TinyHelper(path) { r in
            seen.add(r)
            switch r.verb {
            case "run-facts": return Answer(req: r.id, data: Wire.value(RunFactPage(runs: facts, next: nil, total: 2)))
            case "run-summary": return Answer(req: r.id, data: Wire.value(RunFactSummary(from: at, to: at, zone: "UTC", total: .init(id: "", chats: 2))))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false)))
            case "history" where r.args["what"] == "clear":
                var p = ClearPlan(place: "unas", title: "UNAS", choice: (try? Wire.decode(ClearChoice.self, from: r.args["choice"] ?? .null)) ?? ClearChoice()); p.goes.files = 2; p.goes.chats = 1; p.goes.bytes = 1000; p.mark = "m1"; p.from = at; p.to = at; return Answer(req: r.id, data: Wire.value(p))
            case "history": return Answer(req: r.id, data: saved)
            case "history-set": return Answer(req: r.id, data: Wire.value(ClearedHistory(id: "c1", place: "unas", title: "UNAS", at: at, until: at + 86400, state: r.args["action"] == "clear" ? "held" : "restored", chats: 1, files: 2, bytes: 1000)))
            default: return Answer(req: r.id)
            }
        }
        defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let s = DashStore(model: m, part: .chats), c = s.chats; s.clock = { at }; s.seen(true); await s.reads.loadCopies(); await c.read()
        c.askToClear(["pro/a"]); #expect(try await soon { c.cleared != nil }); #expect(c.clearing == nil && seen.last("history-set")?.args["mark"] == "m1" && c.cleared?.isHeld == true)
        c.undoClear(); #expect(try await soon { seen.last("history-set")?.args["action"] == "put-back" }); #expect(seen.last("history-set")?.args["id"] == "c1" && c.cleared == nil)
        withExtendedLifetime(s) {}
    }
    @Test func chatsArePutInAProjectAndBackOverARealSocket() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chp\(getpid()).s", at = now, facts = [fact("a") { $0.project = "Old" }, fact("b") { $0.project = "Old"; $0.chat = "whole" }]
        let list = ProjectList(projects: [ProjectRow(id: "project/pr_1", name: "New", colour: "blue")], folders: [ProjectRow(id: "Old", name: "Old", isFolder: true)], foldersLeftOut: 0, total: .init(), none: .init(), from: at, to: at, coverage: .init(), stamp: "1")
        let server = try TinyHelper(path) { r in
            seen.add(r)
            switch r.verb {
            case "run-facts": return Answer(req: r.id, data: Wire.value(RunFactPage(runs: facts, next: nil, total: 2)))
            case "run-summary": return Answer(req: r.id, data: Wire.value(RunFactSummary(from: at, to: at, zone: "UTC", total: .init(id: "", chats: 2))))
            case "projects": return Answer(req: r.id, data: Wire.value(list))
            case "organise": return r.args["project"] != nil ? Answer(req: r.id, error: Failure(.usage, "That name is taken.")) : Answer(req: r.id, data: Wire.value(OrganiseDone(act: "act_1", project: "project/pr_1", chats: 2)))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false)))
            default: return Answer(req: r.id)
            }
        }
        defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let s = DashStore(model: m, part: .chats); s.clock = { at }; s.seen(true); await s.chats.read(); let p = try #require(s.chats.projects.first); #expect(s.chats.canSort && p.name == "New")
        s.chats.put(["pro/a", "pro/b"], into: p); #expect(s.chats.rows.allSatisfy { $0.project == "New" }, "at once")
        #expect(try await soon { s.chats.moved?.act == "act_1" }); #expect(seen.last("organise")?.args["into"] == "project/pr_1" && seen.last("organise")?.args["chats"].flatMap { v -> Set<String>? in if case .array(let a) = v { Set(a.compactMap(\.string)) } else { nil } } == ["a", "whole"])
        s.chats.undoMove(); #expect(try await soon { seen.last("organise")?.args["action"] == "undo" }); #expect(seen.last("organise")?.args["id"] == "act_1" && s.chats.moved == nil)
        #expect(await s.chats.rename(p, to: "Old") == false && s.chats.projects.first?.name == "New", "a name that was not kept changes nothing")
        #expect(await s.chats.rename(p, to: ""), "an empty one is left as it was")
    }

    // MARK: Reading over a real socket
    @Test func openingAndSelectingChatsNeverSendsARating() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chat\(getpid()).s", facts = [fact("a"), fact("b") { $0.verdict = "good" }, fact("c") { $0.mac = "mini" }], at = now
        let server = try TinyHelper(path) { r in
            seen.add(r)
            switch r.verb {
            case "run-facts": return Answer(req: r.id, data: Wire.value(RunFactPage(runs: facts, next: nil, total: 3, coverage: .init())))
            case "run-summary": return Answer(req: r.id, data: Wire.value(RunFactSummary(from: at, to: at, zone: "UTC", total: .init(id: "", chats: 3))))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false)))
            default: return Answer(req: r.id)
            }
        }
        defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let s = DashStore(model: m, part: .chats); s.clock = { at }; s.seen(true); await s.chats.read()
        #expect(seen.last("run-facts")?.args["titles"] == true && seen.last("run-summary")?.args["zone"] != nil && s.chats.rows.count == 3)
        s.chats.choose(["pro/a", "pro/b"]); #expect(s.chats.group?.ids.count == 2)
        s.chats.choose(["pro/b"]); #expect(s.chats.detail?.id == "pro/b" && seen.count("verdict") == 0)
    }

    /// Two other Macs: “mini” replies, and “air” does not.
    private func fleet(_ path: String, _ seen: Seen, _ far: @escaping @Sendable (Request) -> Answer) throws -> TinyHelper {
        let facts = [fact("a"), fact("c") { $0.mac = "mini" }, fact("d") { $0.mac = "mini"; $0.verdict = "good" }, fact("e") { $0.mac = "air" }], at = now
        return try TinyHelper(path) { r in
            seen.add(r); if r.args["on"] != nil { return far(r) }
            switch r.verb {
            case "run-facts": return Answer(req: r.id, data: Wire.value(RunFactPage(runs: r.args["parent"] == nil ? facts : [], total: 4, titles: ["a": "Own title"])))
            case "run-summary": return Answer(req: r.id, data: Wire.value(RunFactSummary(from: at, to: at, zone: "UTC", total: .init(id: "", chats: 4))))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false)))
            default: return Answer(req: r.id)
            }
        }
    }
    private func soon(_ f: () -> Bool) async throws -> Bool { for _ in 0..<3000 where !f() { try await Task.sleep(for: .milliseconds(10)) }; return f() }
    @Test func titlesOfTheOtherMacsAreAskedForOnceAndForgotten() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "cht\(getpid()).s"; let far = Seen()
        let server = try fleet(path, seen) { r in far.add(r); return Answer(req: r.id, data: Wire.value(RunFactPage(runs: [], titles: ["c": "Render the short films", "zz": "Not asked for"]))) }; defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let s = DashStore(model: m, part: .chats), at = now; s.clock = { at }; s.seen(true); await s.chats.read()
        #expect(try await soon { s.chats.rows.contains { $0.title == "Render the short films" } }); let ask = try #require(far.last("run-facts")); #expect(far.count("run-facts") == 1 && ask.args["on"] == "mini" && ask.args["titles"] == true && ask.args["runs"] == .array(["c", "d"]))
        func title(_ id: String) -> ChatLine? { s.chats.rows.first { $0.id == id } }
        #expect(title("pro/a")?.title == "Own title" && title("mini/d")?.isUntitled == true && title("air/e")?.isUntitled == true); #expect(s.chats.reads.away == ["mini/c": "Render the short films"])
        s.chats.choose(["mini/c"]); #expect(s.chats.detail?.title == "Render the short films"); await s.chats.read(); #expect(far.count("run-facts") == 1, "asked once")
        s.seen(false); #expect(!s.chats.reads.away.isEmpty, "a covered window keeps what it shows"); _ = s.closed(); #expect(s.chats.reads.away.isEmpty); s.seen(true); await s.chats.read(); #expect(try await soon { far.count("run-facts") == 2 })
    }
    /// A title is made from the first request, and its own Mac reads that a little later than the chat. So a chat that had none is asked for again, each time after a longer wait, and one that has its title is not.
    @Test func aChatWithoutATitleYetIsAskedForAgain() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "cha\(getpid()).s", far = Seen()
        let server = try fleet(path, seen) { r in far.add(r); return Answer(req: r.id, data: Wire.value(RunFactPage(runs: [], titles: far.count("run-facts") < 3 ? ["c": "Render the short films"] : ["d": "Sort the takes"]))) }; defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let r = ChatReads(model: m), c = fact("c") { $0.mac = "mini" }; var d = fact("d") { $0.mac = "mini" }; let at = now; d.lastRequest = at - 60
        func ask(_ seconds: Double) async -> Bool { await r.nameAway([c, d], own: [:], now: at + seconds) }
        #expect(await ask(0)); #expect(far.last("run-facts")?.args["runs"] == .array(["c", "d"]) && r.away == ["mini/c": "Render the short films"])
        #expect(await ask(59) == false && far.count("run-facts") == 1)
        #expect(await ask(61) == false); #expect(far.count("run-facts") == 2 && far.last("run-facts")?.args["runs"] == .array(["d"]), "only the one that has none")
        #expect(await ask(200) == false && far.count("run-facts") == 2, "the second wait is five minutes")
        #expect(await ask(362)); #expect(far.count("run-facts") == 3 && r.away["mini/d"] == "Sort the takes"); #expect(await ask(9000) == false && far.count("run-facts") == 3)
    }
    /// A Mac that has not read the file of a new agent yet knows none of the chats asked for and answers without titles. It is not silent. One that knows them and sends none runs an older version and is left alone.
    @Test func aMacThatDoesNotKnowTheChatYetIsAskedAgain() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chk\(getpid()).s", far = Seen()
        let server = try fleet(path, seen) { r in
            far.add(r); if r.args["runs"] == .array(["c"]) { return Answer(req: r.id, data: Wire.value(RunFactPage(runs: [], total: 1))) }
            return Answer(req: r.id, data: Wire.value(far.count("run-facts") == 1 ? RunFactPage(runs: [], total: 0) : RunFactPage(runs: [], total: 1, titles: ["d": "Sort the takes"])))
        }; defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let r = ChatReads(model: m), older = ChatReads(model: m), c = fact("c") { $0.mac = "mini" }, d = fact("d") { $0.mac = "mini" }, at = now
        #expect(await r.nameAway([d], own: [:], now: at) == false); #expect(await r.nameAway([d], own: [:], now: at + 61)); #expect(far.count("run-facts") == 2 && r.away["mini/d"] == "Sort the takes")
        for later in [100.0, 161, 1000, 9000] { #expect(await older.nameAway([c], own: [:], now: at + later) == false) }; #expect(far.count("run-facts") == 3, "the older one is asked once")
    }
    /// One that never gets a title costs four questions, and more only while it goes on.
    @Test func aChatThatNeverHasATitleIsLeftAlone() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chn\(getpid()).s", far = Seen()
        let server = try fleet(path, seen) { r in far.add(r); return Answer(req: r.id, data: Wire.value(RunFactPage(runs: [], titles: [:]))) }; defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let r = ChatReads(model: m), at = now; var d = fact("d") { $0.mac = "mini" }; d.lastRequest = at - 60
        for minute in 0..<1440 { #expect(await r.nameAway([d], own: [:], now: at + Double(minute) * 60) == false) }
        #expect(far.count("run-facts") == 4); d.lastRequest = at + 86_000
        for minute in 1440..<1500 { _ = await r.nameAway([d], own: [:], now: at + Double(minute) * 60) }; #expect(far.count("run-facts") == 5)
    }
    /// They are in memory only while the window is open. The rows, the open chat and Overview were made with them, so those go too.
    @Test func closingTheWindowLeavesNoTitleOfAnotherMac() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chx\(getpid()).s", secret = "Render the short films"
        let server = try fleet(path, seen) { r in Answer(req: r.id, data: Wire.value(RunFactPage(runs: [], titles: ["c": secret]))) }; defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let s = DashStore(model: m, part: .chats, defaults: nil), at = now; s.clock = { at }; s.seen(true); await s.chats.read()
        #expect(try await soon { s.chats.rows.contains { $0.title == secret } }); s.chats.choose(["mini/c"]); #expect(s.chats.detail?.title == secret)
        await s.chats.readWeek(); s.go(.now); #expect("\(s.overview)".contains(secret)); s.go(.chats); s.chats.choose(["mini/c"]); #expect(s.chats.detail?.title == secret)
        let store = s.chats; _ = s.closed(); try await Task.sleep(for: .milliseconds(100))
        for c in [store, s.chats] { #expect(!"\(c.rows) \(c.groups) \(String(describing: c.detail)) \(String(describing: c.group)) \(String(describing: c.story))".contains(secret) && c.reads.away.isEmpty) }
        #expect(!"\(s.overview)".contains(secret) && s.detail == nil && !"\(s.reviews.picture)".contains(secret))
        #expect(store.rows.contains { $0.title == "Own title" }, "what is this Mac's own is there at once the next time")
    }
    @Test func aSilentMacLeavesItsChatsAsTheyWere() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chs\(getpid()).s", far = Seen()
        let server = try fleet(path, seen) { r in far.add(r); return Answer(req: r.id, error: Failure(.peerDown, "mini did not answer.")) }; defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let s = DashStore(model: m, part: .chats), at = now; s.clock = { at }; s.seen(true); await s.chats.read(); #expect(try await soon { far.count("run-facts") == 1 }); try await Task.sleep(for: .milliseconds(100))
        await s.chats.read(); #expect(far.count("run-facts") == 1 && s.chats.rows.first { $0.id == "mini/c" }?.isUntitled == true && s.chats.problem == nil)
    }
    @Test func selectingAcrossMacsDoesNotWriteToAnyMac() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "chr\(getpid()).s", far = Seen()
        let server = try fleet(path, seen) { r in far.add(r); return Answer(req: r.id, data: r.verb == "run-facts" ? Wire.value(RunFactPage(runs: [], titles: [:])) : nil) }; defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); let s = DashStore(model: m, part: .chats); var at = now; s.clock = { at }; s.seen(true); await s.chats.read(); let all: Set = ["pro/a", "mini/c", "mini/d", "air/e"]
        s.chats.choose(all); #expect(Set(s.chats.group?.ids ?? []) == all)
        at = now.addingTimeInterval(60); await s.chats.read()
        #expect(seen.count("verdict") == 0 && far.count("verdict") == 0)
    }

    // MARK: Reviews
    @Test func aRequestNamesCommandsThatExist() {
        let t = ReviewRequest.project("Sam's app").text; #expect(t.contains("MacAgentHelper review --range 30d --project 'Sam'\\''s app' --json") && t.contains("MacAgentHelper review save --title") && !t.contains("MacAgentHelper review export"))
        let c = ReviewRequest.chats(["pro/a", "mini/b"], from: Date().addingTimeInterval(-10 * 86400)).text; #expect(c.contains("run:pro/a\nrun:mini/b") && c.contains("--range 30d") && c.contains("where to resume unfinished work") && c.contains("Do not score chats."))
    }
    @Test func evidenceLeadsToWhatItNames() throws {
        let s = DashPreview.reviews.store, r = try #require(s.reviews.picture.shown); #expect(r.findings.count == 3 && r.open == 2); let f = r.findings[0]; #expect(f.chats.count == 3 && f.limits.first?.id == "claude/b" && f.limits.first?.meter == "5h")
        s.showChats(f.chats, called: "x", r.from, r.to); #expect(s.part == .chats && s.place.chats.picked?.count == 3); s.back(); #expect(s.part == .findings)
        let bare = DashPreview.noReviews.store; #expect(bare.reviews.picture.shown == nil && !bare.reviews.picture.isReading)
    }
    // MARK: Overview
    /// Saving that works goes without saying. Only when something is in its way does Overview give it a line.
    @Test func overviewMentionsSavingOnlyWhenItIsHeld() {
        let s = DashPreview.overview.store; #expect(s.overview.saving == nil && (1...8).contains(s.overview.chats.count))
        var r = s.reads.copies!.value!; r.state = "incomplete"; s.reads.keep(copies: r); s.draw(); #expect(s.overview.saving?.level == .fast)
        s.reads.keep(copies: DashPreview.copies(Date(), on: false)); s.draw(); #expect(s.overview.saving == nil)
    }
}
