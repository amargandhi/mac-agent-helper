import Foundation
import Testing
import HelperCore
@testable import AppUI

private let now = Date(timeIntervalSince1970: 1_798_300_000)
private func at(_ h: Double) -> Date { now.addingTimeInterval(h * 3600) }
private func window(_ id: String, _ used: Double?, gone: Double) -> LimitWindow {
    let d: Double = id == "5h" ? 18000 : 604800
    return LimitWindow(id: id, title: id, usedPercent: used, resetsAt: now.addingTimeInterval(d * (1 - gone / 100)), durationSeconds: d)
}
/// What the helper says of one limit: all used at a time, or so much left at the reset.
private func pace(_ id: String, all at: Date? = nil, lost: Double = 0, _ rate: Double = 10, _ basis: LimitPace.Basis = .live) -> LimitPace {
    var p = LimitPace(windowID: id, code: lost > 0 ? .willNotUse : .willUse, at: now); p.pace = rate; p.paceLow = rate; p.paceHigh = rate; p.basis = basis; p.allUsedAt = at; p.leftAtReset = lost; p.leftLow = lost; p.leftHigh = lost; return p
}
private func account(_ id: String, _ state: Freshness, _ w: [LimitWindow]?, paces: [LimitPace]? = nil) -> AccountUsage {
    var a = AccountUsage(id: id, provider: .claude, displayName: id, limits: Reading(w, state: state, at: now, source: "test")); a.paces = paces; return a
}
private func account(_ id: String, _ w: [LimitWindow]?, paces: [LimitPace]? = nil) -> AccountUsage { account(id, .live, w, paces: paces) }
private func fleet(_ macs: [MacSnapshot], accounts: [AccountUsage] = [], needs: [NeedItem] = []) -> FleetSnapshot { FleetSnapshot(me: "pro", macs: macs, accounts: accounts, needs: needs, events: []) }
private func points(_ v: [Double?], every minutes: Double = 5) -> [SeriesPoint] { v.enumerated().map { SeriesPoint(at: now.addingTimeInterval(Double($0.offset) * minutes * 60), value: $0.element) } }

@Suite struct SeriesShapeTests {
    @Test func stripCoversTheWholeTimeAndKeepsUnknownApart() {
        let p = points([1, 1, 2, 2, nil, nil, 3]), s = SeriesShape.spans(p, from: at(-1), to: p.last!.at.addingTimeInterval(60))
        #expect(s.map(\.state) == [.noRecord, .idle, .working, .noRecord, .waiting])
        #expect(s.first?.from == at(-1))
        #expect(zip(s, s.dropFirst()).allSatisfy { $0.to == $1.from })
    }
    @Test func aLongSilenceIsNotDrawnAsTheLastState() {
        let p = points([2, 2, 2]) + [SeriesPoint(at: at(5), value: 2)]
        #expect(SeriesShape.spans(p, from: now, to: at(5.1)).map(\.state) == [.working, .noRecord, .working])
        #expect(SeriesShape.spans([], from: now, to: at(1)).map(\.state) == [.noRecord])
    }
    @Test func linesBreakAtMissingReadingsAndResets() {
        let p = points([10, 20, nil, 30, 40, 0, 5])
        #expect(SeriesShape.runs(p).map { $0.map(\.value) } == [[10, 20], [30, 40, 0, 5]])
        #expect(SeriesShape.runs(p, breakAtReset: true).map(\.count) == [2, 2, 2])
    }
    @Test func aShortReadKeepsOlderHistory() {
        let recent = Date().addingTimeInterval(-86400)
        let old = Series(id: "a", title: "", unit: "", points: [SeriesPoint(at: recent.addingTimeInterval(-86400), value: 1), SeriesPoint(at: recent.addingTimeInterval(60), value: 2)])
        let new = Series(id: "a", title: "", unit: "", points: [SeriesPoint(at: recent.addingTimeInterval(60), value: 3)])
        #expect(AppModel.joined(old, new, from: recent).points.map(\.value) == [1, 3])
    }
}

