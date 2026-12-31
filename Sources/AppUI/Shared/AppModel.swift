import Foundation
import Observation
import HelperCore
import HelperFacts

/// The app's only state. Everything shown comes from the helper; nothing here is a source of truth.
@MainActor @Observable public final class AppModel {
    public enum Connection: Equatable, Sendable { case connecting, live, down(String) }

    /// What is drawn: the helper's snapshot without the providers `accounts.shown` hides. Every view reads this one.
    public internal(set) var fleet: FleetSnapshot? { didSet { changes += 1 } }
    /// The snapshot as the helper sent it, hidden providers too, so showing one again needs no new reading.
    @ObservationIgnored private var heard: FleetSnapshot?
    /// accounts.shown. Read from the helper's settings, and set at once by Settings when it changes there.
    private(set) var shown = ProvidersShown()
    @ObservationIgnored private var shownAsked = Date.distantPast
    /// When what is shown was last known to be true. It moves only when the picture changes or the helper stops, so a quiet read redraws nothing.
    public internal(set) var readAt: Date? { didSet { changes += 1 } }
    public internal(set) var connection: Connection = .connecting { didSet { changes += 1 } }
    public internal(set) var series: [String: Series] = [:]
    public internal(set) var lastAnswer: Answer?
    /// Tokens and the API estimate for today. nil until the helper has counted them, and then the panel shows no line for it.
    public internal(set) var today: UsageReport? { didSet { changes += 1 } }
    /// 30 days, for a window that has no report of its own yet.
    public internal(set) var usage: UsageReport? { didSet { changes += 1 } }
    /// The running total above the list of the panel. Only read while the panel, or its picture in Settings, shows one.
    var graph: GraphReading? { didSet { changes += 1 } }
    /// Which parts of the panel show, in what order and at what size. Agents and the owner may change it through the catalogue.
    public internal(set) var panel = CataloguePanel() {
        didSet {
            changes += 1
            if panel.colours != oldValue.colours {
                Colours.store.replace(ChartColours(panel.colours))
                // A local edit is visible before the helper answers. Refresh cached account rows too.
                if isArrangingPanel, viewers > 0 {
                    Task { [weak self] in
                        guard let self, viewers > 0 else { return }
                        onRefresh?()
                    }
                }
            }
        }
    }
    /// What colour each project has, everywhere in the app.
    let tones = ProjectTones()
    let years = YearReads()
    @ObservationIgnored var isArrangingPanel = false
    @ObservationIgnored private var catalogueWatch: CatalogueWatch?
    @ObservationIgnored private var layoutRead: Task<Void, Never>?
    @ObservationIgnored private var layoutVersion = 0
    /// The helper answered, but not in a way this app could read. `connection` says down as well, because nothing shown is current.
    public internal(set) var isUnreadable = false { didSet { changes += 1 } }
    /// The helper is down because macOS waits for the owner to allow it in Login Items. Only read while it is down.
    public internal(set) var needsApproval = false { didSet { changes += 1 } }
    /// False when every window is closed or covered, so views can stop their own reading.
    public private(set) var isWatched = false
    /// The Settings window is there and cannot be seen, while another window can.
    public var isSettingsHidden = false
    public var me: MacSnapshot? { fleet.flatMap { f in f.macs.first { $0.id == f.me } ?? f.macs.first } }
    public let isPreview: Bool
    /// What a clicked notification is about, and whether the last one could be shown.
    public let notices = NoticeState()

