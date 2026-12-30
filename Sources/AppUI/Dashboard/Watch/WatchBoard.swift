import AppKit
import Observation
import HelperCore
import HelperFacts

/// Where the board gets its readings. It works only between `start` and `stop`.
@MainActor protocol WatchFeeding: AnyObject {
    /// Replace the requested Macs and callback. A Mac still requested can keep its viewer and cursor.
    /// `take` gets the whole window of a Mac each time something in it is new. `stale` in it: that Mac does not answer now.
    func start(_ macs: [WatchMac], take: @escaping @MainActor (LiveWindow) -> Void)
    func stop()
    /// Whether temperatures are asked for. They cost each Mac a little more, so only while they are shown.
    var hasSensors: Bool { get set }
}
/// A Mac as the board has to know it before anything was read of it.
struct WatchMac: Equatable, Identifiable, Sendable {
    var id: String, title: String, code: String?, symbol: String, isMe = false
    /// Why it cannot be asked, such as "Asleep". nil: it can.
    var away: String?
}

/// A chat of a Mac, by the name the other pages have for it.
struct WatchChat: Hashable { var mac: String, run: String; var id: String { mac + "/" + run } }

/// One lane. `lane` is all that was read, and is another at every reading, so SwiftUI does not follow it: the parts that show it are told (`WatchFollower`) and draw what is new.
/// `face` is what stands still until an agent comes, asks or goes. Only that is laid out.
@MainActor @Observable final class WatchLaneState: Identifiable {
    let id: String
    @ObservationIgnored fileprivate(set) var lane: WatchLane
    fileprivate(set) var face = WatchLaneFace()
    /// When an agent here asked while it was watched, until it has its answer.
    @ObservationIgnored fileprivate(set) var asked: [String: Double] = [:]
    init(_ l: WatchLane) { id = l.id; lane = l }
}
/// What stands still of a lane.
struct WatchLaneFace: Equatable {
    var title = "", code: String?, symbol = "", reach = WatchReach.waiting, counts = false, isOlder = false, hasPoints = false, isOther = false
    /// What its agents use is known at the moment that is shown, so each chip keeps the place of its rate.
    var hasRates = false
    /// How it is reached, and otherwise what it does.
    var transport: String?
    var said: String?
    /// The same shorter, where that would break in the middle of a word.
    var brief: String?
    var chips: [WatchChipFace] = []
    var isLive: Bool { reach == .live }
}
/// What stands still of an agent: all but what it uses now.
struct WatchChipFace: Equatable, Identifiable {
    var id: String, name: String, brands: ChatBrands, isChild = false, then = WatchRules.Moment.works, project: String? = nil, state = "", own: String? = nil
    /// When it asked. The chip answers once.
    var asked: Double?
    /// The agent that was chosen started it.
    var isKin = false
    /// Another one of this Mac begins with the same words, so a long name is cut in its middle.
    var isAlike = false
    /// Its chat has a name. One without is called by its product and the program it runs, which is another one or none a moment later, so it always has a place of one width.
    var isNamed = true
}
/// What stands still in the head of the page.
struct WatchHeadFace: Equatable { var subagents: Int?, answering: Int?, hasLive = false, saysPart = false, isPart = false, isWorkingPart = false, isRated = false, isSummed = false }
/// What stands still of the agent under the lanes.
struct WatchDetailFace: Equatable {
    struct Kid: Equatable, Identifiable { var id: String, name: String, isOver: Bool }
    /// `model`: as it is said everywhere. `modelID`: as the tool writes it, for the help. `parent`: who started it.
    var row: String, mac: String, name: String, brands: ChatBrands, chat: String?, project: String?, model: String?, modelID: String?, account: String?, macTitle: String?, state: String, asks: Bool, hasBranch: Bool, isRated: Bool, parent: Kid?, kids: [Kid], more: Int
}

