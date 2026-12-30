import SwiftUI
import HelperCore

/// Made-up Macs and agents for the pictures and the tests of Watch. Never used by the running app.
@MainActor enum WatchPreview: String, CaseIterable {
    case live = "watch", rest = "watch-rest", picked = "watch-picked", back = "watch-back", stopped = "watch-stopped", one = "watch-one", many = "watch-many", nine = "watch-nine", away = "watch-away", few = "watch-few", first = "watch-first", end = "watch-end"

    /// All of them, and the entrance at some of its moments.
    static var windows: [(name: String, view: AnyView)] {
        allCases.map { ($0.rawValue, $0.view()) } + [0, 150, 300, 800, 1300, 1900, 2400, 2700, 3000, 3400, 3800, 4000, 4300].map { t in ("watch-entrance-" + String(format: "%04d", t), live.view(entrance: Double(t))) }
            + [("watch-choose", AnyView(live.view().overlay(alignment: .topTrailing) { WatchChooser(board: chosen).background(Look.ground, in: .rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.15)) }.padding(.top, 110).padding(.trailing, 60) }))]
    }
    /// A board for the picture of the choices, with one Mac off.
    private static var chosen: WatchBoard { let b = WatchBoard(feed: nil, defaults: nil); b.know(macs(.live)); b.layout.turn("air", of: b.known.map(\.id)); b.layout.turn(.network); return b }

    /// Rendering can take longer than a reading stays current. Use the picture's time throughout.
    static func picture(at now: Date) -> DashStore {
        let store = DashPreview.overviewLive.store(at: now)
        store.model.watchBoard = WatchBoard(feed: nil, defaults: nil, now: { now.timeIntervalSince1970 })
        return store
    }

    func view(entrance t: Double? = nil) -> AnyView {
        let now = Date(), s = Self.picture(at: now), b = s.model.watchBoard
        Self.burn(s.model, now)
        if let f = DashFacts(s.model, now: now) { b.know(accounts: f.panel.accounts, isLeft: false) }; b.know(burns: WatchLimits.burns(s.model.fleet, now: now))
        fill(b, now.timeIntervalSince1970, entering: t != nil); s.go(.watch)
        return AnyView(DashboardRoot(store: s).overlay { if let t { WatchHeld(store: s, reel: WatchReel(t)) } }.environment(\.isStillPicture, true).environment(\.watchEnd, self == .end))
    }
    /// Readings before the last one, as a Mac in heavy use has them: one limit that would be full before its reset, and one that lasts.
    static func burn(_ m: AppModel, _ now: Date) {
        guard var f = m.fleet else { return }
        for i in f.accounts.indices {
            guard let rise = ["claude/a": 9.0, "claude/b": 3][f.accounts[i].id], let w = f.accounts[i].limits.value?.first(where: { $0.id == "5h" }), let used = w.usedPercent, let read = f.accounts[i].limits.at else { continue }
            let points = (1...4).reversed().map { SeriesPoint(at: read.addingTimeInterval(Double($0) * -240), value: used - (rise * Double($0) / 4).rounded()) }
            if let k = f.accounts[i].paces?.firstIndex(where: { $0.windowID == w.id }) { f.accounts[i].paces?[k].burn = LimitBurn.work(w, readAt: read, points: points, now: now) }
        }
        m.fleet = f
    }
    func fill(_ b: WatchBoard, _ now: Double, entering: Bool = false) {
        let macs = Self.macs(self), all = macs.enumerated().map { i, m in (mac: m, window: m.away == nil && self != .first ? Self.window(m, i, now, self) : nil) }
        if self == .rest { return b.know(macs) }
        if self == .few { b.layout.readings = [.cpu, .memory, .temperature]; b.layout.minutes = 10 }
        b.show(all, stopped: self == .stopped, entering: entering)
        switch self {
        case .picked, .many, .end: b.pick(b.rows.first { $0.agent.children ?? 0 > 0 }?.id)
        case .back: b.look(at: 0.62)
        default: break
        }
    }

    static func macs(_ p: Self) -> [WatchMac] {
        let three = [WatchMac(id: "pro", title: "MacBook Pro", code: "Mac16,5", symbol: "laptopcomputer", isMe: true), WatchMac(id: "mini", title: "Mac mini", code: "Mac16,10", symbol: "macmini"), WatchMac(id: "air", title: "MacBook Air", code: "Mac16,12", symbol: "laptopcomputer")]
        switch p {
        case .one: return [three[0]]
        case .away: return [three[0], three[1], WatchMac(id: "studio", title: "Studio in the back room upstairs", code: "Mac15,14", symbol: "macstudio"), WatchMac(id: "air", title: "MacBook Air", code: "Mac16,12", symbol: "laptopcomputer", away: "Asleep · 21:40")]
        case .nine: return three + (4...9).map { WatchMac(id: "m\($0)", title: "Build machine \($0)", code: $0 % 2 == 0 ? "Mac16,10" : "Mac15,14", symbol: "macmini") }
        default: return three
        }
    }

    /// The same numbers each time.
    private static func noise(_ i: Int) -> Double { let x = sin(Double(i) * 127.1 + 311.7) * 43758.5453; return x - x.rounded(.down) }
    static func window(_ m: WatchMac, _ i: Int, _ now: Double, _ p: Self) -> LiveWindow {
        var w = LiveWindow(mac: m.id); w.every = 2
        let base: (cpu: Double, gpu: Double, memory: Double) = [(41, 26, 71), (63, 48, 58), (17, 9, 46)][i % 3], isStale = p == .away && i == 1, isOld = p == .away && i == 2, end = isStale ? now - 95 : now
        for age in stride(from: 600, through: 0, by: -w.every) {
            // The Mac mini did not answer for a while, and the Air was looked at late.
            if i % 3 == 1, (128...171).contains(age) { continue }
            if i % 3 == 2, age > 520 { continue }
            let t = Double(600 - age) + Double(i) * 83, busy = (sin(t / 47) + sin(t / 113)) * 0.5
            var x = LivePoint(at: Date(timeIntervalSince1970: end - Double(age)), cpu: base.cpu + 17 * busy + 7 * noise(Int(t)) + 5 * sin(t / 9), memory: base.memory + 4 * sin(t / 160), gpu: base.gpu + 15 * sin(t / 61) + 6 * noise(Int(t) + 900), working: 3 - i % 3)
            x.step = w.every; x.down = Int(180_000 + 2_400_000 * noise(Int(t / 12)) * max(0, busy)); x.up = Int(22_000 + 90_000 * noise(Int(t / 9) + 40))
            if age % 6 == 0, i % 3 != 2 { x.cpuC = 51 + 11 * busy + Double(i) * 4 }
            w.add(x)
        }
        w.stale = isStale; guard !isOld else { w.noWatch = true; return w }
        var part = WatchPart(mark: "a.1", at: end), burn = WatchBurn(at: end), agents = agents(i, end, p), n = 0
        for age in stride(from: 600, to: 0, by: -10) {
            let at = ((end - Double(age)) / 10).rounded(.down) * 10, t = Double(600 - age) + Double(i) * 83, level = max(0, sin(t / 58) + 0.6 * sin(t / 23) + 0.5) * [1, 1.55, 0.45][i % 3]
            let tokens = Int(level * 86_000 * (0.55 + 0.9 * noise(Int(t) + 7 * i))); if tokens > 1500 { burn.bars.append(.init(at: at, tokens: tokens, output: tokens / 90, usd: Double(tokens) * 1.55e-6)) }
        }
        // What each has a part in. The rest was used by chats that have no row.
        let busy = agents.indices.filter { agents[$0].state == .working }
        for (k, a) in busy.enumerated() { let part = 0.9 * Double(busy.count - k) / Double(busy.count * (busy.count + 1) / 2); agents[a].bars = burn.bars.filter { $0.at >= agents[a].began ?? 0 }.map { .init(at: $0.at, tokens: Int(Double($0.tokens) * part), output: Int(Double($0.output) * part), usd: $0.usd.map { $0 * part }) } }
        part.burn = burn; agents.sort { ($0.began ?? 0, $0.id) < ($1.began ?? 0, $1.id) }
        part.agents = agents; for a in agents where a.state == .working && a.chatOnly != true { n += 1 }
        var c = WatchCounts(listed: agents.count); c.working = n; c.waiting = agents.count { $0.state == .waiting }; c.subagents = agents.count { $0.chatOnly == true && $0.state == .working }; part.counts = c
        part.events = agents.compactMap { a in a.began.flatMap { $0 > end - 600 ? WatchEvent(at: $0, .began, a) : nil } } + agents.compactMap { a in a.ended.map { WatchEvent(at: $0, .ended, a) } } + agents.filter { $0.state == .waiting }.map { WatchEvent(at: end - 46, .asks, $0) }
        part.events?.sort { $0.at < $1.at }; w.watch = part; return w
    }
    private static func agents(_ i: Int, _ now: Double, _ p: Self) -> [WatchAgent] {
        var out: [WatchAgent] = []
        func add(_ tool: String, _ title: String, _ project: String, _ model: String, _ state: WatchAgent.State, began: Double, tokens: Int, parent: String? = nil, ended: Double? = nil, app: String? = nil) {
            var a = WatchAgent(id: "\(i)-\(out.count)", tool: tool, state: state); a.run = "run-\(i)-\(out.count)"; a.title = title; a.project = project; a.model = model; a.began = now - began; a.ended = ended.map { now - $0 }; a.parent = parent; a.chatOnly = parent == nil ? nil : true; a.app = app
            a.own = .init(tokens: tokens, output: tokens / 80, usd: Double(tokens) * 1.6e-6)
            // The accounts of the made-up fleet. One tool has none that is known.
            a.account = tool == "codex" ? (i % 2 == 0 ? "codex/a" : nil) : parent == nil ? "claude/a" : "claude/b"; out.append(a)
        }
        func total() { for k in out.indices { let kids = out.filter { $0.parent == out[k].id }; if !kids.isEmpty { out[k].children = kids.count; let t = kids.reduce(out[k].own!.tokens) { $0 + $1.own!.tokens }; out[k].branch = .init(tokens: t, output: t / 80, usd: Double(t) * 1.6e-6) } } }
        if p == .many {
            let names = ["Compare the two forecast models over the last thirty days of readings", "Fix the rain radar", "Draw the wind arrows", "Read the tide tables", "Sort the shopping list by aisle", "Write tests for the import"]
            for k in 0..<[9, 10, 6][i % 3] { add(k % 3 == 1 ? "codex" : "claude", names[(k + i) % names.count] + (k > 5 ? " \(k)" : ""), k % 2 == 0 ? "Weather" : "Recipes", k % 3 == 1 ? "gpt-5.6-sol" : "claude-opus-5-6", k == 4 ? .waiting : .working, began: 4000 - Double(k) * 390, tokens: 900_000 * (k + 1), parent: k == 2 || k == 3 ? "\(i)-0" : nil) }
            total(); return out
        }
        switch i {
        case 0:
            add("claude", "Compare two forecast models", "Weather", "claude-opus-5-6", .working, began: 2880, tokens: 14_200_000, app: "T3 Code")
            add("claude", "Read the station data", "Weather", "claude-sonnet-5", .working, began: 205, tokens: 1_310_000, parent: "0-0")
            add("claude", "Check the units", "Weather", "claude-sonnet-5", .ended, began: 268, tokens: 642_000, parent: "0-0", ended: 92)
            add("codex", "Sort the list by aisle", "Recipes", "gpt-5.6-sol", .waiting, began: 1500, tokens: 3_880_000)
        case 1:
            add("codex", "Rebuild the rain radar", "Weather", "gpt-5.6-sol", .working, began: 5100, tokens: 22_700_000)
            add("claude", "Test the import on old files", "Recipes", "claude-opus-5-6", .working, began: 940, tokens: 6_120_000)
        default:
            add("claude", "Draw the wind arrows", "Weather", "claude-opus-5-6", i % 3 == 0 ? .working : i % 3 == 1 ? .quiet : .working, began: 760, tokens: 2_450_000)
        }
        total(); return out
    }
}

