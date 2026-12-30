import AppKit
import Testing
import HelperCore
@testable import AppUI

/// The faults an outside review found in the panel, each with the thing that would bring it back.
@Suite @MainActor struct PanelReviewTests {
    private typealias Peer = SyncStatus.PeerSync
    private func mac(_ change: (inout MacSnapshot) -> Void) -> PanelPicture {
        var m = MacSnapshot(id: "pro", title: "Pro"); change(&m)
        return PanelFacts(FleetSnapshot(me: "pro", macs: [m, MacSnapshot(id: "mini", title: "Mini")], accounts: [], needs: [], events: [])).picture
    }
    static func proxy(_ v: VPNReport.State, on: Bool = true, proven: Bool = false, now: String = "unconfirmed", at: Date? = nil) -> ProxyStatus {
        var p = ProxyStatus(state: v.older, provider: "Surfshark", domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: "")
        p.vpn = VPNReport(on: on, proven: proven, checkedAt: at, traffic: .init(now, "It is " + now), listening: true, returned: nil, state: v, note: nil, todo: nil, by: "helper", ifDown: "stop", apps: [], vendors: [], exit: nil, checks: [], desktop: nil, engine: .init("off"), outage: nil); return p
    }
    @Test func onlyAWorkingVPNIsTicked() {
        for s in [VPNReport.State.notSetUp, .off, .connecting, .on, .unknown, .stopped, .direct, .failed] {
            let p = mac { $0.proxy = Self.proxy(s, proven: s == .on, at: Date()) }; #expect(p.vpn.isOn == (s == .on) && (p.vpn.part == .vpn) == (s == .on) && p.vpn.state == (s == .unknown ? PanelWords.unknown : s.word), "\(s)")
            #expect((p.alert != nil) == [.stopped, .direct, .failed].contains(s), "\(s)")
        }
        let v = mac { $0.proxy = Self.proxy(.on) }; #expect(!v.vpn.isOn && v.vpn.state == PanelWords.unknown && v.vpn.part == .vpnOff && v.alert == nil)      // on, but no check has left through it
    }
    /// Blocked is only said when the report knows it, and the time is that of the last check that worked.
    @Test func theVPNAlertSaysWhatTheTrafficDoes() {
        let at = Date().addingTimeInterval(-600)
        for now in ["blocked", "direct", "unconfirmed"] {
            let a = mac { $0.proxy = Self.proxy(now == "direct" ? .direct : .failed, now: now, at: at) }.alert; #expect(a?.lines.first == VPNSaid.traffic(now, ifDown: "stop", checked: nil) && a?.lines.count == 2 && a?.issue == (now == "direct" ? .route : .vpn))
        }
        #expect(mac { $0.proxy = Self.proxy(.stopped, now: "blocked") }.alert?.lines == [VPNSaid.traffic("blocked", ifDown: "stop", checked: nil) ?? ""])      // it has never worked, so no time
    }
    /// An older helper sends no report: it is neither on nor off, though a failure is still a failure.
    @Test func anOlderHelpersVPNIsUnknown() {
        for s in [ProxyStatus.State.on, .off, .starting, .notConfigured, .failed] {
            let p = mac { $0.proxy = ProxyStatus(state: s, provider: nil, domains: [], exitIP: "203.0.113.24", checkedAt: Date(), blockIfDown: true, covers: [], message: "") }
            #expect(!p.vpn.isOn && (p.vpn.state == PanelWords.unknown) == (s != .failed) && (p.alert != nil) == (s == .failed), "\(s)")
            #expect(PanelFacts.vpnRoute(ProxyStatus(state: s, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: "")).on == nil)
        }
    }
    @Test func aSyncIsOnlyAsRecentAsItsWorstMac() {
        let now = Date(), good = Peer(id: "mini", reachable: true, route: nil, lastSynced: now, filesMoved: 0, bytesMoved: 0, conflicts: 0, error: nil)
        func said(_ p: [Peer]) -> PanelPicture.Control { mac { $0.sync = SyncStatus(running: false, lastStarted: now, lastFinished: now, lastForced: nil, perPeer: p, message: "") }.sync }
        #expect(said([good]).state == "Just now")
        var never = good; never.id = "air"; never.lastSynced = nil; #expect(said([good, never]).state == PanelWords.notSynced)
        var broken = good; broken.id = "air"; broken.error = "Disk full"
        let b = said([good, broken]); #expect(b.state != "Just now" && b.help.contains("Disk full") && b.level >= .fast)
        var away = good; away.id = "air"; away.reachable = false; let a = said([good, away]); #expect(a.state != "Just now" && a.help.contains(PanelWords.notReached("air")))
        #expect(said([]).state == PanelWords.notSynced)
    }
    @Test func theSameIdOnTwoMacsIsTwoRequests() {
        func need(_ mac: String) -> NeedItem { NeedItem(id: "n_1", mac: mac, text: "Which one?", by: "claude", ref: nil, createdAt: Date(), clearedAt: nil, snoozedUntil: nil) }
        let f = FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro"), MacSnapshot(id: "mini", title: "Mini")], accounts: [], needs: [need("pro"), need("mini")], events: [])
        let items = PanelFacts(f).alert?.items ?? []
        #expect(items.count == 2 && Set(items.map(\.row)).count == 2)
        #expect(AppModel(previewFleet: f, series: [:]).openNeeds == ["pro/n_1", "mini/n_1"])
    }
    @Test func aPressMeantForOneAlertDoesNothingToTheNext() {
        let s = PanelPreview.needsYou.store; for _ in s.stops where s.cursor != .alert { s.press(.next) }; #expect(s.cursor == .alert)
        s.model.fleet!.needs = PanelPreview.request.store.model.fleet!.needs.map { var n = $0; n.id = "other"; return n }; s.update(); #expect(s.cursor == nil)
        s.activate(.alert); if s.showsItems { s.model.fleet!.needs = []; s.update(); #expect(!s.showsItems) }
    }
    /// The same run may ask something else under the same id. Return must not answer a question nobody has read.
    @Test func aNewQuestionUnderTheSameIdClosesTheOldOne() {
        for stop in [PanelStop.clear, .snooze] {
            let s = PanelPreview.request.store; if !s.showsItems { s.activate(.alert) }; for _ in 0..<40 where s.cursor != stop { s.press(.next) }; #expect(s.cursor == stop)
            s.model.fleet!.needs = s.model.fleet!.needs.map { var n = $0; n.text = "Something else?"; return n }; s.update()
            #expect(!s.showsItems && s.cursor == nil)
        }
    }
    @Test func theKeysReachTheButtonsOfAnOpenRequest() {
        let s = PanelPreview.request.store
        #expect(s.stops.contains(.clear) && s.stops.contains(.snooze) && s.stops.contains(.less))
        s.activate(.less); #expect(!s.showsItems && !s.stops.contains(.clear))
    }
    /// Space can only press what is ringed, once, and other people's shortcuts pass.
    @Test func eachKeyHasOneMeaning() {
        func key(_ c: UInt16, _ l: String? = nil, _ f: NSEvent.ModifierFlags = [], again: Bool = false) -> PanelKeys.Meaning? { PanelKeys.meaning(of: c, l, f, isRepeat: again) }
        #expect(key(49) == .press(.activate) && key(49, again: true) == .nothing && key(49, " ", [.control, .option]) == nil)
        #expect(key(48) == .press(.next) && key(48, nil, .shift) == .press(.previous) && key(48, nil, .control) == nil)
        #expect(key(125, nil, [.function, .numericPad]) == .press(.down) && key(125, nil, .option) == nil)
        #expect(key(12, "q", .command) == .quit && key(12, "q", [.command, .shift]) == nil && key(12, "q", .command, again: true) == .nothing && key(8, "c", .command) == nil)
        let s = PanelPreview.quiet.store; s.press(.activate); #expect(s.openAccount == nil)                     // nothing ringed, nothing pressed
        s.model.panel.group = .account; s.settle(); for _ in 0..<4 { s.press(.next) }; s.press(.activate); #expect(s.openAccount != nil)      // the day, the switch, what the figures are, the first account
    }
    @Test func aMissingSampleIsNotAMacThatFailed() { #expect(MacState(nil) == .noRecord && MacState(0) == .noReply) }
    @Test func yesterdayIsNeverCalledToday() {
        let now = Date(); var r = PanelPreview.today(now); #expect(PanelPicture.Spend(r, now: now)?.words.contains("tokens") == true)
        #expect(PanelPicture.Spend(r, now: now.addingTimeInterval(86400)) == nil)
        r.coverage.macs[1].state = .lastKnown; r.total = .init(); #expect(PanelPicture.Spend(r, now: now)?.words == PanelWords.notCounted)   // a silent Mac is not "0 tokens"
        r.zone = "Pacific/Chatham"; #expect(PanelPicture.Spend(r, now: now) == nil); r.zone = TimeZone.current.identifier; r.query = .panel; #expect(PanelPicture.Spend(r, now: now) == nil)
        #expect(PanelWords.tokens(1) == "1 token" && PanelWords.tokens(0) == "0 tokens")
    }
    @Test func anEarlyFinishIsNeverAnAlert() {
        let s = PanelPreview.limit.store; #expect(s.picture.alert == nil)
        s.model.panel.hidden = [:]; s.settle(); #expect(s.picture.alert == nil && s.picture.alerts == 0)
        let b = s.accounts.all.first { $0.id == "claude/b" }; #expect(b?.tightest?.allowance?.situation == .early && b?.marks.map(\.name) == ["Pro"])
    }
    /// Its settings are not on this Mac, so the window shows that Mac instead.
    @Test func troubleOnAnotherMacOpensThatMac() {
        func alert(on id: String) -> PanelPicture.Alert? {
            let macs = ["pro", "mini"].map { MacSnapshot(id: $0, title: $0, proxy: $0 == id ? Self.proxy(.failed) : nil) }
            return PanelFacts(FleetSnapshot(me: "pro", macs: macs, accounts: [], needs: [], events: [])).picture.alert
        }
        #expect(alert(on: "pro")?.fix == .settings("vpn")); let far = alert(on: "mini"); #expect(far?.fix == .dashboard && far?.mac == "mini" && far?.button == PanelWords.showMac)
    }
    @Test func aRequestIsReadBeforeItsAppIsOpened() {
        let s = PanelPreview.needsYou.store, m = s.model
        #expect(s.picture.alert?.fix == .read && s.picture.alert?.app != nil && !s.stops.contains(.app)); s.activate(.alert)
        let at = s.stops.firstIndex(of: .app); #expect(s.showsItems && at.map { Array(s.stops[$0...].prefix(4)) } == [.app, .less, .clear, .snooze]); #expect(m.fleet?.needs.count == 3 && s.picture.alerts == 3)
    }
    @Test func theClockAndTheDateDoNotFollowTheMac() {
        let c = Calendar.current, d = c.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 50))!
        #expect(PanelWords.when(d, now: d.addingTimeInterval(-60)) == "23:50" && PanelWords.when(d, now: d.addingTimeInterval(3 * 86400)) == "Thu 23:50" && PanelWords.when(d, now: d.addingTimeInterval(20 * 86400)) == "31 Dec 2026 at 23:50")
        #expect(PanelWords.when(d, now: d.addingTimeInterval(-20 * 86400)) == "31 Dec at 23:50")
    }
    @Test func aSmallShareIsNotNothing() {
        let w = LimitWindow(id: "week", title: "Week", usedPercent: 0.4, resetsAt: Date().addingTimeInterval(3e5), durationSeconds: 604800)
        let a = AccountUsage(id: "a", provider: .claude, email: nil, plan: nil, displayName: "A", signedInOn: ["pro"], limits: Reading([w], state: .live, at: Date(), source: "t"))
        #expect(PanelFacts(FleetSnapshot(me: "pro", macs: [], accounts: [a], needs: [], events: [])).accounts[0].tightest?.figure == "<1%")
    }
    @Test func aWeekAndAnHourAreNeverMixedAndNoSampleIsLost() {
        let t = Date(timeIntervalSince1970: 1_800_000_000), f = { (s: Double, v: Double) in SeriesPoint(at: t.addingTimeInterval(s), value: v) }
        let old = Series(id: "a", title: "", unit: "", points: [f(0, 1), f(60, 2), f(90, 3)]), new = Series(id: "a", title: "", unit: "", points: [f(60, 2), f(90, 3), f(120, 4)])
        #expect(AppModel.joined(old, new, from: t.addingTimeInterval(60)).points.map(\.value) == [1, 2, 3, 4])
    }
}