/// Live monitoring: whether it runs, what it has read, and where somebody looks.
///
/// It runs only while a person has started it, its page is chosen and the window can be seen, and stops at once when one of these ends. What was started ends with the window; the layout stays.
/// Nothing in here has a clock. Readings that come close together are put on the screen in one step, and between readings nothing is worked out and nothing is drawn.
/// What SwiftUI follows here changes when something on the page comes, goes or gets another state. What changes with every reading is not followed: `tell` says it to the parts that show it.
@MainActor @Observable final class WatchBoard {
    enum Phase: Equatable { case rest, live, stopped(Double) }
    private(set) var phase = Phase.rest
    /// Goes up by one for each start and each replay. The entrance plays once for each.
    private(set) var entrances = 0
    private(set) var isEntering = false
    /// Where MAH stood before Start, on the page. Only for the entrance that begins there.
    @ObservationIgnored var restFace: CGRect?
    @ObservationIgnored private(set) var from: CGRect?
    private(set) var lanes: [WatchLaneState] = []
    /// The live edge, and where it stood when somebody began to look back. The lines stand still until they return.
    @ObservationIgnored private(set) var edge = 0.0
    private(set) var held: Double?
    /// The moment somebody looks at. nil: now.
    private(set) var cursor: Double?
    private(set) var top = 20.0
    @ObservationIgnored private(set) var summary = WatchSummary()
    private(set) var head = WatchHeadFace()
    private(set) var detail: WatchDetailFace?
    /// Goes up with every step. Only for what is on the page for a moment and has to be new while it is: the entrance, the list of all agents, and what VoiceOver reads.
    private(set) var beat = 0
    private(set) var isHeard = false
    /// The agent that was picked.
    private(set) var picked: String?
    /// When each Mac answered first since the start, for the face that looks at it.
    private(set) var arrived: [String: Double] = [:]
    /// The last thing that happened, for the face in the head of the page.
    private(set) var act: FaceAct = .ready
    private(set) var macs: [WatchMac] = []
    /// All Macs of the owner, also those that are off here.
    private(set) var known: [WatchMac] = []
    /// The limits, each as old as its own reading. They come with the app's ordinary picture and not from the feed.
    private(set) var accounts: [PanelPicture.Account] = []
    private(set) var isLeft = false
    /// What was used lately of each limit, by `WatchLimits.key`. Kept here and not read from the fleet, so an answer that changes no limit works nothing out.
    private(set) var burns: [String: LimitBurn] = [:]
    var layout: WatchLayout { didSet { if layout != oldValue { defaults?.set(layout.words, forKey: WatchLayout.key); feed?.hasSensors = layout.readings.contains(.temperature); if layout.off != oldValue.off { choose() }; if layout.seconds != oldValue.seconds { back(); work() } else { refresh() } } } }

    @ObservationIgnored private let feed: WatchFeeding?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let now: () -> Double
    /// What the chats are called, by `RunFact.id`.
    @ObservationIgnored private var titles: [String: String] = [:]
    /// Fold each reply into the sample state before batching. A stale reply and
    /// an empty success can land in a single frame, or while the ruler is held.
    private struct Delivery {
        var window: LiveWindow
        var sample: WatchSample
        var clearsHistory: Bool
        var keepsHistory: Bool { window.points.isEmpty && !clearsHistory }
    }
    @ObservationIgnored private var waiting: [String: Delivery] = [:]
    @ObservationIgnored private var putting: Task<Void, Never>?
    @ObservationIgnored private var lastPut = ContinuousClock.now - .seconds(9)
    @ObservationIgnored private var seenEvents: [String: Double] = [:]
    /// The lanes of Macs that were turned off since the start, with what was read of them, for when they are turned on again.
    @ObservationIgnored private var aside: [String: WatchLaneState] = [:]
    /// The Macs that answered when it was stopped.
    @ObservationIgnored private var answered = Set<String>()
    @ObservationIgnored private var signals: WatchSignals?
    @ObservationIgnored private var generation = 0
    /// How often readings were put on the screen, for the tests and the measurements.
    @ObservationIgnored private(set) var puts = 0
    /// A reading is on the page a moment after it came, with what other Macs send in that moment. `pause`: steps are never closer than this, however many Macs there are.
    static let soon = 0.05, pause = 0.2
    @ObservationIgnored private var followers = NSHashTable<AnyObject>.weakObjects()

    init(feed: WatchFeeding?, defaults: UserDefaults? = .standard, now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.feed = feed; self.defaults = defaults; self.now = now
        layout = WatchLayout(words: defaults?.string(forKey: WatchLayout.key)); edge = now()
    }

