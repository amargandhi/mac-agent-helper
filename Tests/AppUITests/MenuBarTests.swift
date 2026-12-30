import AppKit
import Testing
import HelperCore
@testable import AppUI

@Suite @MainActor struct MenuBarTests {
    /// Opacity of each pixel, drawn at `scale` pixels to the point.
    private func ink(_ i: NSImage, _ scale: Int) -> [Double] {
        let n = 18 * scale, r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        r.size = .init(width: 18, height: 18)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r); i.draw(in: .init(x: 0, y: 0, width: 18, height: 18)); NSGraphicsContext.restoreGraphicsState()
        return (0..<n * n).map { r.colorAt(x: $0 % n, y: $0 / n)!.alphaComponent }
    }
    @Test func everyPictureTakesTheMenuBarsColourInAnItemThatKeepsItsWidth() {
        let all: [MenuBarDrawing] = MenuMark.allCases.map { .mark($0) } + [.ring(nil, isPartial: true), .ring(97, isPartial: true)] + (0...10).map { .number($0) }
        for d in all { let i = MenuBarIcon.image(d); #expect(i.isTemplate && i.size.width > 0 && i.size.width <= MenuBarIcons.width && i.size.height <= 22, "\(d)"); #expect(MenuBarIcon.image(d) === i) }
        #expect(MenuBarIcons.width == 24)
        #expect(ink(MenuBarIcon.image(.ring(50, isPartial: true)), 2) != ink(MenuBarIcon.image(.ring(50, isPartial: false)), 2))
    }

    // MARK: What it says
    private let now = Date()
    private func mac(_ id: String, busy: Bool = false, waiting: Bool = false, state: Freshness = .live) -> MacSnapshot {
        var r = AgentRun(id: "1", pid: 7, tool: "codex", host: "SSH", project: nil, startedAt: now, cpuPercent: 1, busy: true); r.load = AgentLoad(waiting: waiting)
        return MacSnapshot(id: id, title: id, state: state, agents: busy || waiting ? [r] : [])
    }
    private func model(_ macs: [MacSnapshot], needs: [NeedItem] = []) -> AppModel { AppModel(previewFleet: FleetSnapshot(me: "pro", macs: macs, accounts: [], needs: needs, events: []), series: [:]) }

    @Test func allNinePairsWithAndWithoutSomethingToDo() {
        func side(_ id: String, _ w: MenuBarState.Work) -> MacSnapshot { mac(id, busy: w == .work, state: w == .unknown ? .lastKnown : .live) }
        let n = NeedItem(id: "n", mac: "air", text: "?", by: "claude", ref: nil, createdAt: now)   // from a Mac that answers
        for h in MenuBarState.Work.allCases { for e in MenuBarState.Work.allCases {
            let m = [side("pro", h), side("mini", e), mac("air")]
            let one: MenuMark = h == .work || e == .work ? .working : h == .unknown || e == .unknown ? .unknown : .idle      // one dot for all the Macs
            #expect(model(m).menuBar.drawing == .mark(one) && model(m).menuBar.here == h && model(m).menuBar.elsewhere == e); #expect(model(m, needs: [n]).menuBar.drawing == .mark(.attention))
            #expect(model(m, needs: [n]).menuBar.words == "\(AppName.current), \(say("Icon.lead.request"))")
        } }
        #expect(model([mac("pro")]).menuBar.drawing == .mark(.idle))               // no other Mac is no work elsewhere
        #expect(model([mac("pro"), mac("mini", busy: true), mac("air", state: .lastKnown)]).menuBar.elsewhere == .work)   // one at work is enough, though another is silent
        #expect(model([mac("pro", waiting: true)]).menuBar.drawing == .mark(.attention)) // waiting is not working
    }
    @Test func theFirstThingInTheOrderWins() {
        var m = mac("pro"); var said: [String] = []
        func add(_ needs: [NeedItem] = []) { said.append(model([m], needs: needs).menuBar.words.components(separatedBy: ", ")[1].components(separatedBy: " · ")[0]) }
        add()
        m.proxy = PanelReviewTests.proxy(.stopped); add()
        m.sync = SyncStatus(running: false, lastStarted: now, lastFinished: now, lastForced: nil, perPeer: [.init(id: "mini", reachable: true, route: nil, lastSynced: nil, filesMoved: 0, bytesMoved: 0, conflicts: 1, error: nil)], message: ""); add()
        m.agents = mac("pro", waiting: true).agents; add()
        let ask = [NeedItem(id: "n", mac: "pro", text: "?", by: "claude", ref: nil, createdAt: now)]; add(ask)
        m.drives = [DriveInfo(id: "d", name: "SSD", kind: .internal, mountPath: "/", totalBytes: 500_000_000_000, freeBytes: 2_000_000_000, keepFreeBytes: 15_000_000_000)]; add(ask)
        m.backup = BackupStatus(running: false, destination: nil, lastFinished: now, sources: [], health: .problem, message: ""); add(ask)
        var s = PreviewData.storage(home: "/Users/me"); s.stores[0].phase = .needsAttention; m.storage = s; add(ask)
        m.proxy = ProxyStatus(state: .failed, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: false, covers: [], message: ""); add(ask)
        #expect(said == [say("Icon.activity.idle"), say("Icon.lead.vpn"), say("Icon.lead.sync"), say("Icon.lead.waiting"), say("Icon.lead.request"), say("Icon.lead.space"), say("Icon.lead.backup"), say("Icon.lead.storage"), say("Icon.lead.vpn")])
        let away = { var x = m; x.state = .lastKnown; return x }(); #expect(model([away]).menuBar.action == nil)            // an old reading asks for nothing
        #expect(PanelFacts(model([m]).fleet!, now: now).alert?.issue == .vpn)                                            // the panel says the same first thing
    }
    @Test func silenceIsNeverShownAsRest() {
        let m = model([mac("pro", busy: true)])
        #expect(m.menuBar(now: now.addingTimeInterval(74)).here == .work)
        #expect(m.menuBar(now: Date().addingTimeInterval(80)).drawing == .mark(.unknown) && m.menuBar(now: Date().addingTimeInterval(80)).words.hasSuffix("checking Macs"))
        m.connection = .down("x"); #expect(m.menuBar.drawing == .mark(.attention) && m.menuBar.words.hasSuffix(say("Icon.silent")))
        m.isUnreadable = true; #expect(m.menuBar.drawing == .mark(.attention) && m.menuBar.words.hasSuffix("helper reply unreadable"))
        m.connection = .connecting; m.fleet = nil; #expect(m.menuBar.words.hasSuffix("checking Macs"))
    }
    @Test func theOtherIconsStillPutAnActionFirst() {
        let busy = model([mac("pro", busy: true), mac("mini", busy: true)]); busy.panel.icon = .number; #expect(busy.menuBar.drawing == .number(2))
        let part = model([mac("pro", busy: true), mac("mini", state: .lastKnown)]); part.panel.icon = .number; #expect(part.menuBar.drawing == .mark(.working))   // the total is not known
        busy.panel.icon = .usage; #expect(busy.menuBar.drawing == .ring(nil, isPartial: true) && busy.menuBar.words.hasSuffix("usage unknown"))
        busy.panel.icon = .alerts; #expect(busy.menuBar.drawing == .mark(.idle))
        let asks = model([mac("pro", waiting: true)]); for i in CataloguePanel.Icon.allCases { asks.panel.icon = i; #expect(asks.menuBar.drawing == .mark(.attention)) }
    }
}