/// The page is shown from its end, for the pictures of what lies under the edge of a small window.
extension EnvironmentValues { @Entry var watchEnd = false }

/// One moment of the entrance over the page, held for a picture.
private struct WatchHeld: View {
    let store: DashStore, reel: WatchReel
    var body: some View {
        // The same place the page has beside the sidebar of a usual window.
        if let t = reel.t { GeometryReader { g in Still(board: store.model.watchBoard, room: .init(width: g.size.width - 184, height: g.size.height - g.safeAreaInsets.top, lanes: store.model.watchBoard.lanes.count), t: t).padding(.leading, 184) } }
    }
    private struct Still: NSViewRepresentable {
        let board: WatchBoard, room: WatchRoom, t: Double
        func makeNSView(context: Context) -> WatchEntranceView { WatchEntranceView() }
        func updateNSView(_ v: WatchEntranceView, context: Context) {
            var s = WatchScene(board, room, began: 0); for i in s.macs.indices { s.macs[i].arrived = 320 + 190 * Double(i) }
            v.hold(s, at: t)
        }
    }
}
/// The moment a held entrance shows. nil: it is over.
@MainActor @Observable private final class WatchReel { var t: Double?; init(_ t: Double?) { self.t = t } }

/// Readings that come at the pace of real ones, for measuring the page.
@MainActor private final class MadeFeed: WatchFeeding {
    var hasSensors = true, jobs: [Task<Void, Never>] = []
    func stop() { jobs.forEach { $0.cancel() }; jobs = [] }
    func start(_ macs: [WatchMac], take: @escaping @MainActor (LiveWindow) -> Void) {
        stop()
        for (i, m) in macs.enumerated() {
            jobs.append(Task {
                var w = WatchPreview.window(m, i, Date().timeIntervalSince1970, .live), n = 0; try? await Task.sleep(for: .milliseconds(120 + 170 * i))
                while !Task.isCancelled {
                    take(w); try? await Task.sleep(for: .seconds(w.every)); guard !Task.isCancelled else { return }
                    n += 1; let now = Date().timeIntervalSince1970, turn = Double(n) / 5; var p = w.points.last!; p.at = now; p.cpu = Int(45 + 20 * sin(turn)); p.gpu = Int(30 + 15 * sin(turn / 2)); w.add(p)
                    if n % 4 == 0 { w.watch?.burn?.bars.append(.init(at: (now / 10).rounded(.down) * 10, tokens: 40_000 + 9000 * (n % 5), output: 700, usd: 0.07)); if let a = w.watch?.agents.firstIndex(where: { $0.bars != nil }) { w.watch?.agents[a].bars?.append(.init(at: (now / 10).rounded(.down) * 10, tokens: 30_000 + 7000 * (n % 5), output: 500, usd: 0.05)) } }; w.watch?.burn?.at = now
                }
            })
        }
    }
}
/// The real page over made-up readings, for the hidden runs that film and measure it.
@MainActor public final class WatchTrial {
    private let store = DashPreview.overviewLive.store, feed = MadeFeed()
    private var board: WatchBoard { store.model.watchBoard }
    public init() {
        let b = WatchBoard(feed: feed, defaults: nil); store.model.watchBoard = b; b.know(WatchPreview.macs(.live)); store.clock = { Date() }
        if let f = DashFacts(store.model, now: Date()) { b.know(accounts: f.panel.accounts, isLeft: false) }
    }
    public var view: AnyView { AnyView(DashboardRoot(store: store)) }
    public func show(watch: Bool) { store.go(watch ? .watch : .now) }
    public func start() { board.start() }
    public func stop() { board.stop() }
    public func seen(_ yes: Bool) { board.seen(yes) }
    public var says: String { "\(board.phase), asking \(board.isRunning), \(feed.jobs.count) feeds, entrance \(board.isEntering)" }
    /// How often the lines of all Macs were drawn so far, and when the newest reading of each was taken.
    public static func draws(in v: NSView) -> [Int] { (v as? WatchPlotView).map { [$0.draws] } ?? v.subviews.flatMap { draws(in: $0) } }
    public var newest: [Double] { board.lanes.map { $0.lane.last?.at ?? 0 } }

