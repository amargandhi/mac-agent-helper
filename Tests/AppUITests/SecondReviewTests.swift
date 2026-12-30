import AppKit
import Foundation
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// Faults a second reading of the code found in the panel, History, Usage and Settings, so that they stay away.
@MainActor @Suite(.serialized) struct SecondReviewTests {      // one name at a time is open for writing
    // MARK: The panel and its icon

    /// The menu of the icon opens where the panel is closed, whose picture can be hours old.
    @Test func theMenuOfTheIconSaysWhatIsTrueNow() throws {
        let m = PanelPreview.quiet.store.model, me = try #require(m.fleet?.macs.firstIndex { $0.id == m.fleet?.me })
        var r = try #require(m.fleet?.macs[me].awake?.report); r.mode = .auto; r.preset = "one"; m.fleet!.macs[me].awake!.report = r
        let s = PanelStore(model: m); s.settle(); s.didClose()
        func first() -> String? { s.appMenu().items.first { $0.title == PanelWords.keepAwake }?.submenu?.items.first?.title }
        #expect(first() == PanelWords.endTimer)
        m.fleet!.macs[me].awake!.report!.preset = nil
        #expect(first() == PanelWords.keepAwake(for: PanelWords.span(r.settings.duration)))
    }
    /// Without an account there is no limit and no use, but every Mac still has a processor.
    @Test func aGraphOfTheMacsNeedsNoAccount() throws {
        let m = PanelPreview.graphCPU.store.model; m.fleet!.accounts = []
        let s = PanelStore(model: m); s.settle()
        #expect(s.picture.phase == .noAccounts && s.graph?.processors.isEmpty == false && s.stops.contains(.graph))
        m.panel.charts = [.init(.week), .init(.cpu)]; s.update()
        #expect(s.graphsAbove.map(\.slot) == [1], "a graph that needs accounts stays away, and the other keeps its place")
    }
    /// A graph that was opened from the panel never asks for a breakdown its own filter has taken.
    @Test func anOpenedGraphIsNotBrokenDownByItsOwnFilter() throws {
        let s = PanelPreview.graphProjects.store, dash = DashStore(model: s.model)
        let c = PanelChart(.cost, .days30, by: .project, only: [PanelChart.Split.project.selectionID("p1")])
        try #require(s.destinations(c).first).open(dash)
        #expect(dash.query.project == "p1" && !dash.place.filters.contains { $0.group == dash.place.group } && dash.place.group == .chat)
        let mine = PanelPreview.graphAccounts.store; dash.pick(group: .mac)
        try #require(mine.destinations(.init(.tokens, by: .total, macs: .this)).first).open(dash)
        #expect(dash.query.mac != nil && dash.place.group != .mac)
    }
    /// Where a graph is the list itself, and Add graph has gone, what went wrong still has a place, and one only.
    @Test func whatWentWrongWithAGraphIsAlwaysSaid() {
        func height(_ v: some View, _ s: PanelStore) -> CGFloat { NSHostingController(rootView: v.font(PanelLook.name)).sizeThatFits(in: .init(width: s.width, height: 4000)).height }
        var grew: [CGFloat] = []
        for (p, isList) in [(PanelPreview.graph, true), (.graphTokens, false), (.quiet, false)] {
            let s = p.store; #expect((s.listSlot != nil) == isList, "\(p.rawValue)"); let foot = height(PanelControls(store: s), s), above = height(PanelMiddle(store: s), s)
            s.actions.say("It was not kept.", beside: "graph"); grew.append(height(PanelControls(store: s), s) - foot); #expect(height(PanelMiddle(store: s), s) == above, "\(p.rawValue)")
        }
        #expect(grew.allSatisfy { $0 > 8 && abs($0 - grew[0]) < 6 }, "\(grew)")
    }

