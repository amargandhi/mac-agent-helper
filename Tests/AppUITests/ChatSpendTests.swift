import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AppUI
import HelperCore

/// What a chat used with its helpers, and the picture of who started whom.
@Suite @MainActor struct ChatSpendTests {
    private static let now = Date(timeIntervalSince1970: 1_798_344_000)
    private var now: Date { Self.now }
    private func fact(_ tokens: Int? = 1000, usd: Double? = 0.5, partial: Bool? = nil) -> RunFact {
        var f = RunFact(mac: "pro", run: "a", provider: .claude, models: [.init(id: "claude-opus-5-5", requests: 1, tokens: tokens ?? 0)], stop: .open); f.tokens = tokens.map { RunTokens(input: $0) }; f.usd = usd; f.usdPartial = partial
        f.started = now - 3600; f.lastRequest = now - 60; return f
    }
    private func node(_ run: String, _ parent: String?, _ tokens: Int?, usd: Double? = 0.001, loose: Bool = false, whole: RunBranch.Sum? = nil, stop: RunStop = .finished) -> RunBranch.Node {
        var n = RunBranch.Node(mac: "pro", run: run, provider: .claude, parent: parent.map { "pro/" + $0 }, model: "claude-sonnet-5", models: 1, stop: stop, own: sum(tokens, usd)); n.isLoose = loose ? true : nil; n.whole = whole; n.started = now - 1800; n.last = now - 600; return n
    }
    private func sum(_ tokens: Int?, _ usd: Double?, runs: Int = 1) -> RunBranch.Sum { .init(runs: runs, tokens: tokens ?? 0, cost: usd == nil ? UsageCost(unpriced: max(1, tokens ?? 0)) : UsageCost(usd: usd!, priced: max(1, tokens ?? 0)), notCounted: tokens == nil ? 1 : 0) }
    private func spend(_ nodes: [RunBranch.Node], _ total: RunBranch.Sum, called: [String: String] = [:], left: Int? = nil) -> ChatSpend {
        ChatSpend(fact(), RunBranch(nodes: nodes, total: total, left: left), title: "Main", called: { called[$0.run] }, names: .init(me: "pro"), now: now)
    }
    /// a starts b and c; b starts d, d starts e; f has no known starter.
    private var tree: ChatSpend {
        let nodes = [node("a", nil, 1000), node("b", "a", 200, whole: sum(1000, 0.004, runs: 3)), node("d", "b", 300, whole: sum(800, 0.003, runs: 2)), node("e", "d", 500), node("c", "a", 50), node("f", nil, 70, loose: true)]
        return spend(nodes, sum(2120, 0.02, runs: 6), called: ["b": "Bake", "c": "Clean", "d": "Dig", "e": "Eat", "f": "Fish"])
    }

