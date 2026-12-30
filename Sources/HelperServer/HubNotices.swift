import Foundation
import HelperCore

// Feeds `NoticeWatch` with the readings of the rounds the helper makes anyway. Nothing here asks a disk, a provider or another Mac for anything,
// and there is no timer: the icon signal, which knows when it can change next, also says when a notice is ready.
extension Hub {
    static let noticeKey = "notices.watch"
    static func keptNotices(_ db: Database) async throws -> NoticeWatch.Book { try await db.get(noticeKey).flatMap { try? Wire.decoder().decode(NoticeWatch.Book.self, from: Data($0.utf8)) } ?? .init() }

    private var isWanted: Bool { let c = currentConfig(); return c.notify || c.noticeChoice.awake }
    /// The desks of the Macs that answer now.
    private var desks: [NeedDesk] { livePeers.filter { !isStranger($0.id) }.compactMap(\.desk) }
    func dueNotices(at now: Date = Date()) -> [Notice] { guard isWanted else { return [] }; let c = currentConfig(); return noticeWatch.due(me: needDesk(), others: desks, choice: c.noticeChoice, at: now) }

    /// One reading more. Written down only when what has to be remembered has changed, and passed on only when what is due has.
    func noticed(_ f: (inout NoticeWatch) -> Void) async {
        let was = noticeWatch.book; if isWanted { f(&noticeWatch) } else if was.isBusy { noticeWatch.rest() }
        let ids = dueNotices().map(\.id); if ids != noticeDue || noticeWatch.book.list != was.list { noticeDue = ids; changes.bump(.needs) }
        if noticeWatch.book != was { await keepNotices() }
    }
    @discardableResult private func keepNotices() async -> Bool { let json = String(decoding: Wire.bytes(noticeWatch.book), as: UTF8.self); return await db("the notices") { try await $0.set(Self.noticeKey, json) } }

    // MARK: What was read
    func noticeAgents(complete: Bool) async {
        guard isWanted || noticeWatch.book.isBusy, let v = agents.value else { return }
        var ended: [NoticeWatch.Ended] = []; await noticed { ended = $0.look(agents: v, complete: complete, at: Date()) }
        let me = needDesk(), teller = me.receives ? currentConfig().noticeChoice.kinds.contains(.finished) : desks.contains { $0.source == me.sendsTo && $0.kinds?.contains(NoticeKind.finished.rawValue) == true }
        if teller { for e in ended where e.minutes >= 1 { Task(executorPreference: Lanes.work) { [weak self] in await self?.tellEnd(of: e) } } }
    }
    /// How it ended stands in the chat's own record, a little later than the work. Without an answer it only stopped.
    func tellEnd(of e: NoticeWatch.Ended) async {
        var stop: RunStop?
        if let p = Provider(rawValue: e.tool), let h = runFacts {
            for pause in [0.0, 20, 45] {
                if pause > 0 { try? await Task.sleep(for: .seconds(pause), tolerance: .seconds(5)) }
                // What it wrote last may still wait to be counted, for up to a minute while nobody looks.
                if let w = h as? any ChatWatching { _ = try? await within(1) { await w.readWaiting(isOnShow: false) } }
                let now = Date(); var q = RunQuery(from: e.from - 60, to: now + 1, limit: 60); q.provider = p.rawValue; let asked = q
                if let runs = try? await within(9, { try await h.runFacts(asked).runs }) { stop = NoticeWatch.stop(of: e, in: runs, at: now) }; if stop != nil { break }
            }
        }
        let how = stop ?? .unknown, from = needDesk().source; await noticed { $0.add(e, stop: how, source: from, at: Date()) }
    }
    func noticeAccounts() async { let all = mergedAccounts(); await noticed { $0.look(accounts: all, at: Date()) } }
    func noticeDrives(_ all: [DriveInfo]) async {
        guard isWanted else { return }; let c = currentConfig(), plan = (try? await setupStore.choices()).map(HistoryPlan.init)
        let place = plan?.chosen == true ? (plan!.on ? plan!.drive : nil) : c.backupEnabled ? c.libraryRootID : nil, root = place.flatMap { p in c.roots.first { $0.id == p } }, from = needDesk().source
        await noticed { $0.look(chatDrive: root?.kind == .local ? nil : root?.driveID, in: all, source: from, at: Date()) }
    }
    func noticeMacs() async { let all = (peers.value ?? []).filter { !isStranger($0.id) }, isOnline = network.value?.online != false; await noticed { $0.look(macs: all, isOnline: isOnline, at: Date()) } }
    func noticePause() async { let i = awake.value?.report?.interruption, from = needDesk().source; await noticed { $0.look(interruption: i, source: from) } }
    func noticeProvider(_ s: ProviderStatus) async {
        guard s.state != .unknown else { return }; let from = needDesk().source
        await noticed { $0.look(provider: s.id, incident: s.state == .incident ? s.incident ?? "now" : nil, source: from, at: Date()) }
    }