    /// The figure beside the icon goes after six minutes, also when the menu has not been opened since.
    @Test func theTokensBesideTheIconAreReadWhileThePanelIsClosed() async throws {
        let n = Count(), path = NSTemporaryDirectory() + "sc\(UUID().uuidString.prefix(6)).s", fleet = try #require(PanelPreview.quiet.store.model.fleet)
        let server = try TinyHelper(path) { q in n.add(q.verb); return q.verb == "usage" ? Answer(req: q.id, outcome: .notDone, error: Failure(.failed, "Busy.")) : Answer(req: q.id, data: Wire.value(fleet)) }; defer { server.stop() }
        let m = AppModel(socket: path); await m.refresh(); try #require(m.connection == .live); let s = PanelStore(model: m)
        func settle() async throws { try await Task.sleep(for: .milliseconds(400)) }
        m.panel.beside = "highest"; s.keepCaption(); try await settle(); #expect(n["usage"] == 0)
        m.panel.beside = "tokens"; m.today = PanelPreview.today(Date()); s.keepCaption(); try await settle(); #expect(n["usage"] == 0, "what is there is still good")
        m.today = PanelPreview.today(Date().addingTimeInterval(-300)); s.keepCaption(); s.keepCaption(); try await settle(); #expect(n["usage"] == 1, "one at a time")
        s.keepCaption(); try await settle(); #expect(n["usage"] == 1, "after a failure not at once again")
        // The price comes from the same report, so a row that has only the price keeps it fresh too.
        let other = PanelStore(model: m); m.panel.strip = MenuStrip([.init(.face), .init(.cost)]); other.keepCaption(); try await settle(); #expect(n["usage"] == 2)
        m.panel.strip = MenuStrip([.init(.face), .init(.cpu)]); PanelStore(model: m).keepCaption(); try await settle(); #expect(n["usage"] == 2, "nothing of today stands in the row")
    }
    /// What the mouse can press, the keys can reach.
    @Test func theKeysReachReplayAndTheMenuOfAnOpenMac() throws {
        let s = PanelPreview.graphTokens.store; #expect(!s.stops.contains(.replay(0)))
        s.cursors[0].replay.track = ReplayTrack(stops: [0, 0.3, 0.6, 1]); defer { s.cursors[0].replay.stop() }
        let i = try #require(s.stops.firstIndex(of: .replay(0))); #expect(s.stops[i - 1] == .graphMenu && s.stops[i + 1] == .graph)
        let o = PanelPreview.macOpen.store, id = try #require(o.openMac), k = try #require(o.stops.firstIndex(of: .showMac(id))); #expect(o.stops[k + 1] == .macOptions(id))
        #expect(!PanelPreview.macs.store.stops.contains { if case .macOptions = $0 { true } else { false } }, "a closed one has no menu to reach")
    }

    // MARK: Usage

    @Test func theWayBackLeavesNoPeriodThatNeedsAnAccount() {
        let s = DashPreview.overview.store; s.go(.tokens)
        s.only(UsageFilter(group: .project, id: "p1", title: "One")); s.pick(group: .account)
        s.only(UsageFilter(group: .account, id: "claude/a", title: "A")); s.pick(range: .reset); #expect(s.ranges.contains(.reset))
        s.keep(first: 1); #expect(s.place.filters.map(\.group) == [.project] && s.ranges.contains(s.place.range) && s.query.range == .days7)
        s.back(); #expect(s.query.range == .reset && s.query.account == "claude/a")
        s.remove(s.place.filters.last); #expect(s.query.range == .days7)
    }

    /// The breakdown can change while a click waits for a second one.
    @Test func aClickThatWaitedFiltersWhatWasClickedOrNothing() {
        let s = DashPreview.overview.store; s.go(.tokens); s.pick(group: .project)
        let apollo = UsageFilter(group: .project, id: "Apollo", title: "Apollo"), then = s.query
        s.pick(group: .model); s.only(apollo, of: then); #expect(s.place.filters.isEmpty && s.place.group == .model)
        s.pick(group: .project); s.only(apollo, of: then); #expect(s.query.project == "Apollo" && s.query.model == nil)
    }

    // MARK: Settings and Macs