@Suite struct PanelAgainTests {
    // MARK: The review of 26 December 2026 (the project’s own notes)
    private static func disk(_ free: Int64, keep: Int64 = 15, mount: String = "/", id: String = "d") -> DriveInfo { DriveInfo(id: id, name: "SSD", kind: .internal, mountPath: mount, totalBytes: 500_000_000_000, freeBytes: free * 1_000_000_000, keepFreeBytes: keep * 1_000_000_000) }
    private static func fleet(_ macs: [MacSnapshot], needs: [NeedItem] = []) -> FleetSnapshot { FleetSnapshot(me: "pro", macs: macs, accounts: [], needs: needs, events: []) }

    @Test func twoMacsWithTheSameTroubleAreTwo() {
        var a = MacSnapshot(id: "pro", title: "Pro"), b = MacSnapshot(id: "mini", title: "mini")
        for m in [0, 1] { let s = BackupStatus(running: false, destination: "/Volumes/x", lastFinished: nil, sources: [], health: .problem, message: "x"); if m == 0 { a.backup = s } else { b.backup = s } }
        let f = PanelFacts(Self.fleet([a, b])); #expect(f.alerts.map(\.mac) == ["pro", "mini"] && Set(f.alerts.map(\.id)).count == 2 && f.picture.alerts == 2)
    }
    @Test func onlyTheStartupDiskSaysThereIsNoRoom() {
        var m = MacSnapshot(id: "pro", title: "Pro"); m.drives = [Self.disk(1, mount: "/Volumes/Old", id: "x"), Self.disk(90)]; #expect(PanelFacts(Self.fleet([m])).alerts.isEmpty)
        m.drives = [Self.disk(90, mount: "/Volumes/Old", id: "x"), Self.disk(4)]; #expect(PanelFacts(Self.fleet([m])).alert?.issue == .space)
        m.drives = [Self.disk(14)]; #expect(PanelFacts(Self.fleet([m])).alerts.isEmpty)        // under the owner's own minimum is a normal day
        m.drives = [Self.disk(15)]; #expect(PanelFacts(Self.fleet([m])).alerts.isEmpty)
    }
    @Test @MainActor func aQuietAgentIsNotCountedAsWorking() {
        func run(_ id: String, _ l: AgentLoad?) -> AgentRun { var r = AgentRun(id: id, pid: 7, tool: "codex", host: "SSH", project: nil, startedAt: Date(), cpuPercent: 1, busy: true); r.load = l; return r }
        let m = MacSnapshot(id: "pro", title: "Pro", agents: [run("1", nil), run("2", .init(quietSeconds: 900)), run("3", .init(waiting: true))])
        #expect(PanelFacts(Self.fleet([m])).workingRuns([m]).map(\.id) == ["1"])
        let icon = AppModel(previewFleet: Self.fleet([m]), series: [:]).menuBar; #expect(icon.count == 1)
        #expect(AppModel(previewFleet: Self.fleet([]), series: [:]).menuBar.count == nil)       // no Macs at all is not "none working"
    }
    @Test func sharesAreNeverRoundedAway() {
        #expect(PanelWords.percent(29.0 / 100 * 100) == "29%" && PanelWords.percent(0.4) == "<1%" && PanelWords.percent(0) == "0%" && PanelWords.percent(99.9) == "99%" && PanelWords.percent(140) == "100%")
        #expect(MenuBarWords.fullest(.init(percent: 0, isUnderOne: true, period: "5-hour", isPartial: false)).hasPrefix("<1%"))
    }
    /// The helper's own note about a move is the storage alert, not a question from an agent.
    @Test func theHelpersOwnNoteIsNotARequest() {
        let n = NeedItem(id: "n", mac: "pro", text: "Moving x did not finish.", by: PanelFacts.helper, ref: nil, createdAt: Date()); var m = MacSnapshot(id: "pro", title: "Pro")
        #expect(PanelFacts(Self.fleet([m], needs: [n])).needs.count == 1)
        var s = PreviewData.storage(home: "/Users/me"); s.stores[0].phase = .needsAttention; m.storage = s
        #expect(PanelFacts(Self.fleet([m], needs: [n])).needs.isEmpty && PanelFacts(Self.fleet([m], needs: [n])).alert?.issue == .storage)
    }
    @Test @MainActor func aSignInNoteNeedsNoAccountRow() {
        let s = PanelPreview.firstRun.store; #expect(s.picture.phase != .ready || !s.picture.accounts.all.isEmpty)
        let m = AppModel(previewFleet: Self.fleet([MacSnapshot(id: "pro", title: "Pro")]), series: [:]); m.connection = .down("x")
        #expect(PanelFacts.picture(m).phase == .ready)                                          // with the helper down nobody can say there are no accounts
    }
    @Test func aLowerBoundIsNeverRoundedUp() {
        #expect(PanelWords.cost(UsageCost(usd: 30.8, priced: 5, unpriced: 1)) == say("Panel.cost.atLeast", "$30") && PanelWords.cost(UsageCost(usd: 30.8, priced: 5)) == say("Panel.cost", "$31"))
        #expect(PanelWords.cost(UsageCost(usd: 9.996, priced: 5, unpriced: 1)) == say("Panel.cost.atLeast", "$9.99") && PanelWords.cost(UsageCost(unpriced: 5)) == say("Panel.cost.unknown"))
        #expect(PanelWords.cost(UsageCost(usd: 0.008, priced: 5, unpriced: 1)) == say("Panel.cost.atLeast", "<$0.01") && PanelWords.cost(UsageCost()) == say("Panel.cost", "$0"))
    }
    /// The last good backup does not hide a fault, and a Mac with no backup place has nothing to fail.
    @Test func aBackupFaultIsSaidAlsoBeforeTheFirstOne() {
        func alert(_ to: String?, _ at: Date?, _ sources: [BackupSource] = [], _ h: Health = .problem) -> String? {
            var m = MacSnapshot(id: "pro", title: "Pro"); m.backup = BackupStatus(running: false, destination: to, lastFinished: at, sources: sources, health: h, message: "x"); return PanelFacts(Self.fleet([m])).alert?.title
        }
        let gap = BackupSource(id: "s", title: "s", found: 3, saved: 1, skipped: 0, oldestUnprotected: nil, verifiedTo: nil, error: "x")
        #expect(alert(nil, nil) == nil && alert("/Volumes/x", nil) == PanelWords.backupFailed("Pro") && alert("/Volumes/x", Date(), [gap], .ok) == PanelWords.backupIncomplete("Pro") && alert("/Volumes/x", Date(), [], .ok) == nil)
    }
    @Test func onlyAWaitingAgentHasSomethingToAnswer() {
        #expect(Set([.waiting, .working, .quiet].map { PanelWords.on($0, "Mini") }).count == 3 && PanelWords.on(.quiet, "Mini").hasSuffix("on “Mini”"))
    }