    @ObservationIgnored private let socket: String
    @ObservationIgnored var askApproval: @Sendable () async -> Bool = { await HelperApproval.isNeeded() }
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var windows = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var usageRetry: (from: ContinuousClock.Instant, delay: Duration)?
    /// Shared by the panel and windows. Background reads leave this feedback alone.
    public private(set) var isRefreshingUsage = false
    public private(set) var usageRefreshNote: String?
    @ObservationIgnored private var watch: HelperWatch?
    @ObservationIgnored private var isBehind = false
    /// Whether somebody is at the Mac. A window nobody looks at asks less often.
    @ObservationIgnored let here = Presence()
    /// Newest good read, kept out of what views observe.
    @ObservationIgnored public private(set) var lastGoodRead: Date?
    @ObservationIgnored private var revision: String?
    /// The pace of each account's limits as it was last asked for. The menu bar shows it while no window is open, and a plain reading has none.
    @ObservationIgnored private(set) var keptPaces: [String: (at: Date, paces: [LimitPace])] = [:]
    @ObservationIgnored private var paceAsked = Date.distantPast
    static let paceEvery: TimeInterval = 290, paceOldAfter: TimeInterval = 900
    /// Items of the row in the menu bar that have no room there now.
    public internal(set) var stripLeftOut = 0
    /// Recorded history by what was asked for. A week comes with fewer points than an hour, so one is never cut out of the other.
    private struct Span: Hashable { var prefix: String, seconds: Int }
    @ObservationIgnored private var kept: [Span: (from: Date, to: Date, series: [String: Series])] = [:]
    /// Lets go of it and of `series` once every window has been closed for this long. A window that opens before finds it as it was.
    static let keepsFor: TimeInterval = 60
    @ObservationIgnored private var letGo: Task<Void, Never>?
    @ObservationIgnored private var hasLetGo = false
    /// Goes up by one whenever something above changes, so a listener can tell a quiet read from a new picture.
    @ObservationIgnored public private(set) var changes = 0
    @ObservationIgnored private var pressure: DispatchSourceMemoryPressure?
    /// Called after each read, for the menu bar icon, the panel and notifications.
    @ObservationIgnored var onRefresh: (() -> Void)?

    public init(socket: String = Paths.socket.path) { self.socket = socket; isPreview = false }
    init(previewFleet: FleetSnapshot, series: [String: Series]) {
        socket = ""; isPreview = true; heard = previewFleet; fleet = previewFleet; self.series = series; connection = .live; readAt = Date(); lastGoodRead = Date()
    }

    // MARK: Keeping up