private func run(_ id: String, _ tool: String = "claude", host: String = "T3 Code", busy: Bool = true) -> AgentRun { AgentRun(id: id, pid: 7, tool: tool, host: host, project: nil, startedAt: at(-1), cpuPercent: 1, busy: busy) }
private func need(_ id: String, mac: String = "pro", by: String = "claude", cleared: Date? = nil, snoozed: Date? = nil) -> NeedItem { NeedItem(id: id, mac: mac, text: "Which one?", by: by, ref: nil, createdAt: now, clearedAt: cleared, snoozedUntil: snoozed) }
private func disk(_ free: Int64) -> DriveInfo { DriveInfo(id: "d", name: "Macintosh HD", kind: .internal, mountPath: "/", totalBytes: 500_000_000_000, freeBytes: free, keepFreeBytes: 15_000_000_000) }
private func stats(_ a: Room.Answer, _ why: [String] = []) -> HostStats {
    var h = HostStats(cpuPercent: 10, load1: 1, cores: 10, memoryUsedPercent: 50, memoryPressure: "normal", onBattery: false, batteryPercent: 100, ownerIdleSeconds: 1)
    h.readings = MacReadings(room: Room(answer: a, reasons: why.map { .init(what: "x", text: $0) }, since: now)); return h
}
private func proxy(_ s: ProxyStatus.State, block: Bool = true) -> ProxyStatus { ProxyStatus(state: s, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: block, covers: [], message: "") }