    // MARK: Whether it runs

    /// A person pressed Start. Only this and `stop` change it, and closing the window.
    private(set) var isOn = false
    @ObservationIgnored private(set) var isChosen = false
    @ObservationIgnored private(set) var isSeen = false
    @ObservationIgnored private var paused = Set<Pause>()
    private(set) var isRunning = false
    var wantsToRun: Bool { isOn && isChosen && isSeen && paused.isEmpty }

    func start() {
        guard !isOn else { return }
        waiting = [:]; seenEvents = [:]; arrived = [:]; picked = nil; cursor = nil; held = nil; top = 20; edge = now(); act = .ready; last = nil; aside = [:]; answered = []
        lanes = macs.map { WatchLaneState(Self.empty($0)) }; summary = WatchSummary()
        from = phase == .rest ? restFace : nil; phase = .live; isOn = true; enter()
        signals = WatchSignals { [weak self] reason, yes in self?.pause(reason, yes) }
        gate(); tell()
    }
    func stop() {
        guard isOn else { return }
        isOn = false; put(); isEntering = false; answered = Set(lanes.filter(\.lane.isLive).map(\.id)); last = ended()
        phase = .stopped(edge); gate(); settle()
    }
    /// Nothing on the page is of now any more, and nothing is waited for.
    private func settle() { for l in lanes where l.lane.reach.answers || l.lane.reach == .waiting { l.lane.reach = .stale }; refresh() }
    /// The figures of the moment it was stopped, of the Macs that are on. What came while somebody looked back is in them.
    private func ended() -> WatchSummary {
        let all = lanes.map { l in var x = waiting[l.id].map { filled($0, l.lane) } ?? l.lane; if answered.contains(l.id) { x.reach = .live }; return x }
        return WatchRules.summary(all, WatchSpan(end: edge, seconds: layout.seconds), at: nil)
    }
    /// The entrance again, over what is there. Nothing is read anew for it.
    func replay() { guard phase == .live else { return }; back(); from = nil; enter() }
    private func enter() { entrances += 1; isEntering = true }
    func entered() { if isEntering { isEntering = false; tell() } }