    /// Every 3 s while something is on screen, and less often while nobody is at the Mac. Otherwise there is no timer: the helper's own files say when to look again.
    public func start() {
        guard !isPreview, loop == nil else { return }
        loop = Task { [weak self] in
            var wasAway = false
            while !Task.isCancelled {
                if let self, refreshing == nil { isBehind = false }   // a read on its way began before the change
                let isAway = self.map { $0.viewers > 0 && $0.here.isAway } ?? false
                await self?.refresh()
                // While nobody was here the helper rested, and it only takes the second of two looks for somebody. So that one comes at once.
                if wasAway, !isAway { await self?.refresh() }
                wasAway = isAway
                guard let self, !Task.isCancelled else { return }
                await follow()
                if isBehind { continue }   // the helper's files changed while the answer was on its way
                if viewers > 0 {
                    await here.sleep(3, 0.3)     // never more often, also when the helper's files change every second
                    guard !Task.isCancelled, !isBehind else { continue }
                    if let longer = here.wait { await here.rest(longer - 3, as: Presence.picture) }    // the first movement, or a change the helper tells of, ends it
                    if !here.isAway { here.back() }                          // the pages, too, when only this loop saw it
                }
                else if watch != nil { loop = nil; return }
                else { try? await Task.sleep(for: .seconds(20), tolerance: .seconds(4)) }   // no helper folder to watch yet
            }
        }
    }
    public func stop() { loop?.cancel(); loop = nil; watch = nil; stopWatchingLayout() }
    /// The panel is a viewer but not a window, so opening it does not wake the pages of a window behind other things.
    public func viewerOpened(isPanel: Bool = false) {
        viewers += 1; letGo?.cancel(); hasLetGo = false
        if !isPanel { windows += 1; if !isWatched { isWatched = true } }
        if viewers == 1, !isPreview {
            catalogueWatch = CatalogueWatch(socket: socket) { [weak self] in self?.readLayoutWhileVisible() }
            if !isPanel { readLayoutWhileVisible() }  // the menu already asks on opening
        }
        restart()
    }
    private func readLayoutWhileVisible() {
        layoutRead?.cancel()
        layoutRead = Task { [weak self] in
            guard let self, viewers > 0, !Task.isCancelled else { return }
            await loadPanelLayout(); await readShown()
        }
    }
    private func stopWatchingLayout() {
        catalogueWatch = nil
        layoutRead?.cancel()
        layoutRead = nil
    }
    public func viewerClosed(isPanel: Bool = false) {
        if !isPanel { windows = max(0, windows - 1); if windows == 0, isWatched { isWatched = false } }
        viewers = max(0, viewers - 1); guard viewers == 0 else { return }
        stopWatchingLayout()
        letGo?.cancel()
        if !isPreview { letGo = Task { [weak self, sleep = here.sleep] in await sleep(Self.keepsFor, 6); if !Task.isCancelled { self?.forgetHistory() } } }
        if isBehind { restart() }   // something changed since the last look, and nobody would ask again
        else if watch != nil { loop?.cancel(); loop = nil }   // the helper's own files say when to look again, so nothing is read for nobody
    }
    private func restart() { guard !isPreview else { return }; loop?.cancel(); loop = nil; start() }
    private func follow() async {
        if watch == nil || watch?.isGone == true { watch = HelperWatch(socket: socket) { [weak self] in self?.nudged() } }
        if connection == .live { await watch?.followHelper() }
        if pressure == nil {
            pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            pressure?.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.forgetHistory() } }; pressure?.resume()
        }
    }
    /// Graph history can be read again. It goes a minute after the last window closed, and when macOS is short of memory and nobody is looking.
    /// The row in the menu bar needs none of it: the paces it shows are kept apart, in `keptPaces`.
    private func forgetHistory() { if viewers == 0 { hasLetGo = true; kept = [:]; if !series.isEmpty { series = [:] } } }
    /// How many recorded readings are kept, for the tests and the measurements.
    var keptReadings: Int { kept.values.reduce(0) { $0 + $1.series.values.reduce(0) { $0 + $1.points.count } } + series.values.reduce(0) { $0 + $1.points.count } }
    func nudged() { if loop == nil { start() } else { isBehind = true; here.changed() } }

    // MARK: Reads

    /// Asks for the whole picture now. Calls made during a read share that read.
    public func refresh() async {
        guard !isPreview else { return }
        if let refreshing { return await refreshing.value }
        here.next()
        let t = Task { await read(); refreshing = nil }   // free before anyone waiting carries on
        refreshing = t; await t.value
    }
    /// After a change. A read that was already on its way may hold the old picture, so it is waited for and then read again.
    func refreshAfterChange() async { if let older = refreshing { await older.value }; await refresh() }
    /// A press asks the helper once. It chooses which providers are due and
    /// honours their backoff. The follow-up snapshot alone determines connection.
    func refreshNow() async {
        guard !isPreview else { return }
        if let asking { return await asking.value }
        if let retry = usageRetry, retry.from.duration(to: .now) < retry.delay {
            usageRefreshNote = UsageRefresh.Result.waiting.words
            return
        }
        usageRetry = nil
        let before = UsageRefresh(fleet)
        isRefreshingUsage = true
        usageRefreshNote = nil
        let t = Task {
            defer { asking = nil; isRefreshingUsage = false }
            let outcome: Outcome
            do {
                let answer = try await ask("now", ["require_live": true], timeout: 30)
                outcome = answer.outcome
            } catch {
                if let seconds = (error as? Failure)?.retryAfter, seconds > 0 {
                    usageRetry = (.now, .seconds(seconds))
                }
                outcome = .notDone
            }
            // An ordinary read already in flight can predate the live reply.
            await refreshAfterChange()
            let result: UsageRefresh.Result
            if connection != .live { result = .failed }
            else if usageRetry != nil { result = .waiting }
            else { result = before.result(outcome, fleet: fleet) }
            usageRefreshNote = result.words
        }
        asking = t
        await t.value
    }

    private func read() async {
        do {
            // The pace of each limit costs the helper a look at the requests, so it is only asked for while somebody sees it. An older helper ignores the word.
            var ask: [String: JSONValue] = ["scope": "fleet", "since": .string(revision ?? "none")]; if viewers > 0 { ask["pace"] = true }
            if viewers == 0 || here.isAway { ask["background"] = true }   // so the helper may rest, as with nothing open
            // With nobody looking only the row in the menu bar needs it, if it shows a pace at all, and then every five minutes.
            if viewers == 0, Date().timeIntervalSince(paceAsked) > Self.paceEvery, panel.menuStrip.items.contains(where: { $0.kind == .pace }) { ask["pace"] = true; paceAsked = Date() }
            guard let new = try await typed(FleetReply.self, "snapshot", ask) else { throw Failure(.failed, say("AppModel.theHelperSentNo")) }
            guard new.fleet != nil || fleet != nil && new.revision != nil && new.revision == revision else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "No fleet and no matching revision")) }
            lastGoodRead = Date()   // only now: a reply that could not be read is not a good one
            if let f = new.fleet { keepPaces(of: shown.fleet(f), now: lastGoodRead!); heard = f; fleet = shown.fleet(f); revision = new.revision; readAt = lastGoodRead; here.isUnderWay = PanelRules.isUnderWay(f) }
            if isUnreadable { isUnreadable = false }
            if connection != .live { connection = .live }
        } catch {
            let down = Connection.down(Self.words(error)), bad = error is DecodingError
            if bad != isUnreadable { isUnreadable = bad }
            if here.isUnderWay, Date().timeIntervalSince(lastGoodRead ?? .distantPast) > Self.oldAfter { here.isUnderWay = false }   // too old to say that something goes on
            if connection != down { if readAt != lastGoodRead { readAt = lastGoodRead }; connection = down }
        }
        onRefresh?()
    }

    /// Call it before `fleet` changes. A limit that this reading shows in another period has no pace now, so with nobody looking the next reading asks for them, instead of after up to five minutes.
    func keepPaces(of new: FleetSnapshot, now: Date) {
        let old = Dictionary((fleet?.accounts ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for a in new.accounts where a.limits.state == .live {       // of one that does not answer the helper has only empty ones
            if let p = a.paces { keptPaces[a.id] = (now, p) }
            else if let k = keptPaces[a.id]?.paces, let o = old[a.id], k.contains(where: { Self.holds($0, o) && !Self.holds($0, a) }) { paceAsked = .distantPast }
        }
    }
    /// The kept paces that are still about the limits as they are known now. Nothing is thrown away here: a newer figure of the same period leaves a pace as it was, and so does a round without an answer.
    func paces(at now: Date) -> [String: [LimitPace]] {
        var out: [String: [LimitPace]] = [:]
        for a in fleet?.accounts ?? [] where a.limits.state == .live {
            guard let k = keptPaces[a.id], now.timeIntervalSince(k.at) < Self.paceOldAfter else { continue }
            let good = k.paces.filter { Self.holds($0, a) }
            out[a.id] = good.filter { p in p.cappedBy == nil || good.contains { $0.windowID == p.cappedBy } }
        }
        return out
    }
    /// Whether a pace was worked out for the period and the state its limit is in now: the same reset, used up or not as then, and no less used than at the reading it stands on.
    nonisolated static func holds(_ p: LimitPace, _ a: AccountUsage) -> Bool {
        guard let w = a.limits.value?.first(where: { $0.id == p.windowID }), let used = w.usedPercent, (used >= 100) == (p.code == .usedUp) else { return false }
        if let last = p.burn?.readings.last?.used, used + 1.5 < last { return false }
        guard let was = p.resetsAt, let ends = w.resetsAt else { return p.resetsAt == nil && w.resetsAt == nil }
        return abs(ends.timeIntervalSince(was)) < 600
    }

    /// Loads one series for the panel's graphs, or every one in a folder when `prefix` ends in a slash.
    public func loadSeries(prefix: String, hours: Double) async {
        guard !isPreview else { return }
        do { let new = try await history(prefix: prefix, from: Date().addingTimeInterval(-hours * 3600), to: Date()); if !Task.isCancelled, !hasLetGo { let new = new.filter { !$0.points.isEmpty }; if !new.isEmpty { series.merge(new.map { ($0.id, $0) }) { $1 } } } }
        catch let f as Failure where f.code == .notFound { return }   // nothing recorded yet
        catch { if case .live = connection { lastAnswer = Answer(req: "series", outcome: .notDone, text: say("AppModel.historyCouldNotBe", Self.words(error))) } }
    }

    /// Recorded history from `from` to `to`. Asking again for the same length of time reads only what is new.
    func history(prefix: String, from: Date, to: Date) async throws -> [Series] {
        let span = Span(prefix: prefix, seconds: Int(to.timeIntervalSince(from).rounded())), have = kept[span].flatMap { $0.from <= from.addingTimeInterval(1) && $0.to <= to ? $0 : nil }
        let start = have.map { max(from, $0.to.addingTimeInterval(-60)) } ?? from
        // One series is asked for by its name, which the helper finds at once. A folder of them has to be looked for.
        let what: (String, JSONValue) = prefix.hasSuffix("/") ? ("prefix", .string(prefix)) : ("names", .array([.string(prefix)]))
        guard let new = try await typed([Series].self, "series", [what.0: what.1, "from": Wire.value(start), "to": Wire.value(to)]) else { throw Failure(.failed, say("AppModel.theHelperSentNo2")) }
        try Task.checkCancellation()
        var all = have?.series ?? [:]
        for s in new { all[s.id] = Self.joined(have?.series[s.id], s, from: start) }
        for k in all.keys { all[k]!.points.removeAll { $0.at < from || $0.at > to } }
        if hasLetGo { return all.values.sorted { $0.id < $1.id } }       // an answer that came late is not kept for nobody
        if all.values.contains(where: { $0.points.count > 2000 }) { kept[span] = nil }   // too long: the next read asks for the short form again
        else { if kept.count > 24 { kept = [:] }; kept[span] = (from, to, all) }
        return all.values.sorted { $0.id < $1.id }
    }

    /// Read when the panel opens. An older helper has no catalogue, and then the built-in layout stays.
    public func loadPanelLayout() async {
        // A closed panel may have been waiting for approval. It must not supersede a newer layout read.
        guard !Task.isCancelled, !isPreview, !isArrangingPanel else { return }
        layoutVersion += 1
        let version = layoutVersion
        guard let p = try? await typed(PanelReply.self, "catalogue", ["action": "show", "section": "panel"])?.panel,
              !Task.isCancelled, version == layoutVersion, !isArrangingPanel, p != panel else { return }
        panel = p; onRefresh?()
    }
    // Keep a graph selection for All and one for each Mac, like the period on Overview.
    // Zero means Live. The historical span remains available to the drive graphs.
    @ObservationIgnored lazy var busyPeriods: [String: Double] = isPreview ? [:] :
        (UserDefaults.standard.dictionary(forKey: "macs.busy.periods") as? [String: Double] ?? [:])
    func rememberBusy(_ hours: Double, for key: String) {
        busyPeriods[key] = hours
        if !isPreview { UserDefaults.standard.set(busyPeriods, forKey: "macs.busy.periods") }
    }
    private(set) var liveWork: [String: LiveRoster.Work] = [:]
    var liveWindows: [String: LiveWindow] = [:] {
        didSet {
            let work = liveWindows.compactMapValues(LiveRoster.Work.init)
            if work != liveWork { liveWork = work }
        }
    }

    /// Separate from the fleet revision: no panel, history or dashboard rebuild per sample.
    /// The helper answers when there is something newer than `after`. Without one it gives what it has kept, at once.
    /// `isRested`: nobody asked for a while, so what it has kept is old, and it is to take or fetch a reading from now.
    func live(_ id: String, local: Bool, after: Double?, look: LiveLook = [], isRested: Bool = false) async throws -> LiveWindow {
        var args: [String: JSONValue] = isRested ? [:] : ["wait": .bool(after != nil)]
        if !local { args["on"] = .string(id) }
        args["after"] = after.map(JSONValue.number); for w in look.words { args[w] = true }
        let r = request("live", args), path = socket
        let reply = try await Transport(socket: path).asyncSend(r, as: LiveWindow.self, timeout: 9)
        if let e = reply.answer.error { throw e }
        guard let window = reply.data, window.mac == id, (2...8).contains(window.every), window.points.count <= LiveWindow.capacity else {
            throw Failure(.failed, DashWords.noReadingsSent)
        }
        return window
    }

    /// Live monitoring, one for the app. It asks for nothing until somebody starts it on its page.
    @ObservationIgnored lazy var watchBoard = WatchBoard(feed: isPreview ? nil : WatchFeed(self), defaults: isPreview ? nil : .standard)
    /// The next part of what Watch shows of a Mac. The helper answers when there is something new.
    func watch(_ id: String, _ args: [String: JSONValue]) async throws -> LiveWindow {
        let reply = try await Transport(socket: socket).asyncSend(request("live", args), as: LiveWindow.self, timeout: 9)
        if let e = reply.answer.error { throw e }
        guard let window = reply.data, window.mac == id, (2...8).contains(window.every), window.points.count <= LiveWindow.capacity else { throw Failure(.failed, DashWords.noReadingsSent) }
        return window
    }
    /// Nobody looks any more.
    func watchEnds(_ ask: WatchAsk) async { _ = try? await Transport(socket: socket).asyncSend(request("live", ask.stop), timeout: 3) }

    /// Today's tokens. Read when the panel opens with that line in it.
    public func loadToday() async {
        let q = shown.usage(UsageQuery(.today, compare: false)), asked = shown
        var args: [String: JSONValue] = ["range": .string(q.range.rawValue), "compare": .bool(q.compare), "zone": .string(TimeZone.current.identifier)]
        if let p = q.provider { args["provider"] = .string(p.rawValue) }; if let list = q.providers { args["providers"] = .array(list.map { .string($0.rawValue) }) }
        guard !isPreview, let r = try? await typed(UsageReport.self, "usage", args), !Task.isCancelled, asked == shown else { return }
        today = r; onRefresh?()
    }

    // MARK: Providers shown

    /// Settings has changed `accounts.shown`, or the helper's settings say so. Everything drawn follows at once, from what was already read.
    func show(_ next: ProvidersShown) {
        guard next != shown else { return }
        shown = next; if let heard { fleet = next.fleet(heard) }
        graph = nil       // the panel's charts were of other providers. They are asked for again as they are drawn
        // Today's figures were added up over other providers: asked for again at once, as the menu bar may show them.
        if today != nil, !isPreview { today = nil; Task { [weak self] in await self?.loadToday() } }
        onRefresh?()
    }
    /// The setting is read where the layout is, as the panel or a window opens, at most twice a minute. It is changed in Settings, which tells this model at once,
    /// or now and then by an agent. Never with the snapshot, which asks for nothing else.
    func readShown() async {
        guard !isPreview, !Task.isCancelled, Date().timeIntervalSince(shownAsked) > Self.shownEvery else { return }
        shownAsked = Date()
        guard let a = try? await ask("config", [:], timeout: 5), case .object(let c)? = a.data, !Task.isCancelled else { return }
        show(ProvidersShown(hidden: Set((c["hiddenProviders"]?.items ?? []).compactMap { $0.string.flatMap(Provider.init(rawValue:)) })))
    }
    static let shownEvery: TimeInterval = 30
    /// For pictures, which change `fleet` by hand: what is there now is what the helper sent, and these are hidden from it.
    func previewHides(_ hidden: Set<Provider>) { guard isPreview else { return }; heard = fleet; shown = .init(); show(.init(hidden: hidden)) }
    /// One read, decoded away from the main thread straight into `T`. Nil when the helper sent no data.
    func typed<T: Decodable & Sendable>(_: T.Type, _ verb: String, _ args: [String: JSONValue], timeout: TimeInterval = 12) async throws -> T? {
        let r = request(verb, args), path = socket
        let a = try await Self.offMain { try HelperClient.send(r, as: T.self, socket: path, timeout: timeout) }
        if let e = a.answer.error { throw e }
        if a.data == nil, let d = a.answer.data { return try await Self.offMain { try Wire.decode(T.self, from: d) } }   // throws the reason it could not be read
        return a.data
    }
    /// The same with the answer around it, for what a page has to say about it. `data` is nil when the helper sent none.
    func typedAnswer<T: Decodable & Sendable>(_: T.Type, _ verb: String, _ args: [String: JSONValue], timeout: TimeInterval = 20) async throws -> (answer: Answer, data: T?) {
        let a = try await Transport(socket: socket).asyncSend(request(verb, args), as: T.self, timeout: timeout)
        if let e = a.answer.error { throw e }
        if a.data == nil, let d = a.answer.data { return (a.answer, try await Self.offMain { try Wire.decode(T.self, from: d) }) }   // throws the reason it could not be read
        return a
    }
    func request(_ verb: String, _ args: [String: JSONValue]) -> Request { Request(verb: verb, args: args, caller: Caller(agent: "owner", pid: getpid(), proof: "owner", isApp: true)) }
    /// One read for the main window, which shows its own errors beside what they are about.
    func ask(_ verb: String, _ args: [String: JSONValue], timeout: TimeInterval = 20) async throws -> Answer {
        let r = request(verb, args), path = socket
        let a = try await Transport(socket: path).asyncSend(r, timeout: timeout)
        if let e = a.error { throw e }; return a
    }

    /// What was kept from before `from`, then what was just read. No sample is lost or counted twice where they meet.
    nonisolated static func joined(_ old: Series?, _ new: Series, from: Date) -> Series {
        guard let old else { return new }
        let first = new.points.first?.at ?? .distantFuture; var s = new; s.points = old.points.filter { $0.at < from && $0.at < first } + new.points; return s
    }

    // MARK: Acts

    /// Only for the run that presses every control (`--press`): what a press asked for. A made-up model sends nothing to any helper.
    public static var heard: ((_ verb: String, _ args: [String: JSONValue]) -> Void)?
    /// True with made-up data, after saying what would have been sent.
    func pretends(_ verb: String, _ args: [String: JSONValue] = [:]) -> Bool { if isPreview { Self.heard?(verb, args) }; return isPreview }

    /// Sends one verb as the owner's app. Throws `Failure` when the helper says no, so callers can show its message and fix.
    @discardableResult public func send(_ verb: String, _ args: [String: JSONValue] = [:]) async throws -> Answer {
        if pretends(verb, args) { return PreviewData.answer(verb, args) ?? Answer(req: "preview", text: "Preview only. Nothing was sent.") }
        let a = try await call(verb, args, timeout: Self.patience(verb))
        lastAnswer = a
        if !["snapshot", "series", "now", "show", "find", "runs", "week", "config", "fit", "usage"].contains(verb) { Task { await refreshAfterChange() } }
        return a
    }

    private func call(_ verb: String, _ args: [String: JSONValue], timeout: TimeInterval) async throws -> Answer {
        let a = try await reply(to: request(verb, args), timeout: timeout)
        if let e = a.error { lastAnswer = a; throw e }
        return a
    }
    /// When the panel opens and when the app comes back to the front, which is where the owner returns from Login Items.
    public func checkApproval() async {
        guard !isPreview, case .down = connection else { return }
        let needed = await askApproval(); if needed != needsApproval { needsApproval = needed; onRefresh?() }
    }
    static func patience(_ verb: String) -> TimeInterval { ["update", "sync", "backup", "storage-plan", "storage-move", "storage-delete-original", "peer-add", "peer-discover", "vpn", "vpn-import", "restore", "setup-set", "speed-test"].contains(verb) ? 180 : 20 }
    /// The whole answer, with what each Mac said even when none of them did it. A reply that is lost or broken leaves the change unknown, never undone.
    func reply(to r: Request, timeout: TimeInterval) async throws -> Answer {
        if pretends(r.verb, r.args) { return PreviewData.answer(r.verb, r.args) ?? Answer(req: "preview", text: "Preview only. Nothing was sent.") }
        let path = socket
        do { return try await Transport(socket: path).asyncSend(r, timeout: timeout) }
        catch is DecodingError { throw Failure(.unconfirmed, say("AppModel.theHelpersReplyWas"), fix: "MacAgentHelper show request \(r.id)", retry: "look_up_first") }
    }

    /// The socket client blocks, so it gets a real thread, not one of the few that Swift tasks share.
    nonisolated static func offMain<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await Transport.offMain(f)
    }
    /// An error in plain words, with its fix when it has one.
    public nonisolated static func words(_ e: Error) -> String {
        guard let f = e as? Failure else { return e.localizedDescription }
        return Beside.sentences([KeptSaid.words(f.message), f.fix])
    }
}
struct PanelReply: Decodable, Sendable { var panel: CataloguePanel? }