    // MARK: What is told
    /// For the icon signal: the ids once they are ready, or when they will be.
    func noticeSignal() -> (ids: [String]?, at: Date?) {
        let now = Date(), due = dueNotices(at: now); guard let t = noticeWatch.ready(due, at: now) else { return (nil, nil) }
        return t <= now ? (due.map(\.id).sorted(), nil) : (nil, t)
    }
    /// They are told from here on, whatever becomes of them on the screen. Nothing is handed out that could not be written down.
    func takeNotices(early: Bool) async -> [NoticeGroup] {
        let now = Date(), was = noticeWatch, out = noticeWatch.take(dueNotices(at: now), early: early, sound: currentConfig().notifySound ?? false, at: now); guard !out.isEmpty else { return [] }
        guard await keepNotices() else { noticeWatch = was; return [] }
        noticeDue = dueNotices().map(\.id); changes.bump(.needs); return out
    }
    func seeNotices() async { let now = Date(), due = dueNotices(at: now).filter { $0.known != .awake }; guard !due.isEmpty else { return }; await noticed { $0.seen(due, at: now) } }
}

extension Router {
    static let noticeActs: Set = ["due", "take", "seen"]
    /// Docs: CONTRACT.md, Notices. `due` reads, `take` hands them out once, `seen` says that the owner is looking at a window that shows it all.
    func noticeAct(_ action: String, _ args: Args) async throws -> Answer {
        switch action {
        case "due": let now = Date(); return Answer(req: "", text: "Due.", data: .object(["notices": Wire.value(await hub.dueNotices(at: now)), "ready": .bool(await hub.noticeSignal().ids != nil)]))
        case "seen": await hub.seeNotices(); return Answer(req: "", text: "Kept.", data: .object(["groups": .array([])]))
        default: return Answer(req: "", text: "Taken.", data: .object(["groups": Wire.value(await hub.takeNotices(early: try args.flag("early") ?? false))]))
        }
    }
    /// What a maker's page says about its service. Asks the page only with `look`, which is the owner opening a menu or a page, and only when the last answer is over ten minutes old.
    func providerStatus(_ args: Args, _ who: Who) async throws -> Answer {
        let isOn = await ctx.config.value.statusPages ?? true, look = try args.flag("look") ?? false
        if look, !who.app { throw Failure(.ownerOnly, "Only the app asks a status page. Nothing was read.") }
        var pages = ProviderPage.all
        if let id = try args.text("provider") { guard let p = ProviderPage.byID[id] else { throw Failure(.notFound, "No status page is known for \(Say.quote(id, max: 30)).") }; pages = [p] }
        else if look { pages = Provider.allCases.compactMap { ProviderPage.byID[$0.rawValue] } }
        let all = await statusPages.read(pages, asks: look && isOn, isOn: isOn)
        if look, isOn { for s in all { await hub.noticeProvider(s) } }
        return Answer(req: "", text: all.map { "\(Brand[$0.id]?.title ?? $0.id): \($0.state.rawValue). \($0.page)" }.joined(separator: "\n"), data: .object(["providers": Wire.value(all)]))
    }
}
