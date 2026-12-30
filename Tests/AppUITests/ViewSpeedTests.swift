import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// What the window keeps instead of working it out again must say the same as before.
@MainActor @Suite(.serialized) struct ViewSpeedTests {
    @Test func aRowIsToldOnlyOfItself() {
        let p = PointedRow(), a = p.row("a"), b = p.row("b"); #expect(p.row("a") === a)
        final class Count: @unchecked Sendable { var n = 0 }
        let told = Count(); withObservationTracking { _ = b.isOn; _ = b.isOnly } onChange: { told.n += 1 }
        p.on("a"); p.only = "a"; #expect(a.isOn && a.isOnly && !b.isOn && !b.isOnly && told.n == 0)
        p.on("b"); #expect(!a.isOn && b.isOn && told.n == 1)
        p.only = nil; #expect(!a.isOnly); p.only = "c"; #expect(p.row("c").isOnly && !p.row("c").isOn)
    }
    /// The number in the sidebar comes from kept lines, on every page.
    @Test func theSidebarCountsTheSameAsOverview() throws {
        for q in [DashPreview.overview, .agents, .trouble] {
            let s = q.store; s.draw(force: true); let c = s.chats, whole = c.newest()?.lines ?? []
            #expect(!whole.isEmpty && c.newestLines().map(\.id) == whole.map(\.id) && c.newestLines().map(\.mark) == whole.map(\.mark) && c.newestLines().map(\.title) == whole.map(\.title), "\(q)")
            // Moving a chat changes its project, so the kept ones are left.
            let id = try #require(whole.first?.id); c.reads.note(project: "Orchard", of: [id]); #expect(c.newestLines().map(\.project) == (c.newest()?.lines ?? []).map(\.project), "\(q)")
        }
    }
    @Test func aChatIsFoundByItsPlace() throws {
        let c = DashPreview.agents.store.chats, r = c.reads, q = c.query, all = try #require(r.lists[q]?.facts); #expect(all.count > 10)
        for f in all { #expect(r.fact(f.id, in: q)?.id == f.id) }
        #expect(r.fact("nobody", in: q) == nil); let one = all[3].id; r.note(project: "Orchard", of: [one]); #expect(r.fact(one, in: q)?.project == "Orchard")
    }
    @Test func theWindowKeepsItsSizeWhenItTakesTheView() {
        final class Count: @unchecked Sendable { var n = 0 }
        let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; defer { w.close() }
        let host = NSHostingController(rootView: Color.clear), size = w.frame.size, least = NSSize(width: 900, height: 600)
        host.sizingOptions = []; w.contentMinSize = least
        let count = Count(), note = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: nil) { _ in count.n += 1 }
        defer { NotificationCenter.default.removeObserver(note) }
        WindowPlace.fill(w, with: host)
        #expect(count.n == 0 && w.frame.size == size && w.contentMinSize == least)
    }
    @Test func theWindowHasThePageTitleAndToolbarBeforeItIsShown() {
        let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.title = "App"; defer { w.close() }
        let size = w.frame.size, host = NSHostingController(rootView: NavigationSplitView { SwiftUI.Text("Page") } detail: {
            Color.clear.navigationTitle("Page").toolbar { Button("Go") {} }
        })
        host.sizingOptions = []; host.sceneBridgingOptions = [.title, .toolbars]
        WindowPlace.fill(w, with: host)
        #expect(w.title == "Page"); #expect(w.toolbar != nil); #expect(w.frame.size == size)
    }
    /// The page is asked for its size once, for the room it has, and has all of it.
    @Test func aPageIsLaidOutForItsOwnRoomOnly() {
        final class Seen { var widths: Set<CGFloat> = [] }
        struct Tells: Layout { let seen: Seen
            func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { seen.widths.insert(proposal.width ?? -1); return proposal.replacingUnspecifiedDimensions() }
            func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {}
        }
        let seen = Seen(), v = NSHostingView(rootView: WholeRoom { Tells(seen: seen) { Color.clear } }); v.frame = .init(x: 0, y: 0, width: 700, height: 500); v.layoutSubtreeIfNeeded(); _ = v.fittingSize; _ = v.intrinsicContentSize
        #expect(seen.widths == [700])
    }
    /// The same colour is the same thing each time, or every page would be drawn again at every reading.
    @Test func aColourIsMadeOnce() {
        for h in [Hue.claude, .codex, .of(.claude, 2), .of(brand: "nobody-knows"), Hue(family: .codex, own: 0x336699)] { #expect(h.solid == h.solid && Colours.shippedColour(h) == Colours.shippedColour(h)) }
        #expect(Hue.claude.solid != Hue.codex.solid && Hue.of(.claude, 1).solid != Hue.claude.solid)
        let was = Colours.picked; defer { Colours.picked = was }; Colours.picked = [:]; let own = Hue.claude.solid
        Colours.picked = [.claude: 0x2266CC]; let blue = Hue.claude.solid; #expect(blue != own && Hue.claude.solid == blue); Colours.picked = [:]; #expect(Hue.claude.solid == own)
        for q in [DashPreview.overview, .accounts, .usage, .macs, .agents] {
            let s = q.store, t = s.clock(); s.clock = { t }; s.draw(force: true); let a = (s.overview, s.accounts, s.usage, s.macs); s.draw(force: true); #expect(a.0 == s.overview && a.1 == s.accounts && a.2 == s.usage && a.3 == s.macs, "\(q)")
        }
    }
    /// The words a chart measures are measured once, each size and each kind of figures for itself.
    @Test func aKeptWidthIsTheRightOne() {
        for t in ["12M", "Previous", "28 Dec"] { for _ in 0..<2 {
            #expect(ChartType.width(t) == (t as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)]).width.rounded(.up))
            #expect(ChartType.width(t, size: 11) == (t as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)]).width.rounded(.up))
            #expect(ChartType.small(t) == (t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width.rounded(.up))
        } }
    }
}