    private final class Count: @unchecked Sendable { private let l = NSLock(); private var n: [String: Int] = [:]; func add(_ v: String) { l.withLock { n[v, default: 0] += 1 } }; subscript(_ v: String) -> Int { l.withLock { n[v] ?? 0 } } }
    /// Another window can be seen while this one is in the Dock.
    @Test func aHiddenSettingsPageAsksForNothing() async throws {
        let n = Count(), path = NSTemporaryDirectory() + "sr\(UUID().uuidString.prefix(6)).s"
        let server = try TinyHelper(path) { q in n.add(q.verb); return Answer(req: q.id) }; defer { server.stop() }
        let m = AppModel(socket: path); m.viewerOpened(); defer { m.viewerClosed() }; #expect(m.isWatched)
        let dash = DashStore(model: m, part: .macSettings, defaults: nil); #expect(!dash.isSeen && !dash.settings.isWatched)
        await dash.settings.watch("mailbox"); #expect(n["mailbox"] == 0)
        dash.seen(true); #expect(dash.settings.isWatched)
        let t = Task { await dash.settings.watch("mailbox") }; for _ in 0..<100 where n["mailbox"] == 0 { try await Task.sleep(for: .milliseconds(20)) }
        t.cancel(); await t.value; #expect(n["mailbox"] == 1); dash.seen(false); #expect(!dash.settings.isWatched)
    }
    /// Crossing the width at which the picture of the menu comes beside the choices.
    @Test func theMenuBarChoicesStayWhileTheWindowChanges() async throws {
        let h = NSHostingController(rootView: SettingsRoot(store: SettingsStore(model: PanelPreview.busy.store.model, preview: .ready), navigator: SettingsNavigator(tab: .menubar))); h.sizingOptions = []
        let w = NSWindow(contentViewController: h); w.isReleasedWhenClosed = false; w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); defer { w.close() }
        func choices(_ width: CGFloat) async throws -> NSScrollView {
            w.setContentSize(.init(width: width, height: 640)); try await Task.sleep(for: .milliseconds(700))
            func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
            return try #require(all(w.contentView!).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX })
        }
        let wide = try await choices(900), narrow = try await choices(680), again = try await choices(900); #expect(wide === narrow && narrow === again)
    }

    // MARK: History

    @Test func theBarsOfOneProjectNeverStandOverAnother() {
        let s = DashPreview.agents.store, c = s.chats
        c.reads.keep(ChatPreview.summary([], ChatQuery(), s.clock()), for: ChatQuery(), now: s.clock()); c.draw(); #expect(c.days != nil)
        let before = c.rows.map(\.id); s.narrow { $0.only[.project] = "A project that is still counted" }
        #expect(c.isWaiting && c.isHeadOld && c.rows.map(\.id) == before, "until it is answered they stand over their own chats, quiet, and nothing jumps")
        c.reads.keep(RunFactPage(runs: ChatPreview.facts(s.clock(), count: 3), next: nil, total: 3), for: c.query, now: s.clock()); c.draw(); #expect(!c.isWaiting && c.days == nil)
    }
    /// The first project can be made from the menu of a chat, and one that was put away can be brought back.
    @Test func theProjectsHaveTheirPlaceWhenThereIsNone() {
        let s = DashPreview.agents.store, c = s.chats, now = s.clock(), q = s.place.chats.whole, r = q.range(now)
        func keep(_ all: [ProjectRow]) { c.reads.keep(projects: ProjectList(projects: all, folders: [], foldersLeftOut: 0, total: .init(), none: .init(tokens: .init(cacheRead: 9), chats: 1), from: r.lowerBound, to: r.upperBound, coverage: .init(), stamp: "1"), for: q, now: now); c.draw() }
        keep([]); #expect(c.canSort && c.projects.isEmpty && !c.hasProjects && !c.isNaming)
        c.startProject([]); #expect(c.isNaming, "the row of projects has the field for its name"); Renaming.shared.open = nil; #expect(!c.isNaming)
        var old = ProjectRow(id: "project/old", name: "Winter film", figures: .init()); old.archived = true
        keep([old]); #expect(c.projects.isEmpty && c.archived.count == 1 && c.hasProjects)
    }
    /// The field of a name can be made anew while somebody writes in it.
    @Test func aNameThatIsBeingWrittenOutlivesItsField() throws {
        let r = Renaming.shared; defer { r.open = nil }; var kept: [NSWindow] = []; defer { withExtendedLifetime(kept) {} }
        func field() throws -> NSTextField {      // on screen nowhere: the view alone is asked
            let v = NSHostingView(rootView: NameLabel(name: "Old name", key: "test.name", keep: { _ in true })); v.frame = .init(x: 0, y: 0, width: 300, height: 40)
            let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: true); w.isReleasedWhenClosed = false; w.contentView = v; v.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date() + 0.05); v.layoutSubtreeIfNeeded(); kept.append(w)
            func find(_ v: NSView) -> NSTextField? { if let t = v as? NSTextField, t.isEditable { return t }; return v.subviews.lazy.compactMap(find).first }
            return try #require(find(v))
        }
        r.open = "test.name"; #expect(try field().stringValue == "Old name")
        r.draft = "Half a na"; #expect(try field().stringValue == "Half a na")
        r.open = nil; r.open = "test.name"; #expect(r.draft == nil); #expect(try field().stringValue == "Old name")
    }
    /// A closed fold stands for more chats than there are rows, and then every line was looked for among all rows.
    @Test func allOfTenThousandAreGatheredAtOnce() {
        let s = DashPreview.agents.store, c = s.chats, now = s.clock(), q = s.place.chats
        let alike = (0..<3).map { i in var f = RunFact(mac: "pro", run: "same\(i)", provider: .codex); f.lastRequest = now.addingTimeInterval(-60 - Double(i)); f.started = f.lastRequest; f.project = "P"; f.app = "Codex exec"; f.stop = .finished; return f }
        let facts = alike + ChatPreview.facts(now, count: 9_997, days: 6); var titles = ChatPreview.titles(facts); for f in facts { titles[f.run] = titles[f.run].map { "\($0) \(f.run)" } }; for f in alike { titles[f.run] = "The very same words each time" }
        c.reads.keep(RunFactPage(runs: facts, next: nil, total: facts.count, coverage: .init(), titles: titles), for: q, now: now); c.draw()
        let ids = c.chats(Set(c.rows.map(\.id))); #expect(ids.count > c.rows.count, "\(ids.count) and \(c.rows.count)")
        var got: [ChatLine] = []; let took = ContinuousClock().measure { got = c.lines(ids) }
        #expect(got.count == ids.count && Set(got.map(\.id)) == ids); #expect(took < .seconds(1), "\(took)")
    }
}
