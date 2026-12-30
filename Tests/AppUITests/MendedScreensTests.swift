import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// Faults seen in the pictures of the joined app, so that they stay away.
@Suite @MainActor struct MendedScreensTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func allowance(lost: Double, agents: Int?, room: Bool?, early: Bool = false) -> Allowance {
        var p = LimitPace(windowID: "5h", code: early ? .willUse : .willNotUse, at: now); p.pace = 21; p.paceLow = 21; p.paceHigh = 21; p.needed = 14; p.basis = .live; p.leftAtReset = lost; p.leftLow = lost; p.leftHigh = lost; p.allUsedAt = early ? now.addingTimeInterval(3600) : nil
        var a = Allowance(account: "Studio", kind: .fiveHour, from: now.addingTimeInterval(-7200), resets: now.addingTimeInterval(10800), now: now, points: [.init(at: now, value: 61)], pace: p, fits: .free); a.agents = agents; a.macsHaveRoom = room; return a
    }

    @Test func thePaceLineSaysOnlyWhatIsKnown() {
        func line(_ k: String, _ v: [String: String]) -> String { W.t("pace.\(k).line", v) }
        let two = W.n("pace.agents", 2), plain = ["now": F.percent(21), "need": F.percent(14)], whole = plain.merging(["agents": two]) { a, _ in a }
        #expect(allowance(lost: 20, agents: 2, room: true).paceLines.line == line("a", whole))
        #expect(allowance(lost: 20, agents: 2, room: false).paceLines.line == line("a.full", whole))
        #expect(allowance(lost: 20, agents: 2, room: nil).paceLines.line == line("b", whole))          // nothing about the Macs
        #expect(allowance(lost: 20, agents: nil, room: true).paceLines.line == line("a.plain", plain))
        #expect(allowance(lost: 20, agents: nil, room: false).paceLines.line == line("a.full.plain", plain))
        #expect(allowance(lost: 20, agents: 0, room: nil).paceLines.line == line("c", plain))
        #expect(allowance(lost: 0, agents: nil, room: true, early: true).paceLines.line == line("c", plain) && allowance(lost: 0, agents: 2, room: nil, early: true).paceLines.line == line("b", whole))
        for n in [nil, 0, 2] { for r in [nil, true, false] { let l = allowance(lost: 20, agents: n, room: r).paceLines.line; #expect(l != W.waiting && l.first?.isLowercase != true && !l.hasPrefix(",") && l.first?.isWhitespace == false, "\(l)") } }
    }
    @Test func agentsAndRoomComeFromTheMacsThemselves() throws {
        var f = PanelPreview.busy.store.model.fleet!
        func week(_ id: String) -> Allowance? { PanelFacts(f).accounts.first { $0.id == id }?.meters.last?.allowance }
        func workers(_ id: String) -> Int? { PanelFacts(f).workers(f.accounts.first { $0.id == id }!) }
        // Two Claude accounts are signed in on Pro, so nobody can say which one the agents there use. Air runs none.
        #expect(workers("claude/a") == nil && workers("claude/b") == nil && workers("claude/c") == 0)
        f.accounts.removeAll { $0.id == "claude/b" }; let n = f.macs.flatMap(\.agents).count { $0.tool == "claude" && $0.isWorking }
        #expect(n > 0 && workers("claude/a") == n && week("claude/a")?.agents == n)
        #expect(week("claude/a")?.macsHaveRoom == true)                                             // mini has room, Pro is limited
        for i in f.macs.indices { f.macs[i].network?.online = false; f.macs[i].host?.memoryPressure = "critical"; f.macs[i].host?.readings?.room = Room(answer: .no, reasons: [], since: now) }
        #expect(week("claude/a")?.macsHaveRoom == false)
        f.macs[2].state = .lastKnown; #expect(week("claude/a")?.macsHaveRoom == nil)                // one that is silent may have room
        f.macs[1].state = .lastKnown; #expect(workers("claude/a") == nil && week("claude/a")?.agents == nil)
    }
    /// The smallest window has 716 points for a page: a list of 292, a gap and the chosen account. One that asks for more pushes the sidebar out of the window.
    /// What is inside the page is measured, for a page that scrolls says yes to any width.
    @Test func theAccountsAndTokensFitTheWidthTheyAreGiven() {
        func wide(_ v: some View, in width: Double) -> Double { NSHostingController(rootView: v).sizeThatFits(in: CGSize(width: width, height: 5000)).width }
        for k in [DashPreview.nine, .one, .full, .weeks, .accountHours] {
            let s = k.store, list = wide(AccountList(store: s, picture: s.accounts), in: 292), detail = wide(AccountDetail(store: s, picture: s.accounts), in: 372)
            #expect(list <= 292.5 && detail <= 372.5, "\(k): \(list), \(detail)")
        }
        // Ten weeks: their dates are wider in Chinese than here, so far less room than there ever is must do.
        let w = DashPreview.weeks.store.accounts; #expect(w.past.bars.count >= 8); #expect(wide(PastWeeks(picture: w.past, hue: .plain, cursor: .init(), problem: nil, note: nil), in: 240) <= 240.5)
        #expect(wide(HStack(spacing: 0) { ForEach(w.past.bars) { Text($0.label).fixedSize().frame(maxWidth: .infinity) } }, in: 240) > 240.5)      // as it was: the measure does see it
        for k in [DashPreview.usage, .oneChat, .counting, .byModel] { let s = k.store, m = wide(UsageMain(store: s, picture: s.usage), in: 676), r = wide(UsageRows(store: s, picture: s.usage), in: 676); #expect(m <= 676.5 && r <= 676.5, "\(k): \(m), \(r)") }
    }
    @Test func aLimitIsSaidTheSameEverywhere() {
        let o = DashPreview.overview.store.overview; #expect(!o.limits.isEmpty)
        for l in o.limits { guard let m = l.meter, !l.isOld else { continue }; #expect(l.line == PanelWords.join([m.title, m.resets]) && l.figure == m.figure) }
    }
    @Test func aChatThatWaitsSaysSoOnTop() {
        let o = DashPreview.overview.store.overview; #expect(o.needs.contains { $0.chat?.mark == .asks } && o.chats.count + o.agents.count >= 5 && o.chats == o.chats.sorted { $0.date > $1.date })
    }
    /// The figure over the list and the list are one count: every chat of today and every agent at work, each of them once.
    @Test(arguments: [9.0, 14, 21, 23.5]) func theFigureHoldsEveryRowOfToday(hour: Double) throws {
        let day = Calendar.current.startOfDay(for: Date()), now = day.addingTimeInterval(hour * 3600)
        for q in [DashPreview.overview, .nowLeft, .trouble, .agent] {
            let s = q.store(at: now); s.workSpan = .today; s.draw(force: true); let o = s.overview, list = s.chats.newest(), rows = o.agents.count + o.chats.count { $0.date >= day }
            let n = try #require(o.work.chats); #expect(n >= rows, "\(q) at \(hour): \(n) for \(rows) rows")
            // An agent whose chat is known is that chat and no second one.
            let today = (list?.starts ?? []).count { $0.last >= day }; #expect(n >= today && n <= today + o.agents.count); s.workMeasure = .chats; if s.overview.work.measure == .chats, s.overview.agents.allSatisfy({ $0.provider != nil }) { #expect(Int(s.overview.work.lines.reduce(0) { $0 + $1.total }) == n, "\(q) at \(hour)") }
            #expect(Set(o.chats.map(\.title)).isDisjoint(with: o.agents.map(\.name)))
        }
        // Without a chat it is called after its tool and what it runs, and the project is in the line under it.
        let e = try #require(DashPreview.overview.store(at: now).overview.agents.first { $0.macID == "mini" && $0.provider == .codex }); #expect(e.name == Provider.codex.title && e.project == "Renders")
    }
    @Test func aWeekdayAndItsTimeStayTogether() { #expect(F.when(now.addingTimeInterval(3 * 86400), now).contains("\u{a0}")) }
    @Test func theHelpersWordsForDrivesAndTheVPNFollowTheLanguage() {
        let ja = Language("ja", in: .module)
        #expect(DriveWords.note("external, 424 GB free", ja) == ja.text("Settings.place.externalFree", ["424 GB"]) && DriveWords.note("network, /Volumes/X/AgentHelper", ja) == "/Volumes/X/AgentHelper" && DriveWords.note("anything else", ja) == "anything else")
        #expect(DriveWords.title("New folder on Work SSD", ja) == ja.text("Settings.place.new", ["Work SSD"]) && DriveWords.title("UNAS", ja) == "UNAS")
        for a in VPNApp.allCases { #expect(ja.text("Settings.vpn.covers.\(a.id)", []) != nil, "\(a.id)") }
        for (a, code) in [("works", "US"), ("silent", ""), ("refused", ""), ("unchecked", "")] { #expect(ChosenWords.file(["answer": .string(a), "exit": ["code": .string(code)]])?.contains("Settings.") == false, "\(a)") }; #expect(ChosenWords.file(["answer": "works", "exit": ["code": "US"]])?.contains(ChosenWords.country("US")) == true); #expect(ChosenWords.file(["answer": "new"]) == nil)
        for w in ["vpn", "direct", "stopped", "failed"] { #expect(!ChosenWords.way(w, "US").contains("Settings.")) }; #expect(ChosenWords.way("vpn", "US").contains(ChosenWords.country("US")))
        for t in ["off", "vpn", "unconfirmed", "waiting", "direct", "blocked"] { #expect(VPNSaid.traffic(t, ifDown: "stop", checked: "09:20", ja) != nil, "\(t)") }
        #expect(VPNSaid.traffic("vpn", ifDown: "stop", checked: nil, ja) == nil && VPNSaid.traffic("new", ifDown: "stop", checked: nil, ja) == nil)
        let r: JSONValue = ["by": "vendors", "scope": "Covers “x.org”.", "vendors": []]; #expect(VPNSaid.scope(r, ja) == "Covers “x.org”.")
    }
    @Test func aSpeedResultIsWholeInEveryLanguage() {
        for code in ["en-GB", "zh-Hans", "ja"] { let l = Language(code, in: .module); #expect(l.text("Connection.result.internet", ["541 Mbps", "179 Mbps", "18 ms"])?.matches(of: #/541 Mbps|179 Mbps|18 ms/#).count == 3 && l.text("Connection.result.drive", ["1 GB/s", "2 GB/s"]) != nil, "\(code)") }
        #expect(ConnectionWords.result(SpeedResult(id: "a", kind: .drive, at: now, from: "pro", figures: .init(down: 900e6))) == say("Connection.result.drive", "900 MB/s", say("Connection.result.notMeasured")))
    }
}