    func chosen(_ yes: Bool) { guard yes != isChosen else { return }; isChosen = yes; gate() }
    func seen(_ yes: Bool) { guard yes != isSeen else { return }; isSeen = yes; if yes, !paused.isEmpty { paused.formIntersection(holding()) }; gate() }
    /// The window was closed, so nobody has agreed to anything when it opens again. What was read goes with it.
    func closed() {
        isOn = false; isSeen = false; isEntering = false; gate()
        titles = [:]; last = nil
        phase = .rest; lanes = []; waiting = [:]; seenEvents = [:]; arrived = [:]; picked = nil; cursor = nil; held = nil; aside = [:]; answered = []; summary = WatchSummary(); tell()
    }
    /// The window its page stands in. When that closes, live monitoring ends, whichever page is open by then.
    func lives(in w: NSWindow) {
        guard w !== home else { return }; home = w
        if let end { NotificationCenter.default.removeObserver(end) }
        end = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.closed() } }
    }
    @ObservationIgnored private weak var home: NSWindow?
    @ObservationIgnored private var end: NSObjectProtocol?
    /// A wake does not unlock the screen, and the screen can lock while another page is open.
    enum Pause { case mac, screens, session, lock }
    func slept(_ yes: Bool) { pause(.mac, yes) }
    /// What macOS itself says as the window is seen again. Word that a pause is over can come late to a program that is not in front, or not at all, and the page must not stand still then as if it were live.
    @ObservationIgnored var holding: () -> Set<Pause> = {
        var out = Set<Pause>(); let s = CGSessionCopyCurrentDictionary() as? [String: Any]
        if s?["CGSSessionScreenIsLocked"] as? Bool == true { out.insert(.lock) }
        if s?["kCGSSessionOnConsoleKey"] as? Bool == false { out.insert(.session) }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { out.insert(.screens) }
        return out
    }
    func pause(_ reason: Pause, _ yes: Bool) {
        guard isOn else { return }
        if yes { paused.insert(reason) } else { paused.remove(reason) }
        gate()
    }

    private func gate() {
        if !isOn { signals = nil; paused.removeAll() }
        guard wantsToRun != isRunning else { return }
        isRunning = wantsToRun
        if isRunning { begin() }
        else {
            feed?.stop(); putting?.cancel(); putting = nil; if held == nil { waiting = [:] }
            if isEntering { isEntering = false }
            // A new viewer may get the same baseline on return.
            if isOn {
                for l in lanes where l.lane.reach.answers { l.lane.reach = .stale }
                for id in waiting.keys { waiting[id]?.sample.reach = .stale }
                refresh()
            }
        }
    }
    private func begin() {
        generation += 1
        feed?.hasSensors = layout.readings.contains(.temperature)
        feed?.start(macs.filter { $0.away == nil }) { [weak self, generation] window in
            guard let self, self.generation == generation else { return }
            self.take(window)
        }
    }

    // MARK: What it has read

    private static func empty(_ m: WatchMac) -> WatchLane { WatchLane(id: m.id, title: m.title, code: m.code, symbol: m.symbol, isMe: m.isMe, sample: WatchSample(reach: m.away.map(WatchReach.away) ?? .waiting)) }
    /// The Macs of the owner, in their order. A new one gets its lane, one that was removed loses it, and one that comes back is asked again.
    /// One that is only turned off keeps what was read of it, as old as it is. After Stop nothing else would bring it back.
    func know(_ found: [WatchMac], titles new: [String: String]? = nil) {
        if found != known {
            known = found
            // Even a Mac switched off in the layout may leave the fleet altogether.
            let ids = Set(found.map(\.id))
            aside = aside.filter { ids.contains($0.key) }
            seenEvents = seenEvents.filter { ids.contains($0.key) }
            arrived = arrived.filter { ids.contains($0.key) }
            answered.formIntersection(ids)
            waiting = waiting.filter { ids.contains($0.key) }
        }
        let all = on(found)
        if let new, new != titles { titles = new; for l in lanes + aside.values { let r = named(l.lane); if r != l.lane.rows { l.lane.rows = r } }; if all == macs { tell() } }
        guard all != macs else { return }
        let asked = macs.filter { $0.away == nil }; macs = all
        guard phase != .rest else { return }
        let was = aside.merging(lanes.map { ($0.id, $0) }) { _, new in new }
        let next = all.map { m -> WatchLaneState in
            guard let l = was[m.id] else { var x = Self.empty(m); if !isOn, x.reach == .waiting { x.reach = .stale }; return WatchLaneState(x) }
            var x = l.lane; x.title = m.title; x.code = m.code; x.symbol = m.symbol
            if let a = m.away { x.reach = .away(a) } else if case .away = x.reach { x.reach = x.sample.at == nil && isOn ? .waiting : .stale }
            if x != l.lane { l.lane = x }; return l
        }
        if next.map(\.id) != lanes.map(\.id) { lanes = next }
        aside = was.filter { id, _ in known.contains { $0.id == id } && !all.contains { $0.id == id } }
        for l in aside.values where l.lane.reach.answers { l.lane.reach = .stale }
        // Discard a queued reading before it can override "away", including while looking back.
        let eligible = all.filter { $0.away == nil }
        if isOn {
            waiting = waiting.filter { id, _ in eligible.contains { $0.id == id } }
            if waiting.isEmpty { putting?.cancel(); putting = nil }
        }
        if isRunning, !eligible.elementsEqual(asked, by: { $0.id == $1.id && $0.isMe == $1.isMe }) { begin() }
        // Stopped: the scale and the figures of that moment are those of the Macs that are on.
        if isOn, held != nil { tell(); return }
        scale()
        if !isOn { last = ended() }
        refresh()
    }

    /// Those that are not off. All of them where every one is, as when the last one that was on has been removed.
    private func on(_ all: [WatchMac]) -> [WatchMac] { let some = all.filter { !layout.off.contains($0.id) }; return some.isEmpty ? all : some }
    /// A Mac was turned on or off. One that is off has no lane on the page and is asked nothing.
    private func choose() { if !known.isEmpty { know(known) } }

    func know(accounts all: [PanelPicture.Account], isLeft left: Bool) { if all != accounts { accounts = all; tell() }; if left != isLeft { isLeft = left } }
    func know(burns new: [String: LimitBurn]) { if new != burns { burns = new } }

    private func queue(_ w: LiveWindow, for lane: WatchLane) {
        let previous = waiting[w.mac]
        var sample = previous?.sample ?? lane.sample
        sample.receive(w)
        let clears = w.reset == true || w.lastKnownAt != nil || previous?.clearsHistory == true
        waiting[w.mac] = Delivery(window: w, sample: sample, clearsHistory: clears)
    }
    /// A window came. It is on the screen a moment later, together with what others send in that moment.
    func take(_ w: LiveWindow) {
        guard isRunning, let l = lanes.first(where: { $0.id == w.mac }) else { return }
        if case .away = l.lane.reach { return }
        queue(w, for: l.lane)
        guard putting == nil else { return }
        let at = max(.now + .seconds(Self.soon), lastPut + .seconds(Self.pause))
        putting = Task { [weak self] in try? await Task.sleep(until: at, tolerance: .milliseconds(20), clock: .continuous); guard !Task.isCancelled, let self else { return }; putting = nil; put() }
    }
    /// All that waited, in one step. While somebody looks back the lanes stay as they were then, with all that a newer reading has dropped, and what comes waits for Back to live. Only the edge goes on, and whether a Mac answers.
    func put() {
        guard !waiting.isEmpty else { return }
        guard held == nil else {
            lastPut = .now
            for l in lanes { if let r = waiting[l.id]?.sample.reach, r != l.lane.reach { l.lane.reach = r } }
            if let t = waiting.values.compactMap({ $0.sample.reach == .live ? $0.window.cursor : nil }).max(), t > edge { edge = t }
            return tell()
        }
        let new = waiting; waiting = [:]; lastPut = .now; puts += 1
        for l in lanes { if let w = new[l.id] { put(w, in: l) } }
        work()
    }
    private func filled(_ delivery: Delivery, _ l: WatchLane) -> WatchLane {
        let w = delivery.window
        var x = l
        x.sample = delivery.sample
        // A failed read has no history of its own. An explicit reset or
        // expiry, on the other hand, retires the graph even when empty.
        if delivery.keepsHistory { return x }
        x.points = w.points; x.part = w.watch; x.isOlder = w.noWatch == true; if let t = w.stats?.memoryTotal { x.memoryTotal = t }
        x.rows = rows(w, of: x.id); return x
    }
    private func put(_ delivery: Delivery, in l: WatchLaneState) {
        let w = delivery.window
        let x = filled(delivery, l.lane)
        if x != l.lane { l.lane = x }; if delivery.keepsHistory { return }
        if x.isLive, arrived[l.id] == nil { arrived[l.id] = now() }
        // What the feed had kept from before this start is on the ruler, and is no news.
        let all = w.watch?.events ?? [], before = seenEvents[l.id]
        let news = before.map { b in all.filter { $0.at > b } } ?? []
        seenEvents[l.id] = max(before ?? 0, all.last?.at ?? 0, before == nil ? (w.cursor ?? 0) - 1 : 0)
        for e in news { if e.what == .asks { l.asked[e.agent] = e.at } else { l.asked[e.agent] = nil } }
        // An answer can fall outside the event window. Only a row still asking uses this time.
        if !l.asked.isEmpty {
            let asking = Set(x.rows.lazy.filter(\.needsPerson).map { $0.agent.id })
            l.asked = l.asked.filter { asking.contains($0.key) }
        }
        if let e = news.last { act = switch e.what { case .asks: .waits; case .ended: .wellDone; case .began: .joins(1); default: .ready } }
    }
    private func rows(_ w: LiveWindow, of mac: String) -> [WatchRow] {
        if let p = w.watch { return WatchRules.ordered(p.agents.filter { $0.state != .unknown }.map { row($0, mac) }) }
        // An older version says which programs work, and no more.
        return (w.detail?.work ?? []).enumerated().map { i, k in
            var a = WatchAgent(id: k.run ?? "\(i)", tool: k.tool, state: .working); a.program = k.program; return row(a, mac)
        }
    }
    private func named(_ l: WatchLane) -> [WatchRow] { l.rows.map { row($0.agent, l.id) } }
    private func row(_ a: WatchAgent, _ mac: String) -> WatchRow {
        let tool = DashFacts.tool(a.tool), known = a.run.flatMap { titles[mac + "/" + $0] } ?? a.title
        let name = known.map { Text.safe($0, max: 80) } ?? a.program.map { say("Home.task", a.product.map { Text.safe($0, max: 32) } ?? tool, Text.safe($0, max: 32)) } ?? a.product.map { Text.safe($0, max: 32) } ?? tool
        return WatchRow(agent: a, name: name, brands: ChatBrands(tool: a.tool, host: a.app ?? ""), mac: mac)
    }

    // MARK: Where somebody looks

    /// What the plots show: the last minutes, or those that were there when somebody began to look back.
    var span: WatchSpan { WatchSpan(end: held ?? edge, seconds: layout.seconds) }
    var isBack: Bool { cursor != nil }
    /// How many Macs answer now. nil: all of them, or it is too early to say, because none has answered yet.
    var answering: Int? {
        let n = lanes.count(where: \.lane.reach.answers); return isEntering || n == lanes.count || isEarly ? nil : n
    }
    /// Whether the figures say that a Mac is missing in them. Not in the first moment, when every Mac is.
    var saysPart: Bool { !isEntering && !isEarly }
    /// No Mac has answered yet and one still may. A Mac that is asleep is waited for by nobody, and one that answered before it went away did answer.
    private var isEarly: Bool { lanes.contains { $0.lane.reach == .waiting } && !lanes.contains { $0.lane.reach.answers || $0.lane.reach == .stale || !$0.lane.points.isEmpty } }
    /// `x`: 0 to 1 along the ruler. At its end is now.
    func look(at x: Double) {
        guard !isEntering, edge > 0 else { return }
        if x >= 0.995 { return back() }
        let t = span.time(x); if held == nil { held = edge }
        if cursor != t { cursor = t; refresh() }
    }
    /// By the arrows: one reading, or a whole mark of the ruler.
    func step(_ seconds: Double) {
        guard !isEntering, edge > 0 else { return }
        let t = (cursor ?? span.end) + seconds; if t >= span.end - 0.5 { return back() }
        if held == nil { held = edge }
        let to = max(span.start, t); if cursor != to { cursor = to; refresh() }
    }
    func back() { guard cursor != nil || held != nil else { return }; cursor = nil; held = nil; if waiting.isEmpty { work() } else { put(); if !isOn { settle() } } }

    /// The chats of other Macs that have no name here yet. One that has just begun may not have one there either, and each is asked for once.
    private(set) var nameless: [WatchChat] = []
    private var unnamed: [WatchChat] {
        rows.compactMap { r in r.agent.title == nil && (r.agent.began ?? 0) < edge - 20 ? r.chat.map { WatchChat(mac: r.mac, run: $0) } : nil }.filter { titles[$0.id] == nil }
    }
    var rows: [WatchRow] { lanes.flatMap(\.lane.rows) }
    func row(_ id: String?) -> WatchRow? { id.flatMap { i in lanes.lazy.flatMap(\.lane.rows).first { $0.id == i } } }
    func pick(_ id: String?) { let to = picked == id ? nil : id; if picked != to { picked = to; tell() } }
    /// The next one on any Mac, for the arrow keys.
    func pickNext(_ n: Int) {
        let all = lanes.flatMap { WatchRules.shown(WatchRules.kept($0.lane.rows, since: span.start)) }.map(\.id); guard !all.isEmpty else { return }
        let i = picked.flatMap(all.firstIndex) ?? (n > 0 ? -1 : all.count); picked = all[min(all.count - 1, max(0, i + n))]; tell()
    }

    /// The edge, the scale and the sums, after new readings. While somebody looks back only the edge goes on.
    private func work() {
        let newest = lanes.compactMap { $0.lane.isLive || !isRunning ? $0.lane.points.last?.at : nil }.max() ?? edge
        // After Stop it stays where it stood, whichever Macs are on.
        if newest > edge || isOn && edge - newest > 60 { edge = newest }
        guard held == nil else { return }
        scale(); refresh()
    }
    /// The scale of all lanes, from what is on them.
    private func scale() { let t = WatchRules.top(WatchRules.peak(lanes.map(\.lane), span), was: top); if t != top { top = t } }
    private func refresh() {
        var s = WatchRules.summary(lanes.map(\.lane), span, at: cursor)
        // After Stop the figures of now are those of the last moment.
        if !isOn, cursor == nil, let l = last { s.working = l.working; s.subagents = l.subagents; s.rate = l.rate; s.isPart = l.isPart; s.isWorkingPart = l.isWorkingPart }
        if s != summary { summary = s }
        tell()
    }

    // MARK: Who is told

    /// From now on this part of the page hears of every step, for as long as it is there.
    func join(_ f: WatchFollower) { followers.add(f) }
    /// What stands still is put together again and handed on only where it is another, so a reading lays nothing out. Then each part that follows the readings looks for itself.
    private func tell() {
        let who = row(picked), kin = Set(who.map { WatchRules.children(of: $0.id, in: rows).map(\.id) } ?? [])
        for l in lanes { let f = face(l, isOther: who.map { $0.mac != l.id } ?? false, kin: kin); if f != l.face { l.face = f } }
        let s = summary, part = saysPart
        let h = WatchHeadFace(subagents: s.subagents, answering: answering, hasLive: lanes.contains { $0.lane.isLive }, saysPart: part, isPart: part && s.isPart, isWorkingPart: part && s.isWorkingPart, isRated: s.rate != nil, isSummed: s.sum != nil)
        if h != head { head = h }
        let d = about(who); if d != detail { detail = d }
        let n = unnamed; if n != nameless { nameless = n }
        let heard = NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled; if heard != isHeard { isHeard = heard }
        beat += 1; for f in followers.allObjects { (f as? WatchFollower)?.follow() }
    }
    /// For words that only VoiceOver and Switch Control read: they are new at every step while one of them is on, and cost nothing while none is.
    func hear() { if isHeard { _ = beat } }
    private func face(_ l: WatchLaneState, isOther: Bool, kin: Set<String>) -> WatchLaneFace {
        let x = l.lane; var f = WatchLaneFace(title: x.title, code: x.code, symbol: x.symbol, reach: x.reach, counts: x.counts, isOlder: x.isOlder, hasPoints: !x.points.isEmpty, isOther: isOther, hasRates: WatchLive.time(x, self) != nil)
        let works = cursor.map { WatchRules.point(x.points, at: $0)?.working } ?? x.working
        let pending = held == nil ? nil : waiting[l.id]
        if x.reach.answers && !x.isMe && isOn { f.transport = "SSH" }
        f.said = switch x.reach {
        case .away(let why): PanelWords.join([why, x.sample.at.map { PanelWords.lastRead(WatchWords.time($0)) }])
        case .waiting: nil
        case .stale where !isOn && !x.points.isEmpty: works.map(PanelWords.working)
        case .recovering, .stale:
            (pending?.sample.at ?? x.sample.at).map { PanelWords.lastRead(WatchWords.time($0)) } ?? DashWords.notRead
        case .live: works.map(PanelWords.working)
        }
        if f.said != nil, f.said == works.map(PanelWords.working), let works, works > 0 { f.brief = PanelWords.workingCount(works) }
        let shown = WatchRules.shown(WatchRules.kept(x.rows, since: span.start), picked: picked), named = Set(shown.filter { $0.agent.title != nil || $0.chat.flatMap { titles[x.id + "/" + $0] } != nil }.map(\.id)); var same: [String: Int] = [:], begins: [String: Int] = [:]
        // One without a name is like all others of its product, whatever program each of them runs just now. So no program of one changes the words of another.
        func opening(_ r: WatchRow) -> String { named.contains(r.id) ? String(r.name.prefix(Self.alike)) : "\n" + (r.agent.product ?? r.agent.tool) }
        for r in shown { begins[opening(r), default: 0] += 1; if named.contains(r.id) { same[r.name, default: 0] += 1 } }
        f.chips = shown.map { r in
            let m = WatchRules.moment(r, x.part, at: cursor), project = r.agent.project.map { Text.safe($0, max: 60) }, isNamed = named.contains(r.id)
            // Two that are called the same are told apart by their projects, and one without a name always is.
            return .init(id: r.id, name: !isNamed || same[r.name] ?? 0 > 1 ? PanelWords.join([r.name, project]) : r.name, brands: r.brands, isChild: r.parent != nil, then: m, project: project, state: WatchWords.state(r.agent, m), own: WatchChip.figure(r, m), asked: r.needsPerson ? l.asked[r.agent.id] : nil, isKin: kin.contains(r.id), isAlike: begins[opening(r)] ?? 0 > 1, isNamed: isNamed)
        }
        return f
    }
    /// So many letters that two names share make them alike.
    private static let alike = 14
    /// The agent that was picked, or the first at work.
    private func about(_ who: WatchRow?) -> WatchDetailFace? {
        let rows = rows; guard let r = who ?? rows.first(where: { !$0.isEnded && $0.parent == nil }) ?? rows.last else { return nil }
        let a = r.agent, kids = WatchRules.children(of: r.id, in: rows), l = lanes.first { $0.id == r.mac }?.lane, id = a.model.map { Text.safe($0, max: 48) }
        let state: String
        if let l, isOn && !l.isLive {
            state = l.sample.at.map { PanelWords.lastRead(WatchWords.time($0)) } ?? DashWords.unknown
        } else {
            state = PanelWords.join([WatchWords.state(a), isBack && isOn ? WatchWords.now : nil])
        }
        func kid(_ k: WatchRow) -> WatchDetailFace.Kid { .init(id: k.id, name: k.name, isOver: k.isEnded) }
        return .init(row: r.id, mac: r.mac, name: r.name, brands: r.brands, chat: r.chat, project: a.project.map { Text.safe($0, max: 48) }, model: id.map(ChatLine.short), modelID: id, account: account(r), macTitle: lanes.count > 1 ? l?.title : nil,
                     state: state, asks: r.needsPerson && (!isOn || l?.isLive == true), hasBranch: a.branch != nil || !kids.isEmpty, isRated: l.flatMap { WatchLive.now(r, $0, self) } != nil, parent: row(r.parent).map(kid), kids: kids.prefix(3).map(kid), more: max(0, kids.count - 3))
    }
    /// The account an agent uses, by the name it has in the app.
    func account(_ r: WatchRow) -> String? { r.agent.account.flatMap { id in accounts.first { $0.id == id }?.name } }
    @ObservationIgnored private var last: WatchSummary?

    // MARK: Pictures and tests

    /// Made-up readings at a moment of their own, without a feed.
    func show(_ all: [(mac: WatchMac, window: LiveWindow?)], stopped: Bool = false, entering: Bool = false, titles: [String: String] = [:]) {
        if phase == .rest { from = restFace }; self.titles = titles; macs = all.map(\.mac); known = macs; lanes = macs.map { WatchLaneState(Self.empty($0)) }; edge = now(); isOn = true; isRunning = true; phase = .live
        for (l, entry) in zip(lanes, all) { if let w = entry.window { queue(w, for: l.lane) } }
        put(); isRunning = false; isEntering = entering; work(); if stopped { stop() }
    }
}

/// Owned from Start through Stop or close, even while the page is out of sight.
@MainActor private final class WatchSignals {
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    init(_ change: @escaping @MainActor (WatchBoard.Pause, Bool) -> Void) {
        let workspace = NSWorkspace.shared.notificationCenter
        let screen = DistributedNotificationCenter.default()
        func pair(_ centre: NotificationCenter, _ reason: WatchBoard.Pause, _ start: Notification.Name, _ end: Notification.Name) {
            for (name, yes) in [(start, true), (end, false)] {
                let observer = centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if self != nil { change(reason, yes) } }
                }
                observers.append((centre, observer))
            }
        }
        pair(workspace, .mac, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification)
        pair(workspace, .screens, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification)
        pair(workspace, .session, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)
        pair(screen, .lock, .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"))
    }
    isolated deinit { for (centre, observer) in observers { centre.removeObserver(observer) } }
}