    @Test func aChatByItselfHasOnePair() {
        let s = ChatSpend(fact(), nil, title: "Main", called: { _ in nil }, names: .init(), now: now); #expect(s.lines.count == 1 && s.subs == 0 && s.total.count == 1000 && s.total.price == PanelWords.costWords(UsageCost(usd: 0.5, priced: 1000)) && !s.total.cost.isFloor)
        let one = spend([node("a", nil, 1000)], sum(1000, 0.5)); #expect(one.subs == 0 && one.missing == 0 && one.lines[0].title == "Main" && one.lines[0].whole == nil)
    }
    @Test func whatIsNotKnownIsNeverNought() {
        func alone(_ f: RunFact) -> ChatSpend { ChatSpend(f, nil, title: "", called: { _ in nil }, names: .init(), now: now) }
        let none = alone(fact(nil, usd: nil)); #expect(none.total.tokens == ChatWords.dash && none.total.price == ChatWords.dash && none.total.cost.usd == nil)
        let bare = alone(fact(1000, usd: nil)); #expect(bare.total.tokens == Figures.tokens(1000) && bare.total.price == ChatWords.dash && PanelWords.cost(bare.total.cost) == say("Panel.cost.unknown", PanelWords.money(bare.total.cost)))
        let part = alone(fact(1000, usd: 0.5, partial: true)); #expect(part.total.cost.isFloor && part.total.price.contains(PanelWords.money(part.total.cost)) && part.total.price != PanelWords.money(part.total.cost))
        var missing = sum(1000, 0.5, runs: 2); missing.notCounted = 1; missing.cost.incomplete = true
        let s = spend([node("a", nil, 1000), node("b", "a", nil, usd: nil)], missing); #expect(s.subs == 1 && s.missing == 1 && s.lines[1].own.tokens == ChatWords.dash && s.total.cost.isFloor)
    }
    @Test func theListAddsUpAndHasTheLargestFirst() {
        let s = tree; #expect(s.ranked.map(\.title) == ["Main", "Eat", "Dig", "Bake", "Fish", "Clean"] && s.subs == 5 && s.mainTitle == say("Chats.spend.main")); #expect(s.ranked.reduce(0) { $0 + $1.own.count! } == s.total.count)
        #expect(Set(s.lines.map(\.id)).count == 6 && s.lines[2].whole?.count == 800 && s.lines[2].own.count == 300)
    }
    /// The figure holds the sub-agents, and the row of the list and the files do not. Both say whose they are.
    @Test func whatIsOfTheChatAloneSaysSo() {
        // What is this chat's alone never stands right under figures that hold its sub-agents too.
        let after = tree.own("58"); #expect(after.figures == nil && after.last == PanelWords.join([say("Chats.story.own"), "58"]))
        let alone = spend([node("a", nil, 1000)], sum(1000, 0.5)).own("58"); #expect(alone.figures == "58" && alone.last == nil); #expect(tree.own("").last == nil && tree.own(nil).last == nil)
        let l = ChatLine(fact(), title: "Main", names: .init(), now: now), none = ChatLine(fact(nil, usd: nil), title: "Main", names: .init(), now: now)
        #expect(TokensCell(line: l, subs: 4).own == PanelWords.join([say("Watch.own"), Figures.tokens(1000)]) && TokensCell(line: l, subs: 0).own == nil && TokensCell(line: none, subs: 4).own == nil)
    }
    @Test func theFlowFollowsTheRecordedLinksAlone() {
        let p = FlowPlan(tree, .init(), isWide: false); #expect(p.spots.map(\.id) == ["pro/a", "pro/b", "pro/d", "pro/e", "pro/c", "loose", "pro/f"] && p.spots.map(\.depth) == [0, 1, 2, 3, 1, 0, 1] && p.spots.map(\.y) == [0, 1, 2, 3, 4, 5, 6] && p.rows == 7 && p.depth == 3)
        #expect(p["pro/f"]?.parent == FlowPlan.loose && p["pro/b"]?.kids == 1 && p.way(to: "pro/d") == ["pro/d", "pro/b", "pro/a"])
        let w = FlowPlan(tree, .init(), isWide: true); #expect(w.rows == 3 && w["pro/a"]?.y == 0.5 && w["pro/b"]?.y == 0 && w["pro/c"]?.y == 1 && w["pro/f"]?.y == 2)
        // Two in one column never share a place.
        for d in 0...w.depth { let y = w.spots.filter { $0.depth == d }.map(\.y); #expect(Set(y).count == y.count) }
        #expect(FlowPlan(spend([node("a", nil, 1000)], sum(1000, 0.5)), .init(), isWide: true).spots.count == 1)
    }
    @Test func whatIsPutAwayIsGoneWithAllBehindIt() {
        let p = FlowPlan(tree, .init(closed: ["pro/b", "loose"]), isWide: false); #expect(p.spots.map(\.id) == ["pro/a", "pro/b", "pro/c", "loose"] && p["pro/b"]!.isClosed && p["pro/b"]!.kids == 1)
        #expect(FlowPlan(tree, .init(closed: ["pro/a", "loose"]), isWide: true).spots.count == 2)
    }
    @Test func theArrowsWalkThroughIt() {
        let p = FlowPlan(tree, .init(), isWide: false), w = FlowPlan(tree, .init(), isWide: true), shut = FlowPlan(tree, .init(closed: ["pro/b"]), isWide: false)
        #expect(p.step(.down, from: "pro/a", isWide: false) == .pick("pro/b") && p.step(.up, from: "pro/a", isWide: false) == .stay && p.step(.down, from: "pro/f", isWide: false) == .stay)
        #expect(p.step(.left, from: "pro/b", isWide: false) == .close("pro/b") && shut.step(.left, from: "pro/b", isWide: false) == .pick("pro/a") && shut.step(.right, from: "pro/b", isWide: false) == .open("pro/b") && p.step(.right, from: "pro/e", isWide: false) == .stay)
        #expect(w.step(.right, from: "pro/a", isWide: true) == .pick("pro/b") && w.step(.down, from: "pro/b", isWide: true) == .pick("pro/c") && w.step(.left, from: "pro/c", isWide: true) == .pick("pro/a"))
        #expect(p.step(.down, from: "pro/gone", isWide: false) == .pick("pro/a"))
    }
    /// Side by side the left arrow goes back along the branch, so another key puts any of them away and shows it again.
    @Test func oneKeyPutsAnyBranchAwayAndShowsItAgain() {
        for wide in [false, true] { let p = FlowPlan(tree, .init(), isWide: wide), shut = FlowPlan(tree, .init(closed: ["pro/d"]), isWide: wide)
            #expect(p.step(.turn, from: "pro/d", isWide: wide) == .close("pro/d") && shut.step(.turn, from: "pro/d", isWide: wide) == .open("pro/d") && p.step(.turn, from: "pro/a", isWide: wide) == .close("pro/a") && p.step(.turn, from: "pro/e", isWide: wide) == .stay) }
    }
    @Test func whatAKeyChoseIsBroughtIntoSight() {
        func way(_ a: ClosedRange<CGFloat>, _ b: ClosedRange<CGFloat> = 100...500) -> CGFloat { ChatFlowView.way(to: a, in: b) }
        #expect(way(200...270) == 0 && way(120...480) == 0 && way(480...550) == 70 && way(900...970) == 490 && way(90...160) == -30 && way(0...70) == -120)
        #expect(way(100...480) == -10 && way(300...690) == 195, "little room: as much air on both sides"); #expect(way(50...700) == -50 && way(100...700) == 0, "larger than the place: its beginning, and it stays there")
        // Wherever it was, it is whole afterwards.
        for x in stride(from: CGFloat(0), through: 2000, by: 37) { let d = way(x...(x + 190)); #expect(100 + d <= x && x + 190 <= 500 + d) }
    }
    @Test func aWideOneShowsTheMostUsedAndSaysHowManyMore() {
        var nodes = [node("a", nil, 1000)]; for i in 0..<230 { nodes.append(node("k\(i)", "a", i == 200 ? 9000 : i)) }
        let s = spend(nodes, sum(40_000, 1, runs: 231)), p = FlowPlan(s, .init(), isWide: true); #expect(p.spots.count == 1 + FlowPlan.most + 1 && p.spots.last?.kind == .more(222) && p["pro/k200"] != nil && p["pro/k0"] == nil)
        #expect(p.spots.dropFirst().dropLast().map(\.id) == ["k200", "k223", "k224", "k225", "k226", "k227", "k228", "k229"].map { "pro/" + $0 }, "in the order they were started")
        #expect(FlowPlan(s, .init(more: ["pro/a": 24]), isWide: true).spots.count == 34 && FlowPlan(s, .init(more: ["pro/a": 999]), isWide: true).spots.count == 231)
    }
    @Test func aThousandDeepIsNotDeepForIt() {
        var nodes = [node("n0", nil, 1)]; for i in 1..<1000 { nodes.append(node("n\(i)", "n\(i - 1)", 1)) }; var f = fact(1); f.run = "n0"
        let s = ChatSpend(f, RunBranch(nodes: nodes, total: sum(1000, 1, runs: 1000)), title: "", called: { _ in nil }, names: .init(), now: now), t = ContinuousClock().measure { _ = FlowPlan(s, .init(), isWide: true) }
        #expect(FlowPlan(s, .init(), isWide: false).depth == 999); print("FLOW plan of 1,000: \(t)"); #expect(t < .milliseconds(200))
    }

    /// Every column can be seen whole as long as the narrowest cards and gaps fit. The facts of the chosen one go below before a column is cut.
    @Test func aColumnIsCutOnlyWhereNothingNarrowerFits() {
        for depth in 0...9 { for w in stride(from: 620.0, through: 2400, by: 10) {
            let c = ChatFlowView.columns(depth, w), all = CGFloat(depth + 1) * c.card + CGFloat(depth) * c.gap, beside = ChatFlowView.isBeside(depth, w)
            #expect((190...280).contains(c.card) && (28...44).contains(c.gap) && (all <= (beside ? w - 324 : w) || (!beside && c.card == 190 && c.gap == 28)), "\(depth) deep, \(w) wide")
        } }
        #expect(ChatFlowView.isBeside(2, 1100) && !ChatFlowView.isBeside(5, 1300) && ChatFlowView.columns(5, 1300).card * 6 + ChatFlowView.columns(5, 1300).gap * 5 <= 1300)
    }

    /// The main chat with the tree above, in a store of its own.
    private func opened() -> (DashStore, ChatStore) {
        let s = DashStore(model: AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), series: [:]), part: .chats, defaults: nil), c = s.chats; s.clock = { Self.now }
        let nodes = [node("a", nil, 1000), node("b", "a", 200, whole: sum(1000, 0.004, runs: 3)), node("d", "b", 300, whole: sum(800, 0.003, runs: 2)), node("e", "d", 500), node("c", "a", 50)]; var f = fact(); f.subagents = 4
        c.reads.keep(RunFactPage(runs: [f], next: nil, total: 1, coverage: ChatPreview.coverage(now)), for: c.query, now: now); c.reads.keep(extra: RunFactPage(runs: nodes.dropFirst().map { $0.fact(under: f) }, next: nil, total: 4, coverage: ChatPreview.coverage(now)))
        c.reads.keep(branch: RunBranch(nodes: nodes, total: sum(2050, 0.02, runs: 5)), of: f.id, now: now); s.draw(); c.choose([f.id]); return (s, c)
    }
    @Test func theWayBackLeadsToWhereOneWasAndNotOnlyToTheStarter() throws {
        let (s, c) = opened(); #expect(c.detail?.id == "pro/a" && c.spend?.subs == 4 && c.cameFrom == nil); c.widen(true); c.flows["pro/a"] = .init(picked: "pro/e", closed: ["pro/c"]); c.seat.at["pro/a"] = 340
        // Deep in the flow, and back in one step.
        c.visit("pro/e"); #expect(c.detail?.id == "pro/e" && c.detail?.starter == "pro/d" && c.cameFrom == "pro/a" && !c.isWide)
        c.goBack(); #expect(c.detail?.id == "pro/a" && c.isWide && c.flows["pro/a"] == .init(picked: "pro/e", closed: ["pro/c"]) && c.seat.at["pro/a"] == 340 && c.cameFrom == nil)
        // Up to the one that started it, and from there still back to the main chat.
        c.visit("pro/e"); c.choose(parentOf: try #require(c.detail)); #expect(c.detail?.id == "pro/d" && c.cameFrom == "pro/a"); c.leave(isPage: true); #expect(c.detail?.id == "pro/a" && c.isWide)
        // Down in two steps and back in two, and climbing to where one was ends the way.
        c.visit("pro/b"); c.visit("pro/e"); #expect(c.cameFrom == "pro/b"); c.goBack(); #expect(c.detail?.id == "pro/b" && c.cameFrom == "pro/a"); c.choose(parentOf: try #require(c.detail)); #expect(c.detail?.id == "pro/a" && c.cameFrom == nil)
        // Something else was chosen in between.
        c.visit("pro/e"); c.choose(["pro/c"]); #expect(c.cameFrom == nil); c.choose(["pro/e"]); #expect(c.cameFrom == nil); c.visit("pro/d"); s.go { $0.runs = ["pro/a"] }; c.choose(["pro/a"]); #expect(c.cameFrom == nil)
        c.widen(true); c.leave(isPage: true); #expect(!c.isWide && c.detail?.id == "pro/a"); c.leave(isPage: true); #expect(c.detail == nil)
    }

    // MARK: In a window
    private final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true }; override var isKeyWindow: Bool { true } }
    /// The flow as it stands in the page of a chat, which scrolls when a key asks for it.
    private struct Page: View {
        let c: ChatStore, spend: ChatSpend
        @State private var place = ScrollPosition(edge: .top)
        var body: some View {
            ScrollView { ChatFlowView(spend: spend, state: Binding { c.flows[spend.id] ?? .init() } set: { c.flows[spend.id] = $0 }, move: { c.seat.move(spend.id, by: $0) }) { _ in } }.scrollPosition($place)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { c.seat.at[spend.id] = $1 }.onChange(of: c.seat.wish) { if let w = $1 { place.scrollTo(y: w.y) } }
        }
    }
    private func shown(_ nodes: [RunBranch.Node], _ size: CGSize) async throws -> (ChatStore, NSWindow) {
        let c = opened().1, w = KeyWindow(contentRect: .init(origin: .init(x: -9000, y: -9000), size: size), styleMask: [.titled], backing: .buffered, defer: false); w.isReleasedWhenClosed = false
        let h = NSHostingView(rootView: Page(c: c, spend: spend(nodes, sum(5000, 1, runs: nodes.count))).frame(width: size.width, height: size.height)); h.sizingOptions = []; h.safeAreaRegions = []; w.contentView = h; w.setContentSize(size); w.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300)); h.layoutSubtreeIfNeeded()
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { w.sendEvent(try #require(NSEvent.mouseEvent(with: t, location: .init(x: 90, y: size.height - 20), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))) }
        try await Task.sleep(for: .milliseconds(200)); return (c, w)
    }
    private func press(_ w: NSWindow, _ code: UInt16, _ t: String) async throws {
        for k in [NSEvent.EventType.keyDown, .keyUp] { w.sendEvent(try #require(NSEvent.keyEvent(with: k, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: t, charactersIgnoringModifiers: t, isARepeat: false, keyCode: code))) }
        try await Task.sleep(for: .milliseconds(450))
    }
    private func scrollers(_ v: NSView) -> [NSScrollView] { ([v as? NSScrollView].compactMap { $0 }) + v.subviews.flatMap(scrollers) }

    /// Nine columns in a place for three: the arrow goes to the last one, and it can be seen. Space puts a branch away in the middle.
    @Test func theKeysBringAFarColumnIntoSight() async throws {
        var nodes = [node("a", nil, 1000)]; for i in 1..<9 { nodes.append(node("n\(i)", i == 1 ? "a" : "n\(i - 1)", 500)) }
        let (c, w) = try await shown(nodes, .init(width: 700, height: 400)); defer { w.close() }
        try #require(c.flows["pro/a"]?.picked == "pro/a", "a click chose the first card"); let s = try #require(scrollers(w.contentView!).first { ($0.documentView?.frame.width ?? 0) > $0.frame.width + 100 })
        for i in 1..<9 { try await press(w, 124, "\u{F703}"); #expect(c.flows["pro/a"]?.picked == "pro/n\(i)"); let x = CGFloat(i) * 218 + 3, r = s.contentView.bounds; #expect(r.minX <= x && x + 190 <= r.maxX + 1, "column \(i) at \(x), seen \(r)") }
        for i in (0..<9).reversed() where i < 8 { try await press(w, 123, "\u{F702}"); let x = CGFloat(i) * 218 + 3, r = s.contentView.bounds; #expect(r.minX <= x && x + 190 <= r.maxX + 1, "back to column \(i) at \(x), seen \(r)") }
        try await press(w, 124, "\u{F703}"); try await press(w, 49, " "); #expect(c.flows["pro/a"]?.closed == ["pro/n1"] && c.flows["pro/a"]?.picked == "pro/n1"); try await press(w, 49, " "); #expect(c.flows["pro/a"]?.closed == [])
    }
    @Test func theKeysBringAFarRowIntoSight() async throws {
        var nodes = [node("a", nil, 1000)]; for i in 1..<9 { nodes.append(node("n\(i)", i == 1 ? "a" : "n\(i - 1)", 500)) }
        let (c, w) = try await shown(nodes, .init(width: 380, height: 200)); defer { w.close() }
        try #require(c.flows["pro/a"]?.picked == "pro/a"); let s = try #require(scrollers(w.contentView!).first { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 100 })
        for i in 1..<9 { try await press(w, 125, "\u{F701}"); #expect(c.flows["pro/a"]?.picked == "pro/n\(i)"); let y = CGFloat(i) * 42, r = s.contentView.bounds; #expect(r.minY <= y && y + 42 <= r.maxY + 1, "row \(i) at \(y), seen \(r)") }
        for i in (0..<8).reversed() { try await press(w, 126, "\u{F700}"); let y = CGFloat(i) * 42, r = s.contentView.bounds; #expect(r.minY <= y && y + 42 <= r.maxY + 1, "back to row \(i) at \(y), seen \(r)") }
    }

    // MARK: Asking
    private func reads() -> ChatReads { ChatReads(model: AppModel(socket: NSTemporaryDirectory() + "none-\(getpid()).s")) }
    @Test func itIsAskedForAgainOnlyWhileSomethingGoesOn() async {
        let r = reads(); var f = fact(); f.stop = .finished; #expect(r.wantsBranch(of: f, now: now)); _ = await r.loadBranch(of: f, now: now); #expect(!r.wantsBranch(of: f, now: now + 5), "nobody answered, and it is not asked for at every reading")
        #expect(r.wantsBranch(of: f, now: now + 25)); r.keep(branch: RunBranch(nodes: [node("a", nil, 1000), node("b", "a", 5)], total: sum(1005, 1, runs: 2)), of: f.id, now: now)
        #expect(!r.wantsBranch(of: f, now: now + 25) && !r.wantsBranch(of: f, now: now + 7200), "all of it has ended"); f.tokens = RunTokens(input: 2000); #expect(r.wantsBranch(of: f, now: now + 25) && !r.wantsBranch(of: f, now: now + 10))
        f = fact(); r.keep(branch: RunBranch(nodes: [node("a", nil, 1000), node("b", "a", 5, stop: .open)], total: sum(1005, 1, runs: 2)), of: f.id, now: now); #expect(!r.wantsBranch(of: f, now: now + 40) && r.wantsBranch(of: f, now: now + 61) && !r.wantsBranch(of: f, now: now + 7200))
        r.rest(); #expect(r.branches.isEmpty)
    }
    @Test func itsOwnUseAloneIsCalledSo() {
        var f = fact(); func alone(_ b: RunBranch? = nil) -> ChatSpend { ChatSpend(f, b, title: "", called: { _ in nil }, names: .init(), now: now) }
        #expect(!alone().isOwnOnly, "not known to have started any"); f.subagents = 0; #expect(!alone().isOwnOnly); f.subagents = 3; #expect(alone().isOwnOnly && alone().total.count == 1000)
        #expect(!alone(RunBranch(nodes: [node("a", nil, 1000), node("b", "a", 5)], total: sum(1005, 1, runs: 2))).isOwnOnly)
    }
    /// A new reading ends the task that asked. What it asked for still comes, and nobody asks a second time.
    @Test func theAnswerIsDrawnAlsoWhenTheTaskThatAskedIsGone() async throws {
        let now = Self.now, path = NSTemporaryDirectory() + "branch\(getpid()).s", seen = Seen(), go = DispatchSemaphore(value: 0); var f = fact(); f.subagents = 1
        var page = RunFactPage(runs: [f], next: nil, total: 1, coverage: ChatPreview.coverage(now)); page.branch = RunBranch(nodes: [node("a", nil, 1000), node("b", "a", 5)], total: sum(1005, 1, runs: 2)); let answer = page
        let server = try TinyHelper(path) { r in
            guard r.verb == "run-facts", r.args["branch"] == .bool(true) else { return Answer(req: r.id, outcome: .notDone, error: Failure(.failed, "Not now.")) }
            seen.add(r); _ = go.wait(timeout: .now() + 20); return Answer(req: r.id, data: Wire.value(answer))
        }
        defer { go.signal(); server.stop() }
        let s = DashStore(model: AppModel(socket: path), part: .chats, defaults: nil), c = s.chats; s.clock = { now }; c.reads.keep(RunFactPage(runs: [f], next: nil, total: 1, coverage: ChatPreview.coverage(now)), for: c.query, now: now); s.visible(true); c.choose([f.id])
        let first = Task { await c.readBranch() }; for _ in 0..<1000 where seen.count("run-facts") == 0 { try await Task.sleep(for: .milliseconds(10)) }; try #require(seen.count("run-facts") == 1)
        first.cancel(); await c.readBranch(); #expect(c.spend?.subs == 0 && c.spend?.isOwnOnly == true && seen.count("run-facts") == 1, "it is on its way")
        go.signal(); await first.value; #expect(c.spend?.subs == 1 && c.spend?.total.count == 1005 && c.spend?.isOwnOnly == false && c.detail?.id == f.id)
    }
    /// The page itself: what is chosen has its whole branch, one of its agents opens, and the way back leads to where one was.
    @Test func anAgentOpensAndTheWayBackKeepsThePlace() throws {
        let s = DashStore(model: AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), series: [:]), part: .chats, defaults: nil), c = s.chats; s.clock = { Self.now }
        let all = ChatPreview.facts(now, count: 40); ChatPreview.fill(c.reads, c.query, all, now); s.draw(); let id = try #require(all.first { $0.subagents == 4 && $0.mac == "pro" }?.id); c.choose([id])
        let a = try #require(c.spend); #expect(a.subs == 4 && a.lines.count == 5 && a.total.count! > a.lines[0].own.count! && c.detail?.subs.isEmpty == true)
        c.widen(true); c.flows[id] = .init(picked: a.lines[1].id, closed: [a.lines[1].id]); #expect(c.isWide && ChatsPage.Room(1180, hasSide: true, isWide: true).isPage)
        c.visit(a.lines[1].id); #expect(c.detail?.id == a.lines[1].id && !c.isWide && c.detail?.parent != nil); let back = try #require(c.detail); c.choose(parentOf: back)
        #expect(c.detail?.id == id && c.isWide && c.flows[id]?.picked == a.lines[1].id); c.widen(false); c.choose([]); #expect(c.spend == nil && !c.isWide)
    }
}