    // MARK: Icons (the project’s own notes)
    /// A VPN that has stopped traffic and one that lets it go direct are different things to somebody waiting for a page.
    @Test @MainActor func aStoppedVPNDoesNotLookLikeADirectOne() {
        func part(_ s: VPNReport.State) -> Part { PanelFacts.vpnPart(PanelReviewTests.proxy(s)) }
        #expect(part(.stopped) == .vpnProblem && part(.failed) == .vpnProblem && part(.direct) == .vpnOff && part(.off) == .vpnOff && part(.connecting) == .vpnOff)
    }
    @Test @MainActor func eachPartOfTheAppHasItsOwnIcon() {
        let all = PanelPreview.everything.store.picture; #expect(all.backups?.part == .backups && all.storage?.part == .storage && all.sync.part == .sync)
        #expect(PanelPreview.needsYou.store.picture.alert?.part == .requests)
    }
    @Test func aMacIsDrawnFromItsModelAlone() {
        #expect(PanelFacts.symbol(MacSnapshot(id: "x", title: "Studio")) == Symbols.otherMac && PanelFacts.symbol(MacSnapshot(id: "x", title: "Studio", model: "MacBook Air")) == Symbols.laptop)
    }

    // MARK: The review of the finished panel (the project’s own notes)
    @Test func aRequestHereIsShownEvenWhenAnotherReadingFailed() {
        var me = MacSnapshot(id: "pro", title: "Pro"); me.state = .lastKnown; var far = MacSnapshot(id: "mini", title: "Mini"); far.state = .lastKnown
        func ask(_ m: String) -> NeedItem { NeedItem(id: "n", mac: m, text: "Which?", by: "codex", ref: nil, createdAt: Date()) }
        #expect(PanelFacts(Self.fleet([me, far], needs: [ask("pro"), ask("mini")])).needs.map(\.mac) == ["pro"])
        #expect(PanelFacts(Self.fleet([me, far], needs: [ask("pro")]), down: true).needs.isEmpty)
    }
    /// The last answer left the week out, so yesterday's figure neither leads nor warns.
    @Test @MainActor func anOldLimitNeverOutranksACurrentOne() {
        let now = Date(); var week = LimitWindow(id: "week", title: "Week", usedPercent: 99, resetsAt: now.addingTimeInterval(9e4), durationSeconds: 604800); let five = LimitWindow(id: "5h", title: "5 hours", usedPercent: 12, resetsAt: now.addingTimeInterval(9e3), durationSeconds: 18000)
        func facts() -> PanelFacts { PanelFacts(FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro")], accounts: [AccountUsage(id: "a", provider: .claude, email: nil, plan: nil, displayName: "A", signedInOn: ["pro"], limits: Reading([week, five], state: .live, at: now, source: "t"))], needs: [], events: []), now: now) }
        #expect(facts().fullest?.percent == 99 && facts().alerts.isEmpty)
        week.usedPercent = 100
        let m = AppModel(previewFleet: facts().fleet, series: [:]); m.panel.icon = .alerts
        #expect(m.menuBar.drawing == .mark(.idle) && m.menuBar.action == nil)
        m.panel.icon = .usage; #expect(m.menuBar.drawing == .ring(100, isPartial: false))
        week.usedPercent = 99
        week.readAt = now.addingTimeInterval(-4e4); let f = facts(), a = f.accounts[0]
        #expect(f.fullest?.percent == 12 && f.fullest?.isPartial == true && f.alerts.isEmpty && a.tightest?.id == "5h" && a.meters.first?.level == .old && a.meters.first?.lastRead?.hasPrefix("Last reading") == true)
    }
    @Test func roomIsUnknownBeforeItIsYes() {
        func row(_ pressure: String, _ change: (inout MacSnapshot) -> Void = { _ in }) -> PanelPicture.Mac {
            var m = MacSnapshot(id: "pro", title: "Pro"); m.host = HostStats(cpuPercent: 5, load1: 1, cores: 8, memoryUsedPercent: 20, memoryPressure: pressure, onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil); m.drives = [Self.disk(50)]; change(&m); return PanelFacts(Self.fleet([m])).mac(m)
        }
        #expect(row("normal").short == Room.Answer.yes.title && row("unknown").answer == PanelWords.unknown && row("normal") { $0.host?.unread = ["load"] }.answer == PanelWords.unknown)
        #expect(row("critical") { $0.drives = [] }.short == Room.Answer.no.title && row("normal") { $0.drives = [] }.answer == PanelWords.unknown)
    }
    @Test @MainActor func settingsAnAgentAsksForAreSaidAndReviewedInSettings() {
        var m = MacSnapshot(id: "pro", title: "Pro"); let a = SetupRequest(by: "codex", run: nil, fields: [], each: false)
        m.setup = SetupGlance(access: "run", chosen: 1, total: 2, left: [], progress: nil, agentChanges: [], asked: a)
        let f = PanelFacts(Self.fleet([m])); #expect(f.alert?.fix == .settings("setup") && f.alert?.id == "setup/" + a.id && f.has(.request))
        #expect(AppModel(previewFleet: Self.fleet([m]), series: [:]).openNeeds == ["setup/" + a.id])
        m.setup?.asked?.state = .approved; #expect(PanelFacts(Self.fleet([m])).alert == nil)
    }
}