@Suite struct PanelFactsTests {
    // MARK: The one thing at the top
    @Test func theWorstThingComesFirst() {
        var mac = MacSnapshot(id: "pro", title: "Pro", drives: [disk(2_000_000_000)], proxy: proxy(.failed))
        let full = [account("a", [window("5h", 97, gone: 40)])]
        #expect(PanelFacts(fleet([mac], accounts: full, needs: [need("n")]), down: true, now: now).alert?.id == "helper")
        #expect(PanelFacts(fleet([mac], accounts: full, needs: [need("n")]), now: now).alerts.map(\.id) == ["vpn", "disk", "item"])
        #expect(PanelFacts(fleet([mac], accounts: full), now: now).alert?.id == "vpn")
        #expect(PanelFacts(fleet([mac], accounts: full), now: now).alerts.map(\.id) == ["vpn", "disk"])
        mac.proxy = proxy(.on)
        #expect(PanelFacts(fleet([mac], accounts: full), now: now).alert?.id == "disk")
        mac.drives = [disk(90_000_000_000)]
        #expect(PanelFacts(fleet([mac]), now: now).alert == nil)
    }
    @Test func aQuestionOpensItsAppOnlyWhenThatIsCertain() {
        func fix(_ runs: [AgentRun], _ n: NeedItem) -> PanelPicture.Fix? { PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro", agents: runs), MacSnapshot(id: "air", title: "Air")], needs: [n]), now: now).alert?.fix }
        #expect(fix([run("1")], need("n")) == .openAgent(pid: 7, host: "T3 Code"))
        #expect(fix([run("1"), run("2", host: "Terminal")], need("n")) == .read)
        #expect(fix([run("1", host: "SSH")], need("n")) == .read)
        #expect(fix([run("1")], need("n", mac: "air")) == .read)
        #expect(fix([run("1", "codex")], need("n")) == .read)
    }
    @Test func oldReadingsAndPassedResetsWarnOfNothing() {
        let mac = MacSnapshot(id: "pro", title: "Pro")
        #expect(PanelFacts(fleet([mac], accounts: [account("a", .lastKnown, [window("5h", 99, gone: 5)])]), now: now).alert == nil)
        #expect(PanelFacts(fleet([mac], accounts: [account("a", [LimitWindow(id: "5h", title: "5 hours", usedPercent: 99, resetsAt: at(-1), durationSeconds: 18000)])]), now: now).alert == nil)
    }
    @Test func snoozedAndClearedNeedsStayQuiet() {
        #expect(PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro")], needs: [need("a"), need("b", cleared: now), need("c", snoozed: at(1)), need("d", snoozed: at(-1))]), now: now).needs.map(\.id) == ["a", "d"])
        let p = PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro")], needs: [need("c", snoozed: at(2)), need("e", snoozed: at(1))]), now: now).picture
        #expect(p.alert == nil && p.alerts == 0 && p.snoozed.map(\.id) == ["e", "c"] && p.snoozed.allSatisfy { $0.until?.hasPrefix("Snoozed until ") == true })
        #expect(PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro")], needs: [need("c", snoozed: at(2))]), down: true, now: now).picture.snoozed.isEmpty)
    }

    // MARK: Accounts
    @Test func theTightestLimitIsTheOneThatRunsOutFirst() {
        let f = PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro")]), now: now)
        func tight(_ a: AccountUsage) -> String? { PanelFacts(fleet(f.fleet.macs, accounts: [a]), now: now).accounts[0].tightest?.id }
        let w = [window("5h", 40, gone: 40), window("week", 60, gone: 70)]
        #expect(tight(account("a", w)) == "week")
        #expect(tight(account("a", w, paces: [pace("5h", all: at(2))])) == "5h")
        #expect(tight(account("a", w, paces: [pace("5h", all: at(3.5))])) == "week")   // after the reset
    }
    @Test func usedAndNearlyUsedAllowancesStayCalm() throws {
        func meter(_ used: Double?, _ gone: Double, _ e: Double? = nil, _ s: Freshness = .live) -> PanelPicture.Meter {
            let a = account("a", s, [window("5h", used, gone: gone)], paces: e.map { [pace("5h", all: at($0))] })
            return PanelFacts(fleet([], accounts: [a]), now: now).accounts[0].meters[0]
        }
        #expect(meter(50, 10).level == .calm && meter(50, 10).lastRead == nil)
        #expect(meter(50, 10, 2).level == .calm && meter(50, 10, 2).allowance?.situation == .early && meter(50, 10).allowance?.rate == nil)
        #expect(meter(50, 10, 0.5).level == .calm)
        #expect(meter(100, 60).level == .calm && meter(100, 60).allowance?.isAllUsed == true)
        #expect(meter(99, 10, 0.5, .lastKnown).level == .old && meter(99, 10, 0.5, .lastKnown).lastRead == nil)
        #expect(meter(nil, 10).level == .old && meter(nil, 10).used == nil && meter(nil, 10).percent.isEmpty)   // never 0%
        #expect(meter(99.9, 60).percent == "99%")                              // never rounded up to full
    }
    @Test func limitsNeverNeedAttention() {
        for used in [95.0, 100] {
            let f = PanelFacts(fleet([], accounts: [account("a", [window("week", used, gone: 10)])]), now: now)
            #expect(f.alerts.isEmpty && f.picture.alerts == 0 && f.accounts.first?.tightest?.level == .calm)
        }
    }
    @Test func aDeadSignInIsANoteOnTheOneRow() {
        var a = account("a", [window("week", 10, gone: 10)]); a.signedInOn = ["pro"]; a.signInAgainOn = ["air", "mini"]
        let rows = PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro"), MacSnapshot(id: "air", title: "Air"), MacSnapshot(id: "mini", title: "mini")], accounts: [a]), now: now).accounts
        #expect(rows.count == 1 && rows[0].macs == "Pro" && rows[0].warning == "Sign in again on “Air” and “mini”")
    }
    @Test func theRouteSaysHowAnAgentIsRun() {
        let r = PanelWords.route
        #expect(r("Codex CLI", "T3 Code") == "Codex CLI in T3 Code" && r("Codex app", "ChatGPT") == "Codex app" && r("Claude Code", "Claude") == "Claude Code in Claude app")
        #expect(r("Codex CLI", "SSH") == "Codex CLI over SSH" && r("Antigravity", "Antigravity") == "Antigravity" && r("Claude Code", nil) == "Claude Code")
    }
    @Test func aLongMacNameIsShortInSecondLinesOnly() {
        func f(_ other: String) -> PanelFacts { PanelFacts(fleet([MacSnapshot(id: "pro", title: "Desk - MacBook Pro"), MacSnapshot(id: "air", title: other)]), now: now) }
        #expect(f("air").short("pro") == "Desk" && f("air").picture.macs.all[0].title == "Desk - MacBook Pro" && f("Desk - Mac mini").short("pro") == "Desk - MacBook Pro")
    }
    @Test func usableAllowancesComeFirstThenUsedThenUnknown() {
        let all = [account("low", [window("week", 10, gone: 10)]), account("unknown", nil), account("old", .lastKnown, [window("week", 99, gone: 10)]), account("full", [window("week", 100, gone: 10)]), account("high", [window("week", 80, gone: 10)]), account("soon", [window("5h", 40, gone: 10)], paces: [pace("5h", all: at(2))])]
        #expect(PanelFacts(fleet([], accounts: all), now: now).accounts.map(\.id) == ["soon", "low", "high", "full", "old", "unknown"])
    }
    /// The menu stands in the order of the times it shows. An order made by hand is kept as it is.
    @Test func theMenuIsInTheOrderOfTheTimesItShows() {
        let all = [account("a", [window("week", 40, gone: 50)]), account("b", [window("week", 20, gone: 75)]), account("c", [window("week", 10, gone: 10), window("5h", 90, gone: 20)]), account("d", [window("week", 100, gone: 99)]), account("e", nil)]
        func ids(_ p: CataloguePanel) -> [String] { PanelFacts(fleet([], accounts: all), panel: p, now: now).picture.accounts.all.map(\.id) }
        // Every one of them has a week, so the rows show the week, and c's ends last although its five hours end first.
        #expect(ids(.init()) == ["b", "a", "c", "d", "e"]); #expect(ids(.init(order: ["usage": ["d", "a"]])) == ["d", "a", "b", "c", "e"])
        var first = CataloguePanel(); first.list = .first; #expect(ids(first) == ["c", "b", "a", "d", "e"])      // the limit that ends first, chosen
        let three = PanelFacts(fleet([], accounts: Array(all.prefix(3))), panel: .init(order: ["usage": ["c", "a"]]), now: now).picture; #expect(three.accounts.all.map(\.id) == ["c", "a", "b"])
        let times = PanelFacts(fleet([], accounts: all), now: now).accounts.prefix(3).compactMap { $0.shown?.to }; #expect(times == times.sorted() && times.count == 3)
    }
    @Test func theLimitIsNamedInAWord() {
        func short(_ id: String, _ d: Double?, _ t: String = "A long name of its own") -> String { LimitWindow(id: id, title: t, usedPercent: 1, resetsAt: nil, durationSeconds: d).short }
        #expect(short("5h", nil) == "5-hour" && short("week", nil) == "Week" && short("x", 18_000) == "5-hour" && short("y", 604_800) == "Week" && short("week-fable", 604_800) == "Fable" && short("month", 2_592_000).count <= 11)
    }
    /// The page of accounts shows the week of each, so it orders them by when that ends, and a shorter limit for one model does not move them.
    @Test func whatEndsFirstIsFirst() throws {
        let extra = window("week-opus", 100, gone: 99)
        let a = account("a", [extra, window("week", 40, gone: 50), window("5h", 20, gone: 60)], paces: [pace("week", all: at(3), 20, .usual), pace("5h", lost: 30)])
        let b = account("b", [window("week", 20, gone: 75)])
        let rows = AllowanceFacts.ordered(PanelFacts(fleet([], accounts: [a, b, account("c", [extra])]), now: now).accounts)
        #expect(rows.map(\.id) == ["b", "a", "c"])
        let week = try #require(rows[1].meters.first { $0.id == "week" }?.allowance)
        #expect(week.rate == 20 && week.isLive == false && week.lost == 0 && week.used == 40)
        #expect(rows[1].meters.count == 3 && AccountsPicture.Row.main(rows[1])?.id == "week" && AccountsPicture.Row.main(rows[2])?.id == "week-opus")
        let hues = ChartColours.hues([b, a], own: ["a": 0x123456])
        #expect(hues["a"]?.own == 0x123456 && hues["b"] == Hue.of(.claude, 1))
    }
    @Test(arguments: ["last", "early", "lost", "track", "late", "plenty", "codex-early", "gap", "few"]) @MainActor func lineFigureAndForecastMeetInOnePoint(_ k: String) throws {
        let it = ChartSamples.allowance(k), l = try #require(AllowanceLine(it)), end = try #require(l.points.last)
        #expect(abs(end.y - it.used! / 100) < 1e-9 && it.pace?.usedNow.map { abs($0 - it.used!) < 1e-9 } ?? true)
        #expect(zip(l.points, l.points.dropFirst()).allSatisfy { $0.x < $1.x })
        if let f = l.forecast { #expect(f.x >= end.x && f.y >= end.y - 1e-9 && f.y <= 1) }
    }
    /// A reading every few minutes for days: near ones are thinned, but the line is never thinned away.
    @Test func manyReadingsAreStillALine() {
        let all = (0...2016).map { UnitPoint2(x: Double($0) / 4032, y: (Double($0) / 50).rounded(.down) / 100) }, s = AllowanceLine.smooth(all, step: 0.008)
        #expect(s.count > 20 && s.count < 130 && s.first == all.first && s.last == all.last); #expect(zip(s, s.dropFirst()).allSatisfy { $0.x < $1.x && $0.y <= $1.y })
        let rest = AllowanceLine.smooth([.init(x: 0, y: 0), .init(x: 0.1, y: 0.2), .init(x: 0.3, y: 0.2), .init(x: 0.5, y: 0.2), .init(x: 0.6, y: 0.4)], step: 0.008)
        #expect(rest.map(\.x) == [0, 0.1, 0.5, 0.6])     // a long rest keeps both its ends, so it stays flat
    }
    @Test func theOutlineAndNoticeUseWhatWillBeLost() throws {
        let w = window("5h", 40, gone: 60)
        let a = account("a", [w], paces: [pace("5h", lost: 35)])
        let p = PanelFacts(fleet([], accounts: [a]), panel: .init(onlyWhenNeeded: [.usage]), now: now).picture
        let m = try #require(p.accounts.all.first?.tightest)
        #expect(m.lost == 35 && m.level == .calm && m.words == m.allowance?.words)
        let it = try #require(m.allowance)
        let graph = AllowanceFacts.history(it, points: [.init(at: at(-4), value: 99), .init(at: at(-2), value: 20),
                                                        .init(at: at(-1), value: nil), .init(at: now, value: 38), .init(at: at(1), value: 90)])
        #expect(graph.points.map(\.value) == [20, nil, 40])
    }
    @Test func usedAndLeftAreTheSameFact() {
        func said(_ used: Double, _ l: CataloguePanel.Limits) -> [String] { let m = PanelFacts(fleet([], accounts: [account("a", [window("week", used, gone: 10)])]), panel: .init(limits: l), now: now).accounts[0].tightest!; return [m.figure, m.said] }
        #expect(said(38, .used) == ["38%", "38% used"] && said(38, .left) == ["62%", "62% left"])
        #expect(said(99.4, .left) == ["<1%", "<1% left"] && said(100, .left) == ["0%", "0% left"] && said(99.4, .used)[0] == "99%")
    }
    @Test func hiddenAndNearlyUsedAccountsRaiseNoAlert() {
        let all = [account("a", [window("week", 10, gone: 10)]), account("b", [window("week", 97, gone: 10)]), account("c", [window("week", 20, gone: 10)])]
        let p = PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro")], accounts: all), panel: .init(rows: ["usage": 1], order: ["usage": ["a"]], hidden: ["usage": ["b"]]), now: now).picture
        #expect(p.accounts.all.map(\.id) == ["a", "c"] && p.accounts.shown(false).count == 1 && p.alert == nil)
        let calm = PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro")], accounts: all), panel: .init(onlyWhenNeeded: [.usage]), now: now).picture; #expect(calm.accounts.all.isEmpty)
    }

    // MARK: Macs, agents, controls
    @Test func aSilentMacIsUnknownNotIdle() {
        let f = PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro", host: stats(.yes), agents: [run("1")], drives: [disk(90_000_000_000)]), MacSnapshot(id: "air", title: "Air", takenAt: at(-3), state: .lastKnown, agents: [run("1")])]), now: now)
        #expect(f.picture.macs.all.map(\.answer) == ["Ready", "Unknown"] && f.picture.macs.all[0].short == "Ready" && f.picture.macs.all[1].short.lowercased().hasPrefix(PanelWords.noReply("").lowercased()))
        var asked = f.fleet; asked.needs = [need("n", mac: "air")]; let quiet = PanelFacts(asked, now: now)      // asked before it went away: on its row, and nowhere else
        #expect(quiet.alert == nil && quiet.needs.isEmpty && quiet.picture.macs.all[1].short.hasPrefix(PanelWords.requests(1) + " · "))
        #expect(f.picture.agents.all.count == 1 && f.picture.agentsNote == "1 working · 1 of 2 Macs checked")
        let down = PanelFacts(f.fleet, down: true, now: now).picture
        #expect(down.agents.all.isEmpty && down.macs.all.allSatisfy { $0.answer == "Unknown" } && down.vpn.state == PanelWords.unknown && !down.vpn.isOn)
    }
    /// A run stopped at the very question it sent is one thing to do, and nothing to do while the owner has put it off.
    @Test func aWaitAndItsRequestAreOneLine() {
        func waits(_ id: String) -> AgentRun { var r = run(id); r.load = AgentLoad(waiting: true); return r }
        var asked = need("n"); asked.agentRun = "1"; let mac = MacSnapshot(id: "pro", title: "Pro", agents: [waits("1")]), other = MacSnapshot(id: "air", title: "Air", agents: [waits("1")])
        func facts(_ macs: [MacSnapshot], _ n: [NeedItem]) -> PanelFacts { PanelFacts(fleet(macs, needs: n), now: now) }
        #expect(facts([mac], [asked]).alerts.map(\.issue) == [.request] && facts([mac], [asked]).picture.alerts == 1)
        #expect(facts([mac], [need("n")]).alerts.map(\.issue) == [.request, .waiting])                     // nobody saw which run asked
        #expect(facts([mac, other], [asked]).alerts.map(\.issue) == [.request, .waiting])                  // the same id on another Mac is another run
        var later = asked; later.snoozedUntil = at(1); #expect(facts([mac], [later]).alerts.isEmpty && facts([mac], [later]).picture.agents.all.first?.state == .waiting)
        var done = asked; done.clearedAt = now; #expect(facts([mac], [done]).alerts.map(\.issue) == [.waiting])
    }
    /// The Mac's load is current while its list of requests is not: that is no "nothing waits".
    @Test func aListThatCouldNotBeReadIsUnknown() {
        var m = MacSnapshot(id: "air", title: "Air", host: stats(.yes), drives: [disk(90_000_000_000)]); m.desk = NeedDesk(source: "S", state: .lastKnown, at: at(-1))
        let f = PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro"), m], needs: [need("n", mac: "air")]), now: now)
        #expect(f.needs.isEmpty && f.alert == nil && f.picture.macs.all[1].short == Room.Answer.yes.title + " · " + PanelWords.requestsUnknown)
    }
    @Test func aMacSaysWhetherItHasRoomWithOneReason() {
        func row(_ h: HostStats?, free: Int64 = 90_000_000_000) -> PanelPicture.Mac { PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro", host: h, drives: [disk(free)])]), now: now).picture.macs.all[0] }
        #expect(row(stats(.yes)).answer == "Ready" && row(stats(.yes)).reason == nil && row(stats(.yes)).level == .calm)
        #expect(row(stats(.tight, ["hot", "on battery"])).reason == "hot" && row(stats(.tight)).level == .fast)
        #expect(row(stats(.tight, ["disk reaches its floor in about 2 h"])).reason == "disk reaches its minimum in about 2 h")
        #expect(row(stats(.yes), free: 3_000_000_000).answer == "Unavailable" && row(stats(.yes), free: 3_000_000_000).level == .critical)
        #expect(PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro", host: stats(.yes))]), now: now).picture.macs.all[0].answer == "Unknown")   // no reading of the startup disk is not "Ready"
        #expect(row(nil).answer == "Unknown" && row(stats(.unknown, ["x"])).level == .old)
    }
    /// The panel, the main window's tiles and its table take the word from `Room.Answer.title`. MacAgentHelper has words of its own for the same four.
    @Test @MainActor func roomIsCalledTheSameInThePanelAndTheWindow() {
        for a in [Room.Answer.yes, .tight, .no] {
            let m = MacSnapshot(id: "pro", title: "Pro", host: stats(a, a == .yes ? [] : ["hot"]), drives: [disk(90_000_000_000)]), row = PanelFacts(fleet([m]), now: now).mac(m)
            #expect(row.short == a.title && row.answer == a.title && row.word == a.title && row.level == PanelFacts.level(a))
        }
        let s = DashPreview.mac.store; for l in s.macs.lines { #expect([Room.Answer.yes, .tight, .no, .unknown].map(\.title).contains(l.room)) }
    }
    @Test func anAgentSaysWhatItIsDoingOrStuckOn() {
        func agent(_ l: AgentLoad?) -> PanelPicture { var r = run("1"); r.load = l; return PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro", host: stats(.yes), agents: [r], drives: [disk(90_000_000_000)])]), now: now).picture }
        #expect(agent(nil).agents.all[0].word == "1 hr" && agent(nil).agents.all[0].help == "Claude in T3 Code · Open T3 Code")
        #expect(agent(.init(mostly: "xcodebuild")).agents.all[0].help.contains("Running “xcodebuild”"))
        let quiet = agent(.init(quietSeconds: 1320)); #expect(quiet.agents.all[0].word == "Quiet for 22 min" && quiet.agents.all[0].state == .quiet && quiet.macs.all[0].reason == "1 agent quiet for 22 min" && quiet.alert == nil)
        #expect(agent(.init(waiting: true)).agents.all[0].word == "Waiting for you")
        #expect(agent(.init(waiting: true)).alert?.fix == .openAgent(pid: 7, host: "T3 Code"))
    }
    /// The three orders. Closest first goes by the share used of the limit the list shows, whether the figures say used or left, with old and unknown figures after it and two alike as they were.
    @Test func theAccountsStandInTheOrderThatWasChosen() {
        let all = [account("a", [window("week", 20, gone: 90), window("5h", 95, gone: 50)]), account("b", [window("week", 80, gone: 20)]), account("same", [window("week", 80, gone: 10)]),
                   account("c", [window("week", 50, gone: 60)]), account("old", .lastKnown, [window("week", 99, gone: 95)]), account("none", [window("week", nil, gone: 99)]), account("hours", [window("5h", 97, gone: 99)])]
        var p = CataloguePanel(); p.list = .week
        func ids() -> [String] { PanelFacts(fleet([], accounts: all), panel: p, now: now).picture.accounts.all.map(\.id) }
        let today = ids(); #expect(PanelFacts(fleet([], accounts: all), panel: p, now: now).sort == .reset)
        p.sort = .closest; let closest = ids(); #expect(closest == ["b", "same", "c", "a", "hours", "old", "none"], "\(closest)")
        p.limits = .left; #expect(ids() == closest); p.limits = .used
        p.list = .hours; #expect(Array(ids().prefix(2)) == ["hours", "a"]); p.list = .week
        p.order["usage"] = ["c", "none", "a"]; #expect(ids() == closest); p.sort = .reset; #expect(ids() == today)
        p.sort = .own; let own = ids(); #expect(Array(own.prefix(3)) == ["c", "none", "a"] && Set(own) == Set(today)); p.sort = nil; #expect(ids() == own)       // as before there was a choice
        p.hidden["usage"] = ["b"]; for s in PanelChart.Sort.allCases { p.sort = s; #expect(!ids().contains("b") && ids().count == all.count - 1) }
    }
    @Test @MainActor func graphListAndSettingsAgreeOnTheClosestAccount() {
        let f = fleet([], accounts: [
            account("low", [window("week", 20, gone: 90), window("5h", 95, gone: 50)]),
            account("high", [window("week", 80, gone: 20)]),
            account("tie", [window("week", 80, gone: 10)]),
            account("old", .lastKnown, [window("week", 99, gone: 95)]),
            account("none", [window("week", nil, gone: 99)]),
            account("hours", [window("5h", 97, gone: 99)])
        ])
        var p = CataloguePanel(group: .account)
        p.order["usage"] = ["none", "old", "low", "high", "tie", "hours"]
        func facts() -> PanelFacts { PanelFacts(f, panel: p, now: now) }
        p.charts = [.init(.week)]
        for left in [false, true] {
            p.limits = left ? .left : .used
            let expected = ["high", "tie", "low", "hours", "old", "none"]
            let implicit = facts()
            #expect(implicit.isGraphList && implicit.sort == .closest)
            #expect(implicit.picture.accounts.all.map(\.id) == expected)
            #expect(MenuLayout.accounts(implicit, p).map(\.id) == expected)
            p.sort = .closest
            #expect(facts().picture.accounts.all.map(\.id) == expected)
            p.sort = nil
        }
        p.charts = [.init(.hours)]
        #expect(facts().picture.accounts.all.prefix(2).map(\.id) == ["hours", "low"])
        p.charts = [.init(.off)]
        #expect(facts().picture.accounts.all.map(\.id) == p.order["usage"])
    }
    /// Choosing the own order starts from what is on screen, and going away from it and back finds it untouched. Moving an account is an own order.
    @Test @MainActor func theOwnOrderIsKept() {
        let f = PanelFacts(fleet([], accounts: [account("a", [window("week", 20, gone: 90)]), account("b", [window("week", 80, gone: 20)]), account("c", [window("week", 50, gone: 60)])]), now: now)
        var p = MenuLayout.sorting(.closest, f, in: .init()); #expect(p.sort == .closest && p.order.isEmpty)
        let g = PanelFacts(f.fleet, panel: p, now: now); p = MenuLayout.sorting(.own, g, in: p); #expect(p.order["usage"] == ["b", "c", "a"])
        p = MenuLayout.moving("a", to: 0, shown: ["b", "c", "a"], .usage, in: p); #expect(p.order["usage"] == ["a", "b", "c"] && p.sort == .own)
        for s in [PanelChart.Sort.reset, .closest, .own] { p = MenuLayout.sorting(s, g, in: p); #expect(p.order["usage"] == ["a", "b", "c"] && p.sort == s) }
        p.sort = .reset; #expect(MenuLayout.moving("c", to: 0, shown: ["a", "b", "c"], .usage, in: p).sort == .own && MenuLayout.moving("m", to: 0, shown: ["m"], .macs, in: p).sort == .reset)
        #expect(Set(PanelChart.Sort.allCases.map(SettingsWords.order)).count == 3)
        // A graph of a limit is the list, and no order was chosen: the highest stands first until an account is moved.
        var c = CataloguePanel(group: .account); c.charts = [.init(.week)]; func shown() -> PanelFacts { PanelFacts(f.fleet, panel: c, now: now) }
        func ids() -> [String] { shown().picture.accounts.all.map(\.id) }
        #expect(c.sort == nil && shown().isGraphList && ids() == ["b", "c", "a"])
        c = MenuLayout.moving("a", to: 0, shown: ["b", "c", "a"], .usage, in: c, isGraph: shown().isGraphList); #expect(c.sort == .own && ids() == ["a", "b", "c"])
        #expect(MenuLayout.moving("a", to: 0, shown: ["b", "a"], .usage, in: .init()).sort == nil)      // a plain list already goes by the order that is kept
    }
    @Test func theCatalogueOrdersThePanelButNeverHidesTheAlert() {
        let l = PanelPicture.Layout(CataloguePanel(sections: [.needs, .macs, .vpn, .usage], size: .compact))
        #expect(l.middle == [.macs, .usage] && l.isCompact && !l.showsGraphs && l.controls == [.vpn])
        #expect(PanelPicture.Layout().middle == [.history, .usage, .macs, .agents] && PanelPicture.Layout().controls.isEmpty && PanelPicture.Layout(.init(), macs: 3).middle == [.history, .macs] && PanelPicture.Layout(.init(group: .account), macs: 3).middle == [.history, .usage, .macs, .agents])
        #expect(PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro")], needs: [need("n")]), panel: .init(sections: [.needs]), now: now).picture.alert?.issue == .request)
    }
    @Test func keepAwakeSaysWhatAClickDoes() {
        func control(_ f: (inout AwakeReport) -> Void) -> PanelPicture.Control {
            var r = AwakeReport(at: now, state: .idle, word: "Automatic", until: nil, mac: false, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: [], others: [], rules: [], settings: AwakeSettings(), preset: nil, hasBattery: true); f(&r)
            var a = AwakeStatus(mode: .auto, modeUntil: nil, holds: [], otherHolders: [], awake: r.mac, note: nil); a.report = r
            return PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro", awake: a)]), now: now).awake
        }
        let rest = control { _ in }; #expect(rest.title == PanelWords.keepAwake(for: "1 hr") && rest.state == "Automatic" && rest.part == .awakeOff && !rest.isOn)
        let timer = control { $0.preset = "s"; $0.until = at(0.71); $0.mac = true }; #expect(timer.title == "End timer" && timer.state == "42 min left" && timer.part == .awake && timer.isOn)
        #expect(control { $0.settings.duration = 7200 }.title == PanelWords.keepAwake(for: "2 hrs") && control { $0.mode = .on; $0.word = "Always" }.title == "Keep awake")
        #expect(control { $0.pause = AwakePause(why: "battery", word: "Battery 20%", since: now, clears: "Connect power."); $0.word = "Paused" }.level == .fast)
        #expect(PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro")]), now: now).awake.state == PanelWords.unknown)
    }
    @Test func onlyAnAgentHereCanBeOpened() {
        let a = PanelFacts(fleet([MacSnapshot(id: "pro", title: "Pro", agents: [run("1"), run("2", host: "SSH"), run("3", busy: false)]), MacSnapshot(id: "air", title: "Air", agents: [run("1")])]), now: now).agents
        #expect(a.count == 3 && a.filter { $0.pid != nil }.map(\.id) == ["pro/1"])
    }
    @Test @MainActor func aMissingHelperIsSaidPlainly() async {
        let m = AppModel(socket: "/tmp/agenthelper-no-such-\(UUID().uuidString.prefix(6))")
        await m.refresh()
        guard case .down(let why) = m.connection else { Issue.record("expected down"); return }
        #expect(!why.isEmpty && m.fleet == nil && m.menuBar.drawing == .mark(.attention))
        #expect(PanelFacts.picture(m).alert?.fix == .startHelper && PanelFacts.picture(m).phase == .ready)   // never "Checking accounts" with nobody to ask
    }
}