    /// Start, the entrance, the running page, one look back and Back to live, at 30 pictures a second.
    public static var film: (view: AnyView, frames: Int, show: (Int) -> Void) {
        let now = Date(), s = WatchPreview.picture(at: now), b = s.model.watchBoard, reel = WatchReel(nil); s.go(.watch)
        if let f = DashFacts(s.model, now: now) { b.know(accounts: f.panel.accounts, isLeft: false) }; b.know(WatchPreview.macs(.live))
        let rest = 15, enter = 132, live = rest + enter + 30, back = live + 45, stays = back + 20
        return (AnyView(DashboardRoot(store: s).overlay { WatchHeld(store: s, reel: reel) }.environment(\.isStillPicture, true)), stays + 30, { i in
            let at = now.timeIntervalSince1970, t = Double(i - rest) * 1000 / 30
            if i == rest { WatchPreview.first.fill(b, at, entering: true) }
            if i == rest + 14 { WatchPreview.live.fill(b, at, entering: true) }
            reel.t = i >= rest && i < rest + enter ? t : nil; if i == rest + enter { b.entered() }
            if i >= live, i < back { b.look(at: 0.97 - 0.5 * WatchBeat.ease(Double(i - live) / 44)) }; if i == stays { b.back() }
        })
    }
}
extension AppRoots { public static var watchWindows: [(name: String, view: AnyView)] { WatchPreview.windows } }
