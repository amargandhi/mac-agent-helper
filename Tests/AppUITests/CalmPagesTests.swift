import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// What the pointer touches changes only what it touches, and what is about to open is ready.
@MainActor @Suite(.serialized) struct CalmPagesTests {
    /// Counts how often what stands in it is measured or put in its place.
    private struct Tells: Layout {
        final class Count { var n = 0 }
        let count: Count
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { count.n += 1; return subviews[0].sizeThatFits(proposal) }
        func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { count.n += 1; subviews[0].place(at: b.origin, proposal: proposal) }
    }
    @MainActor @Observable fileprivate final class Door { var isOpen = false }
    private func window(_ v: some View, _ size: NSSize = .init(width: 600, height: 400)) -> NSWindow {
        let w = NSWindow(contentRect: .init(origin: .init(x: -20000, y: -20000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = NSHostingView(rootView: v); w.orderFrontRegardless(); return w
    }
    private func line(_ c: ChartCursor, _ id: String, caption: String = "Week", isQuiet: Bool = false) -> LimitLine {
        .init(id: id, title: "43% left over", caption: caption, colour: .orange, points: (0...10).map { .init(x: Double($0) / 14, y: Double($0) / 20) }, forecast: .init(x: 1, y: 0.7), value: "50%", start: "Mon", reset: "Mon", spoken: "", isQuiet: isQuiet,
              percent: { "\(Int($0 * 100))% of a very long name for a share" }, time: { "a time that is told in many more words than the caption has, \($0)" }, cursor: c)
    }
    @Test func thePointerOnALimitLaysNothingOutAnew() async throws {
        for (caption, isQuiet) in [("Week", false), ("Week", true), ("", true)] {
            let c = ChartCursor(), count = Tells.Count(), w = window(Tells(count: count) { line(c, "calm.\(caption).\(isQuiet)", caption: caption, isQuiet: isQuiet) }); defer { w.close() }
            try await Task.sleep(for: .milliseconds(1500)); #expect(count.n > 0); count.n = 0
            for x in [0.1, 0.3, 0.5, 0.2] { c.preview = x; try await Task.sleep(for: .milliseconds(60)) }; c.preview = nil; try await Task.sleep(for: .milliseconds(200))
            #expect(count.n == 0, "\(caption) \(isQuiet)")
        }
    }
    @Test func whatIsBuiltAheadHasNoHeightAndWaitsWithItsClock() async throws {
        struct Place: View { let door: Door, ahead: Ahead, line: LimitLine; var body: some View { VStack(spacing: 0) { Unfolds(isOpen: door.isOpen, ahead: ahead) { line }; Color.clear.frame(height: 1) }.frame(width: 400).fixedSize() } }
        let door = Door(), ahead = Ahead(), id = "ahead.\(UUID().uuidString)", w = window(Place(door: door, ahead: ahead, line: line(ChartCursor(), id))); defer { w.close() }
        let host = try #require(w.contentView); try await Task.sleep(for: .milliseconds(200)); #expect(host.fittingSize.height == 1)
        ahead.set(true); try await Task.sleep(for: .milliseconds(300)); #expect(host.fittingSize.height == 1 && !ChartOpening.was(id))
        door.isOpen = true; try await Task.sleep(for: .milliseconds(300)); #expect(host.fittingSize.height > 100 && ChartOpening.was(id))
        // The pointer has gone long ago: what is open stays.
        ahead.set(false); try await Task.sleep(for: .milliseconds(100)); #expect(host.fittingSize.height > 100)
        door.isOpen = false; try await Task.sleep(for: .milliseconds(100)); #expect(host.fittingSize.height == 1)
    }
    @Test func onlyAPointerThatRestsHasTheCardMade() async throws {
        let p = PanelPreview.byAccount.store; p.settle(); let two = p.accounts.all.prefix(2).map { PanelStop.account($0.id) }; try #require(two.count == 2); let a = p.ahead(two[0]), b = p.ahead(two[1])
        p.rests(on: two[0]); p.leaves(two[0]); try await Task.sleep(for: .milliseconds(200)); #expect(!a.isOn)
        p.rests(on: two[0]); try await Task.sleep(for: .milliseconds(400)); #expect(a.isOn); p.rests(on: two[1]); #expect(!a.isOn)      // never two
        try await Task.sleep(for: .milliseconds(400)); #expect(b.isOn); p.leaves(two[0]); #expect(b.isOn); p.leaves(two[1]); #expect(!b.isOn)
        let s = PanelPreview.byAccount.store, first = try #require(s.accounts.all.first); s.settle()
        for _ in 0..<12 where s.cursor != .account(first.id) { s.press(.down) }; try #require(s.cursor == .account(first.id)); try await Task.sleep(for: .milliseconds(400)); #expect(s.ahead(.account(first.id)).isOn)
        s.didClose(); #expect(!s.ahead(.account(first.id)).isOn)
    }
    /// The pointer has taken over from the keys: the row they stood on lets go of its card, and one the pointer is on does not.
    @Test func whatTheKeysStoodOnIsLetGoWhenThePointerMoves() async throws {
        let s = PanelPreview.byAccount.store; s.settle(); defer { s.didClose() }
        for _ in 0..<12 { if case .account? = s.cursor { break }; s.press(.down) }; let c = try #require(s.cursor), a = s.ahead(c)
        for _ in 0..<100 where !a.isOn { try await Task.sleep(for: .milliseconds(20)) }; #expect(a.isOn)
        s.pointerMoved(); #expect(s.cursor == nil && !a.isOn)
    }
    private final class Asked: @unchecked Sendable { private let l = NSLock(); private var r: [String] = []; func add(_ v: String) { l.withLock { r.append(v) } }; var all: [String] { l.withLock { r } } }
    /// A card nobody has opened costs the helper nothing. Its history is read when it is opened, as ever, and the end of the panel lets go of it.
    @Test func aCardMadeAheadAsksTheHelperNothing() async throws {
        let asked = Asked(), path = NSTemporaryDirectory() + "calm\(UUID().uuidString.prefix(6)).s", fleet = PanelPreview.byAccount.store.model.fleet
        let server = try TinyHelper(path) { q in asked.add(q.verb); return q.verb == "snapshot" ? Answer(req: q.id, data: Wire.value(fleet)) : Answer(req: q.id) }; defer { server.stop() }
        let m = AppModel(socket: path); m.fleet = fleet; m.connection = .live; let s = PanelStore(model: m); s.willOpen()
        try await Task.sleep(for: .milliseconds(400)); m.panel = CataloguePanel(sections: [.needs, .usage, .graph], group: .account, chart: .init(.off)); s.update(animated: false)
        let w = window(PanelRoot(store: s), .init(width: s.width, height: 900)), host = try #require(w.contentView); defer { w.close() }
        func quiet() async throws { var n = -1; for _ in 0..<40 where n != asked.all.count { n = asked.all.count; try await Task.sleep(for: .milliseconds(400)) } }
        try await quiet(); let rows = s.accounts.all.filter { s.picture.layout.showsGraphs && $0.graph?.allowance != nil }.map(\.id), before = asked.all, high = host.fittingSize.height; try #require(!rows.isEmpty)
        s.rests(on: .account(rows[0])); try await Task.sleep(for: .milliseconds(400)); #expect(s.ahead(.account(rows[0])).isOn); host.layoutSubtreeIfNeeded(); try await quiet()
        #expect(asked.all == before && host.fittingSize.height == high && s.openAccount == nil)
        s.show(account: rows[0]); for _ in 0..<100 where asked.all == before { try await Task.sleep(for: .milliseconds(30)) }; #expect(asked.all.count > before.count)
        s.didClose(); #expect(rows.allSatisfy { !s.ahead(.account($0)).isOn })
    }
}
