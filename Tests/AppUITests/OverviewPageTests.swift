import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@Suite @MainActor struct OverviewPageTests {
    /// Live figures that are behind say when they were read, once, under the name of their account. An old reading says it at each limit, and a quiet account says nothing.
    @Test func figuresThatAreBehindSayWhenTheyWereRead() throws {
        let behind = PanelPreview.limitBehind.store.picture.accounts.all; #expect(Set(behind.filter { OverviewLimits.aged($0) != nil }.map(\.id)) == ["claude/a", "codex/a"])
        let old = try #require(PanelPreview.offline.store.picture.accounts.all.first { $0.id == "claude/c" }); #expect(old.isOld && old.readAt != nil && OverviewLimits.aged(old) == nil)
    }
    /// An account whose limits have all passed their reset says when that was due, also while an agent works on it and its reading is minutes old.
    @Test func anAccountWithoutAFigureSaysWhyThereIsNone() throws {
        let now = Date(), week = LimitWindow(id: "week", title: "Week", usedPercent: 97, resetsAt: now.addingTimeInterval(-1500), durationSeconds: 604800)
        let run = AgentRun(id: "r", pid: 7, tool: "codex", host: "SSH", project: nil, startedAt: now.addingTimeInterval(-3600), cpuPercent: 1, busy: true)
        let a = AccountUsage(id: "codex/z", provider: .codex, email: nil, plan: nil, displayName: "z", signedInOn: ["pro"], limits: Reading([week], state: .live, at: now.addingTimeInterval(-18 * 60), source: "test"))
        let row = try #require(PanelFacts(FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro", agents: [run])], accounts: [a], needs: [], events: []), now: now).accounts.first)
        let note = try #require(row.note); #expect(!row.isOld && row.readAt != nil && OverviewLimits.meters(row).isEmpty && note == row.meters.first?.due && OverviewLimits.missing(row) == note)
        let old = try #require(PanelPreview.offline.store.picture.accounts.all.first { $0.id == "claude/c" }); #expect(OverviewLimits.missing(old) == old.readAt)
    }
    @Test func usualDayUsesWholeCountedDaysAcrossTheClockChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 31, hour: 12)))
        let query = UsageQuery(.days7, by: .hour, zone: calendar.timeZone.identifier)
        let period = try UsagePeriod(query, now: now)
        // Six past days, one only partly counted. Sunday has 23 hours.
        let amounts = [0, 10, 20, 1000, 30, 40, 500]
        let bars = period.bars.map { span in
            let day = calendar.component(.day, from: span.start) - 25
            let n = calendar.startOfDay(for: span.start) == span.start ? amounts[day] : 0
            return UsageBar(from: span.start, to: span.end, figures: .init(tokens: .init(newInput: n)), counted: day != 3 || n > 0)
        }
        var week = UsageReport(query: query, from: period.from, to: now, zone: calendar.timeZone.identifier, hourly: true, total: .init(), bars: bars)
        func usual() -> Int? { OverviewDay(today: nil, week: week, now: now, calendar: calendar).usual }
        #expect(usual() == 20)
        week.adding = 1
        #expect(usual() == nil)
        week.adding = nil
        week.bars.removeFirst() // An incomplete first day must drop out too.
        #expect(usual() == 25)
        week.bars.removeFirst(48)
        #expect(usual() == nil)
    }

    @Test func usualByNowUsesOnlyTheMatchingPartOfEachDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 31, hour: 12, minute: 30)))
        let query = UsageQuery(.days7, by: .hour, zone: calendar.timeZone.identifier)
        let period = try UsagePeriod(query, now: now)
        let bars = period.bars.map { span in
            let hour = calendar.component(.hour, from: span.start)
            let n = hour == 8 ? 10 : hour == 12 ? 20 : hour == 18 ? 500 : 0
            return UsageBar(from: span.start, to: span.end, figures: .init(tokens: .init(newInput: n)))
        }
        var week = UsageReport(query: query, from: period.from, to: now, zone: calendar.timeZone.identifier, hourly: true, total: .init(), bars: bars)
        func comparison() -> OverviewDay { OverviewDay(today: nil, week: week, now: now, calendar: calendar) }
        #expect(comparison().byNow && comparison().estimated && comparison().usual == 20)
        for i in week.bars.indices where calendar.component(.hour, from: week.bars[i].from) == 18 { week.bars[i].counted = false }
        #expect(comparison().usual == 20)
        let daily = try UsagePeriod(UsageQuery(.days7, by: .day, zone: calendar.timeZone.identifier), now: now)
        week.hourly = false
        week.bars = daily.bars.map { UsageBar(from: $0.start, to: $0.end, figures: .init(tokens: .init(newInput: 530))) }
        #expect(!comparison().byNow && !comparison().estimated && comparison().usual == 530)
    }

    @Test func closeLinesKeepTheirNamesOnlyInTheKey() {
        #expect(OverviewGraph.clearEnds([5, 42, 58, 130]) == [0, 3])
        #expect(OverviewGraph.clearEnds([100, 100]) == [])
        #expect(OverviewGraph.clearEnds([20, 40]) == [0, 1])
    }

    @Test func unknownAndYesterdayAreNeverZeroToday() {
        let now = Date(), start = Calendar.current.startOfDay(for: now)
        var today = UsageReport(query: .init(.today), from: start, to: now, zone: TimeZone.current.identifier,
                                hourly: true, total: .init(), bars: [.init(from: start, to: now, counted: false)])
        func day() -> OverviewDay { OverviewDay(today: today, week: nil, now: now) }
        #expect(day().today == nil && day().partial)
        today.bars[0].counted = true
        #expect(day().today == 0)
        today.adding = 1
        #expect(day().today == nil && day().partial)
        today.adding = nil
        today.from = start.addingTimeInterval(-86400)
        #expect(day().today == nil)
    }

    @Test func everyAccountAndBothOrdinaryResetsReachAccounts() throws {
        let store = DashPreview.nine.store
        store.go(.now)
        let rows = store.overview.limitRows
        #expect(rows.count == 9)
        let row = try #require(rows.first { $0.meters.contains { $0.id == "5h" } && $0.meters.contains { $0.id == "week" } })
        let meters = OverviewLimits.meters(row)
        #expect(meters.map(\.id) == ["5h", "week"])
        for meter in meters {
            store.show(account: row.id, meter: meter.id)
            #expect(store.part == .limits && store.accounts.limit?.id == meter.id && store.accounts.chosen?.id == row.id)
        }
    }

    @Test func pendingHoursAndGapsQualifyTheTotalAndPreventAContinuousPlot() throws {
        let now = Date(), query = WorkPicture.Span.week.query
        var week = DashPreview.report(query, now)
        func reading() -> OverviewTokens { OverviewTokens(week, now: now) }
        #expect(reading().canPlot)
        var reply = Answer(req: "preview", outcome: .partial, text: "Some models have no price.")
        week = try DashReads.report(Wire.value(week), answer: reply)
        #expect(reading().canPlot)
        reply.text += "\nThis is partial: 2 hours with new requests are still being added up. Ask again in a minute."
        week = try DashReads.report(Wire.value(week), answer: reply)
        #expect(week.adding == 2 && !reading().canPlot)
        #expect(reading().label?.contains(DashWords.partCounted) == true)
        week.adding = nil
        week.bars[4].counted = false
        #expect(reading().partial && !reading().canPlot && reading().total == week.total.tokens.total)
        week.bars.remove(at: 4)
        #expect(!reading().canPlot)
        week = DashPreview.report(query, now)
        let used = try #require(week.bars.firstIndex { $0.figures.tokens.total > 0 })
        week.bars[used].parts = []
        #expect(!reading().canPlot && reading().total == week.total.tokens.total)
    }

    /// What is read again from the cache is part of the figure, so it is part of the lines and rows beside it too.
    @Test(arguments: [WorkPicture.Span.today, .week]) func theLinesAddUpToTheFigure(span: WorkPicture.Span) throws {
        let reads = DashPreview.overview.store.reads, now = Date(), period = try UsagePeriod(span.query, now: now), last = try #require(period.bars.indices.last)
        let one = UsageFigures(tokens: .init(newInput: 300, cacheRead: 9_000, output: 700)), two = UsageFigures(tokens: .init(newInput: 40, output: 60))
        var both = one; both += two
        let bars = period.bars.enumerated().map { i, d in UsageBar(from: d.start, to: d.end, figures: i == last ? both : .init(), parts: i == last ? [.init(provider: .claude, figures: one), .init(provider: .codex, figures: two)] : []) }
        reads.keep(UsageReport(query: span.query, from: period.from, to: now, zone: TimeZone.current.identifier, hourly: true, total: both, bars: bars), for: span.query)
        let work = WorkPicture(reads: reads, chats: nil, span: span, measure: .tokens, now: now)
        #expect(work.tokens == 10_100 && work.reading.canPlot)
        #expect(work.lines.map { Int($0.total) } == [10_000, 100] && work.lines.reduce(0) { $0 + $1.total } == Double(work.tokens ?? 0))
    }

    /// The large figure is the one that was picked, and the rows beside the chart add up to it.
    @Test(arguments: [WorkPicture.Span.today, .week]) func theLargeFigureIsWhatIsPicked(span: WorkPicture.Span) {
        let s = DashPreview.overview.store; s.workSpan = span
        let tokens = s.overview.work
        #expect(tokens.headline.figure == Figures.tokens(tokens.tokens ?? -1) && tokens.headline.label == PanelWords.join([span.title, DashWords.tokens]))
        s.workMeasure = .chats; let chats = s.overview.work
        #expect(chats.measure == .chats && chats.headline.figure == Figures.number(Int(chats.lines.reduce(0) { $0 + $1.total })) && chats.headline.label == PanelWords.join([span.title, say("Chat.chatsMeasure")]))
    }

    /// The Mac a person sits at says when it was last read, and another one since when it is away. How either is now is not known.
    @Test func thisMacIsNeverAway() throws {
        let macs = DashPreview.down.store.overview.macs, mine = macs.first { $0.isMe }, me = try #require(mine)
        #expect(!me.isLive && me.word == DashWords.unknown && !me.way.isEmpty)
        let others = macs.filter { !$0.isMe && $0.steps == nil }; #expect(others.allSatisfy { $0.word == Room.Answer.unknown.title && !$0.way.isEmpty })
    }

    /// A menu that closes takes the keys from the field it has just opened. That is no answer to it.
    @Test func aNameOpenedFromAMenuStaysOpen() {
        #expect(NameLabel.wasTaken(openFor: 0.05, sinceAct: 0.3, hasTyped: false) && NameLabel.wasTaken(openFor: 0.9, sinceAct: 1.2, hasTyped: false), "also when the Mac is slow")
        #expect(!NameLabel.wasTaken(openFor: 2, sinceAct: 0.01, hasTyped: false), "a click elsewhere ends it")
        #expect(!NameLabel.wasTaken(openFor: 0.05, sinceAct: 0.3, hasTyped: true))
    }

    /// Accounts speak the same way here as in the menu and on their own page: used, or left when a person chose that.
    @Test func limitsFollowTheChosenDirection() {
        #expect(CataloguePanel().limits == .used)
        #expect(OverviewLimits.words(30, isLeft: false) == PanelWords.used(PanelWords.percent(30)) && OverviewLimits.words(30, isLeft: true) == PanelWords.left(PanelWords.percent(70)))
        #expect(OverviewLimits.words(nil, isLeft: true) == DashWords.unknown)
    }

    @Test func aWeekCannotClearTodaysFailure() {
        let reads = DashPreview.overview.store.reads, now = Date()
        let today = WorkPicture.Span.today.query, week = WorkPicture.Span.week.query
        #expect(reads.usage(today) != nil)
        reads.failedUsage(today, problem: "Unavailable")
        reads.keep(DashPreview.report(week, now), for: week)
        #expect(reads.usage(today) == nil && reads.usageProblem(for: today) != nil)
        #expect(reads.usage(week) != nil && reads.usageProblem(for: week) == nil)
        reads.keep(DashPreview.report(today, now), for: today)
        #expect(reads.usageProblem(for: today) == nil)
    }

    @Test func rankByRemainingOrdinaryAllowanceThenResetWithUnknownLast() throws {
        let store = DashPreview.nine.store
        store.go(.now)
        let sample = try #require(store.overview.limitRows.first {
            $0.meters.contains { $0.id == "5h" } && $0.meters.contains { $0.id == "week" }
        })
        func row(_ id: String, _ five: Double?, _ week: Double?, _ reset: Double) -> PanelPicture.Account {
            var a = sample; a.id = id
            a.meters = a.meters.filter { $0.id == "5h" || $0.id == "week" }
            for i in a.meters.indices {
                let used = a.meters[i].id == "5h" ? five : week
                a.meters[i].used = used; a.meters[i].level = used == nil ? .old : .calm
                a.meters[i].to = Date(timeIntervalSinceReferenceDate: reset)
            }
            return a
        }
        let unknown = row("u", nil, nil, 0)
        let rows = [unknown, row("a", 90, 10, 1), row("b", 10, 20, 4), row("c", 20, 10, 2), row("d", 5, 100, 3)]
        #expect(OverviewLimits.ordered(rows).map(\.id) == ["c", "b", "a", "d", "u"])
        #expect(OverviewLimits.meters(unknown).isEmpty)
    }

    @Test func fullExtraDoesNotReplaceEitherOrdinaryWindow() throws {
        let now = Date()
        func window(_ id: String, used: Double, duration: Double) -> LimitWindow {
            LimitWindow(id: id, title: id, usedPercent: used, resetsAt: now.addingTimeInterval(duration / 2), durationSeconds: duration)
        }
        var extra = window("extra", used: 100, duration: 18000); extra.extra = true
        let windows = [extra, window("week", used: 50, duration: 604800), window("5h", used: 20, duration: 18000)]
        var account = try #require(DashPreview.overview.store.model.fleet?.accounts.first)
        account.limits = Reading(windows, state: .live, at: now, source: "sample"); account.paces = nil
        let fleet = FleetSnapshot(me: "here", macs: [], accounts: [account], needs: [], events: [])
        let row = try #require(PanelFacts(fleet, now: now).accounts.first)
        #expect(AccountsPicture.Row(account: row, line: nil).stop?.id == "extra")
        #expect(OverviewLimits.meters(row).map(\.id) == ["5h", "week"])
    }

    @Test func settingsFaultsOnlyOpenSettingsOnTheirOwnMac() throws {
        var local = MacSnapshot(id: "here", title: "This Mac")
        local.proxy = ProxyStatus(state: .failed, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: "")
        local.backup = BackupStatus(running: false, destination: "sample", lastFinished: nil, sources: [], health: .problem, message: "")
        let spec = StoreSpec(id: "sample", tool: .codex, title: "Sample", path: "/sample")
        local.storage = StorageStatus(roots: [], stores: [.init(spec: spec, phase: .needsAttention, rootID: nil, resolvedPath: "", bytes: 0, files: 0, keptOriginal: nil, progress: nil, health: .problem, message: "")])
        var remote = local; remote.id = "there"; remote.title = "Other Mac"
        let fleet = FleetSnapshot(me: local.id, macs: [local, remote], accounts: [], needs: [], events: [])
        let alerts = DashFacts(PanelFacts(fleet)).alerts
        let store = DashStore(model: AppModel(previewFleet: fleet, series: [:]))
        for (issue, tab) in [(AppUI.Issue.vpn, "vpn"), (.storage, "storage"), (.backup, "backups")] {
            let here = try #require(alerts.first { $0.issue == issue && $0.mac == local.id })
            let there = try #require(alerts.first { $0.issue == issue && $0.mac == remote.id })
            #expect(here.fix == .settings(tab))
            #expect(there.fix == .dashboard && there.button == PanelWords.showMac)
            store.show(there)
            #expect(store.part == .compare && store.place.mac == remote.id)
        }
    }

    @Test func requestsMatchMacIDsAndOnlyVisibleUnansweredChatsNeedTitles() throws {
        let now = Date(), request = NeedItem(id: "ask", mac: "one", text: "Ready?", by: "codex", ref: nil, createdAt: now)
        for title in ["Identical", "The long name of a sample computer"] {
            let macs = ["one", "two", "three"].map { MacSnapshot(id: $0, title: title) }
            let fleet = FleetSnapshot(me: "one", macs: macs, accounts: [], needs: [request], events: [])
            let names = ChatLine.Names(macs: Dictionary(uniqueKeysWithValues: macs.map { ($0.id, String(title.prefix(24))) }))
            let lines = macs.map { mac in
                var f = RunFact(mac: mac.id, run: "q", provider: .codex); f.claim = "needs-owner"
                return ChatLine(f, title: nil, names: names, now: now)
            }
            let needs = DashFacts(PanelFacts(fleet, now: now)).needs(lines)
            #expect(needs.count == 3 && needs.first?.item?.chat == "one/q")
            let first = try #require(needs.first { $0.chat?.macID == "two" })
            #expect(NeedsCard.questions(needs, first: needs.first, expanded: false, visible: true).isEmpty)
            #expect(NeedsCard.questions(needs, first: first, expanded: false, visible: true) == Set(["two/q"]))
            #expect(NeedsCard.questions(needs, first: first, expanded: true, visible: true) == Set(["two/q", "three/q"]))
            #expect(NeedsCard.questions(needs, first: first, expanded: true, visible: false).isEmpty)
        }
    }

    #if DEBUG
    @Test func overviewLabelsFitTheirRows() async throws {
        for scene in [DashPreview.overviewOne, .overview, .review, .empty, .down, .nine] {
            let store = scene.store
            if scene == .nine {
                store.go(.now)
                #expect(store.overview.limitRows.count == 9)
            }
            if scene == .overviewOne {
                let facts = try #require(store.chats.reads.lists[ChatStore.week]?.facts)
                #expect(!facts.isEmpty && facts.allSatisfy { $0.mac == store.model.fleet?.me })
                #expect(store.overview.macs.count == 1)
            }
            if scene == .overview {
                #expect(store.overview.macs.count == 3 && store.overview.macs.contains { !$0.isLive })
            }
            for width in [CGFloat(900), 1180, 1720] {
                try await checkLabels(store, windowWidth: width, dark: scene == .nine || scene == .down)
            }
        }
    }

    private func checkLabels(_ store: DashStore, windowWidth: CGFloat, dark: Bool) async throws {
        // The ideal sidebar, its divider, and DashScroll's margins and maximum width.
        let width = min(1480, windowWidth - 185) - 2 * DashLook.edge
        let probe = OverviewProbe(), p = store.overview
        let page = OverviewContent(store: store, picture: p, showAgents: {}).monospacedDigit()
            .frame(width: width, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
            .coordinateSpace(name: "overview").environment(\.overviewProbe, probe)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: page)
        host.sizingOptions = [.intrinsicContentSize]; host.safeAreaRegions = []
        var size = CGSize(width: width, height: ceil(host.intrinsicContentSize.height))
        let window = NSWindow(contentRect: CGRect(origin: .init(x: -9000, y: -9000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
        defer { window.close() }
        let accounts = p.limitRows.prefix(4)
        let meters = accounts.reduce(0) { $0 + OverviewLimits.meters($1).count }
        let agents = min(4, p.agents.count + (store.showsIdle ? p.idle.count : 0))
        let unknown = accounts.count { OverviewLimits.meters($0).isEmpty }
        let expected = ["mac/": p.macs.count, "agent/": agents, "doing/": agents, "time/": agents, "account/": accounts.count,
                        "unknown/": unknown, "period/": meters, "share/": meters, "reset/": meters]
        func count(_ prefix: String) -> Int { probe.labels.keys.count { $0.hasPrefix(prefix) } }
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            if expected.allSatisfy({ count($0.key) == $0.value }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        for (prefix, n) in expected { #expect(count(prefix) == n, "\(prefix) at \(windowWidth)") }
        // Texts that know their width now may have more lines than at the first look.
        size.height = ceil(host.intrinsicContentSize.height); window.setContentSize(size); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(30))
        if store.reads.usage(WorkPicture.Span.today.query) != nil {
            // Before anything was used today the seven days stand there.
            #expect(probe.labels.keys.contains("today") || probe.labels.keys.contains("week"))
        }
        let agentsHeading = try #require(probe.labels["heading/" + PanelWords.agents]?.frame)
        let accountsHeading = try #require(probe.labels["heading/" + PanelWords.accounts]?.frame)
        #expect(abs(agentsHeading.minY - accountsHeading.minY) <= 1)
        if store.reviewed != nil {
            let request = try #require(probe.labels.first { $0.key.hasPrefix("request/") }?.value.frame)
            #expect(request.maxY < agentsHeading.minY)
        }
        for agent in p.agents.prefix(4) { #expect(probe.labels.keys.contains("agent/" + agent.id)) }
        let samples = Array(probe.labels.values)
        for (index, sample) in samples.enumerated() {
            let frame = sample.frame
            #expect(frame.width > 0 && frame.height > 0 && frame.minX >= -1 && frame.maxX <= width + 1)
            #expect(frame.minY >= -1 && frame.maxY <= size.height + 1)
            let text = SwiftUI.Text(sample.value).font(sample.font).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            let full = NSHostingController(rootView: text).sizeThatFits(in: CGSize(width: frame.width + 1, height: 500))
            #expect(full.width <= frame.width + 2 && full.height <= frame.height + 2)
            let other = samples.dropFirst(index + 1).map { $0.frame }
            #expect(!other.contains { $0.intersects(frame.insetBy(dx: 1, dy: 1)) })
        }
    }
    #endif
}
