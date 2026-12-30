import Foundation
import HelperCore

protocol StatusFetching: Sendable { func get(_ u: URL) async throws -> Data }
/// Reads one public summary. No cookies, no login, no identifier, no other site, 6 seconds and 256 KB at most.
/// It uses the Mac's own connection and is no part of the VPN rules.
struct StatusWeb: StatusFetching {
    static let seconds = 6.0
    var stub: [AnyClass]? = nil           // tests answer from memory
    var cap = StatusParser.cap
    func get(_ u: URL) async throws -> Data {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = Self.seconds; c.timeoutIntervalForResource = Self.seconds; c.urlCache = nil; c.urlCredentialStorage = nil; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.httpCookieAcceptPolicy = .never
        c.httpAdditionalHeaders = ["User-Agent": "status-check/1", "Accept": "application/json", "Accept-Language": "en"]; if let stub { c.protocolClasses = stub }
        let one = OneFetch(name: "The status page", cap: cap), s = URLSession(configuration: c, delegate: one, delegateQueue: nil), t = s.dataTask(with: URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData)); defer { s.finishTasksAndInvalidate() }
        let r = try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { one.start($0, t) } } onCancel: { one.cancel() }
        if case .new(let d, _) = r { return d }; throw Failure(.failed, "The status page gave no answer.")
    }
}

/// What each page last said, in memory only. Nothing is read unless it is asked to, one question at a time for each page.
actor ProviderPages {
    static let again: TimeInterval = 60         // a page that did not answer is left alone for a minute
    private let web: StatusFetching, clock: @Sendable () -> Date
    private var last: [String: (said: ProviderStatus, tried: Date)] = [:], asking: [String: Task<ProviderStatus, Never>] = [:]
    private var generation: UInt64 = 0
    init(web: StatusFetching = StatusWeb(), clock: @escaping @Sendable () -> Date = { Date() }) { self.web = web; self.clock = clock }

    /// Turning off status checks also retires reads that began before the switch.
    /// An old reply must not refill the cache, even after a quick off/on.
    func stop() {
        generation &+= 1
        for task in asking.values { task.cancel() }
        asking.removeAll(); last.removeAll()
    }
    func read(_ pages: [ProviderPage], asks: Bool, isOn: Bool) async -> [ProviderStatus] {
        func off() -> [ProviderStatus] { pages.map { var s = ProviderStatus($0); s.why = "off"; return s } }
        guard isOn else { stop(); return off() }
        let turn = generation
        if asks, !Task.isCancelled {
            // The app normally names one provider. Avoid a task group for that path.
            if pages.count == 1, let p = pages.first, p.isRead {
                await ask(p, turn: turn)
            } else if pages.count > 1 {
                await withTaskGroup(of: Void.self) { g in
                    var seen = Set<String>()
                    for p in pages where p.isRead && seen.insert(p.page).inserted {
                        g.addTask { await self.ask(p, turn: turn) }
                    }
                }
            }
        }
        return turn == generation ? pages.map(now) : off()
    }
    /// An answer counts for ten minutes. Older, or after a clock that was put back, it is not known.
    private func now(_ p: ProviderPage) -> ProviderStatus {
        guard p.isRead else { var s = ProviderStatus(p); s.why = "page"; return s }
        guard let l = last[p.page] else { return ProviderStatus(p) }
        guard isFresh(l.tried, ProviderStatus.holds) else {
            last[p.page] = nil
            return ProviderStatus(p)
        }
        var s = l.said; s.id = p.id; s.note = p.note; return s
    }
    private func isFresh(_ t: Date, _ s: TimeInterval) -> Bool { (0..<s).contains(clock().timeIntervalSince(t)) }
    private func ask(_ p: ProviderPage, turn: UInt64) async {
        guard turn == generation, !Task.isCancelled else { return }
        if let l = last[p.page], isFresh(l.tried, l.said.why == nil ? ProviderStatus.holds : Self.again) { return }      // by page: two products of one maker share it
        let t = asking[p.page] ?? Task { [web, clock] in
            var s = ProviderStatus(p); guard !Task.isCancelled, let u = p.feedURL, let d = try? await web.get(u), case let at = clock(), let r = StatusParser.read(d, at: at) else { s.why = "failed"; return s }
            s.state = r.state; s.incident = r.incident; s.title = r.title; s.at = at; return s
        }
        asking[p.page] = t
        let s = await t.value
        // A delayed waiter (or a clock change before it resumes) must not re-date a reading.
        guard generation == turn, asking[p.page] == t else { return }
        asking[p.page] = nil; last[p.page] = (s, s.at ?? clock())
    }
}

extension Router {
    /// Called every few minutes, with the prices. Nearly always there is nothing to do. Reads the public list of incidents of each page, and sends nothing about anybody.
    func checkOutagesIfDue(now: Date = Date()) async {
        guard await ctx.config.value.statusPages ?? true else { return }
        do {
            guard try await ctx.db.reading({ try Outages.isDue(now, $0) }) else { return }
            var said: [[ProviderOutage]?] = []
            for p in Outages.pages { said.append(await outages(p)) }
            let all = said; try await ctx.db.transaction { try Outages.save(all, now: now, $0) }
        } catch { await hub.log("outages", "Provider incidents could not be saved. \(((error as? Failure)?.message).map { Text.safe($0, max: 200) } ?? "The database did not take them.")") }
    }
    private func outages(_ p: ProviderPage) async -> [ProviderOutage]? {
        guard let u = p.pastURL, let d = try? await pastWeb.get(u) else { return nil }
        return Outages.read(d, provider: p.id)
    }
    /// {days, provider}. What the pages said, as they said it. Nothing is read from a page for it.
    func outages(_ args: Args) async throws -> Answer {
        let days = try args.num("days", accepting: { (1...3660).contains($0) }) ?? 30, now = Date(), from = now.addingTimeInterval(-days * 86400), who = try args.text("provider")
        if let who, !Outages.pages.contains(where: { $0.id == who }) { throw Failure(.notFound, "No incidents are kept for \(Say.quote(who, max: 30)).", fix: "Use \(Outages.pages.map(\.id).joined(separator: " or ")).") }
        let (found, isOn) = try await ctx.db.reading { try (Outages.list(from: from, to: now, $0), SavedPart.outages.isOn($0)) }
        guard let found else { return Answer(req: "", text: isOn ? "No status page was read yet." : "Provider outages are not saved on this Mac.", data: .object(["outages": .null, "from": Wire.value(from), "to": Wire.value(now)])) }
        let all = found.filter { who == nil || $0.provider == who }
        let lines = all.map { o in "\(Say.clock(o.from)) to \(o.until.map { Say.clock($0) } ?? "not over") · \(Brand[o.provider]?.title ?? o.provider) · \(o.impact) · \(Say.quote(o.title, max: 160))" + (o.parts.isEmpty ? "" : " · \(Say.quote(o.parts.joined(separator: ", "), max: 200))") }
        return Answer(req: "", text: all.isEmpty ? "No incidents in the last \(Say.n(Int(days), "day"))." : lines.joined(separator: "\n"), data: .object(["outages": Wire.value(all), "from": Wire.value(from), "to": Wire.value(now)]))
    }
}
