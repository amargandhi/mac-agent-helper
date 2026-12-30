import Foundation
import HelperCore

enum PriceReply: Sendable { case unchanged, new(Data, etag: String?) }
protocol PriceFetching: Sendable { func get(_ l: PriceList, etag: String?) async throws -> PriceReply }

/// Reads one of the two fixed addresses and nothing else. Sends no cookies, no login and nothing about the owner, the Mac or its models.
struct PriceWeb: PriceFetching {
    static let cap = 20_000_000, seconds = 20.0
    var stub: [AnyClass]? = nil           // tests answer from memory
    func get(_ l: PriceList, etag: String?) async throws -> PriceReply {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = Self.seconds; c.timeoutIntervalForResource = Self.seconds; c.urlCache = nil; c.urlCredentialStorage = nil; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.httpCookieAcceptPolicy = .never
        c.httpAdditionalHeaders = ["User-Agent": "price-check/1", "Accept": "application/json", "Accept-Language": "en"]; if let stub { c.protocolClasses = stub }
        var r = URLRequest(url: URL(string: l.address)!, cachePolicy: .reloadIgnoringLocalCacheData); if let etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let one = OneFetch(name: l.rawValue), s = URLSession(configuration: c, delegate: one, delegateQueue: nil), t = s.dataTask(with: r); defer { s.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { one.start($0, t) } } onCancel: { one.cancel() }
    }
    /// The same host over https, or nowhere.
    static func mayFollow(_ to: URL?, from: URL?) -> Bool { to?.scheme == "https" && to?.host() != nil && to?.host()?.lowercased() == from?.host()?.lowercased() && [nil, 443].contains(to?.port) && to?.user() == nil }
}
/// Its session calls it on one queue, one call at a time. The caller starts it and may give up at any moment, so those two and the end share a lock.
final class OneFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let name: String, cap: Int; private var body = Data(), refusal: Failure?, done: CheckedContinuation<PriceReply, Error>?, cancelled = false
    private let lock = NSLock()
    init(name: String, cap: Int = PriceWeb.cap) { self.name = name; self.cap = cap }
    /// Given up before it began: nothing is asked, and nobody is left waiting.
    func start(_ c: CheckedContinuation<PriceReply, Error>, _ t: URLSessionTask) {
        let late = lock.withLock { if !cancelled { done = c }; return cancelled }
        if late { t.cancel(); c.resume(throwing: CancellationError()) } else { t.resume() }
    }
    /// Whoever asked is let go at once, and the request ends at its next reply. It is not cancelled here: macOS then stops asking us about
    /// redirects, and one that arrives just at that moment is followed to any other site.
    func cancel() { let c = lock.withLock { cancelled = true; let c = done; done = nil; return c }; c?.resume(throwing: CancellationError()) }
    private var given: Bool { lock.withLock { cancelled } }
    private func no(_ s: String) -> Failure { Failure(.failed, "\(name) \(s)") }

    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest n: URLRequest, completionHandler go: @escaping (URLRequest?) -> Void) {
        if !given, PriceWeb.mayFollow(n.url, from: task.originalRequest?.url) { return go(n) }
        refusal = no("tried to send the check to another site."); go(nil); task.cancel()          // refused first, then ended
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler go: @escaping (URLSession.ResponseDisposition) -> Void) {
        if refusal == nil, r.expectedContentLength > Int64(cap) { refusal = no("sent more than \(Text.bytes(Int64(cap))).") }
        go(refusal == nil && !given ? .allow : .cancel)
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) {
        if given { return dataTask.cancel() }; guard refusal == nil else { return }
        if body.count + d.count > cap { refusal = no("sent more than \(Text.bytes(Int64(cap)))."); body = Data(); dataTask.cancel() } else { body.append(d) }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        guard let c = lock.withLock({ let c = done; done = nil; return c }) else { return }
        if let refusal { return c.resume(throwing: refusal) }
        if let e { return c.resume(throwing: (e as? URLError)?.code == .cancelled ? CancellationError() : no("did not answer: \(Text.safe(e.localizedDescription, max: 120))")) }
        guard let r = task.response as? HTTPURLResponse else { return c.resume(throwing: no("did not answer.")) }
        switch r.statusCode {
        case 200: c.resume(returning: .new(body, etag: r.value(forHTTPHeaderField: "ETag").flatMap { $0.utf8.count <= 200 ? $0 : nil }))
        case 304: c.resume(returning: .unchanged)
        default: c.resume(throwing: no("answered with error \(r.statusCode)."))
        }
    }
}

/// Turns each list's own shape into ours. A row that cannot be read is left out. Only the three price lists we keep are looked at.
enum PriceParser {
    static func parse(_ l: PriceList, _ d: Data) throws -> [String: ListFigure] {
        let out: [String: ListFigure]
        do {
            switch l {
            case .litellm: out = Dictionary(try JSONDecoder().decode([String: LiteRow].self, from: d).compactMap { k, r in r.key(k).flatMap { k in r.figure.map { (k, $0) } } }, uniquingKeysWith: { a, _ in a })
            case .modelsDev: out = try JSONDecoder().decode(DevFile.self, from: d).figures
            }
        } catch { throw Failure(.failed, "\(l.rawValue) sent something that is not a price list.") }
        guard !out.isEmpty else { throw Failure(.failed, "\(l.rawValue) sent a list without Claude, OpenAI or Google in it.") }
        return out
    }
    /// US dollars per million, worked out in decimal so 4e-06 is exactly 4. Zero, negative and missing all mean not known.
    static func dollars(_ d: Decimal?, perToken: Bool = false) -> Double? {
        guard var x = d, x.isFinite, x > 0 else { return nil }
        if perToken { x *= 1_000_000 }
        var r = Decimal(); NSDecimalRound(&r, &x, 9, .plain)              // drops the tail left by a list that was itself written from floating point
        return r > 0 ? Double(r.description) : nil
    }
    static func key(_ p: Provider, _ id: String) -> String? { let id = id.lowercased(); return id.isEmpty || id.utf8.count > 80 || id.contains("/") ? nil : PriceReading.key(p, id) }
    /// OpenAI's cache writes last 30 minutes or 12 hours, so they are not our 5 minutes and 1 hour.
    static func rates(_ p: Provider, _ i: Double?, _ o: Double?, _ read: Double?, _ write: Double?, _ hour: Double? = nil) -> TokenRates? { i.flatMap { i in o.map { TokenRates(i, $0, read, p == .codex ? nil : write, p == .codex ? nil : hour) } } }
}
private struct Name: CodingKey { var stringValue: String; var intValue: Int? { nil }; init(stringValue s: String) { stringValue = s }; init?(intValue: Int) { nil } }

private struct LiteRow: Decodable {
    var provider: Provider?, figure: ListFigure?
    func key(_ k: String) -> String? {
        guard let provider else { return nil }
        if provider == .antigravity { return k.hasPrefix("gemini/") ? PriceParser.key(provider, String(k.dropFirst(7))) : nil }
        return PriceParser.key(provider, k)
    }
    init(from d: Decoder) throws {
        guard let c = try? d.container(keyedBy: Name.self), let whose = try? c.decode(String.self, forKey: Name(stringValue: "litellm_provider")), let p = ["anthropic": Provider.claude, "openai": .codex, "gemini": .antigravity][whose],
              let mode = try? c.decode(String.self, forKey: Name(stringValue: "mode")), mode == "chat" || mode == "responses" else { return }
        func money(_ k: String) -> Double? { PriceParser.dollars(try? c.decodeIfPresent(Decimal.self, forKey: Name(stringValue: k)), perToken: true) }
        func rates(_ end: String) -> TokenRates? { PriceParser.rates(p, money("input_cost_per_token" + end), money("output_cost_per_token" + end), money("cache_read_input_token_cost" + end), money("cache_creation_input_token_cost" + end), money("cache_creation_input_token_cost_above_1hr" + end)) }
        guard let base = rates("") else { return }
        let steps = c.allKeys.compactMap { k in k.stringValue.hasPrefix("input_cost_per_token_above_") && k.stringValue.hasSuffix("k_tokens") ? Int(k.stringValue.dropFirst(27).dropLast(8)) : nil }
        var above: LongRates?
        if let n = steps.first { guard steps.count == 1, (1...100_000).contains(n), let r = rates("_above_\(n)k_tokens") else { return }; above = LongRates(tokens: n * 1000, rates: r) }   // more steps than we can hold: not used at all
        provider = p; figure = ListFigure(base, above: above)
    }
}
private struct DevFile: Decodable {
    var figures: [String: ListFigure] = [:]
    private struct Whose: Decodable { var models: [String: Row] }
    private struct Row: Decodable {
        var name: String?, cost: Cost?
        enum CodingKeys: CodingKey { case name, cost }
        init(from d: Decoder) throws { guard let c = try? d.container(keyedBy: CodingKeys.self) else { return }; name = try? c.decodeIfPresent(String.self, forKey: .name); cost = try? c.decodeIfPresent(Cost.self, forKey: .cost) }
    }
    private struct Cost: Decodable {
        struct Tier: Decodable { var type: String; var size: Int? }
        struct Step: Decodable { var input: Decimal?, output: Decimal?, cache_read: Decimal?, cache_write: Decimal?, tier: Tier? }
        var input: Decimal?, output: Decimal?, cache_read: Decimal?, cache_write: Decimal?, tiers: [Step]?, context_over_200k: Step?
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Name.self)
        for (k, p) in [("anthropic", Provider.claude), ("openai", .codex), ("google", .antigravity)] {
            guard let w = try? c.decode(Whose.self, forKey: Name(stringValue: k)) else { continue }
            func rates(_ i: Decimal?, _ o: Decimal?, _ r: Decimal?, _ x: Decimal?) -> TokenRates? { PriceParser.rates(p, PriceParser.dollars(i), PriceParser.dollars(o), PriceParser.dollars(r), PriceParser.dollars(x)) }
            for (id, m) in w.models {
                guard let key = PriceParser.key(p, id), let x = m.cost, let base = rates(x.input, x.output, x.cache_read, x.cache_write) else { continue }
                var above: LongRates?
                if let t = x.tiers, !t.isEmpty {
                    guard t.count == 1, t[0].tier?.type == "context", let n = t[0].tier?.size, let r = rates(t[0].input, t[0].output, t[0].cache_read, t[0].cache_write) else { continue }
                    above = LongRates(tokens: n, rates: r)
                } else if let s = x.context_over_200k { guard let r = rates(s.input, s.output, s.cache_read, s.cache_write) else { continue }; above = LongRates(tokens: 200_000, rates: r) }
                figures[key] = ListFigure(base, above: above, name: m.name.map { Text.safe($0) })
            }
        }
    }
}

/// Keeps what each list last said, so an unchanged list is not sent again and a change can be told from an old difference.
/// The cache also holds local model IDs and retry times. Keep it private.
actor PriceLists: CatalogueSource {
    private struct Kept: Codable { var etag: String?, figures: [String: ListFigure] }
    private struct State: Codable { var litellm: Kept?, modelsDev: Kept?, tried: [String: Date] = [:], failures = 0, next: Date?, failedAt: Date?, why: String? }
    private let file: URL, web: PriceFetching
    private var busy = false, unsaved = false
    /// Read when it is first needed, not before the helper can answer. With the check off it is never read.
    private lazy var state: State = {
        guard let h = try? FileHandle(forReadingFrom: file) else { return State() }; defer { try? h.close() }
        guard let d = try? h.read(upToCount: 5_000_001), d.count <= 5_000_000 else { return State() }
        return (try? Wire.decoder().decode(State.self, from: d)) ?? State()
    }()
    init(folder: URL, web: PriceFetching) { file = folder.appending(path: "catalogue-lists.json"); self.web = web }
    static let day = 86_400.0, again = 6 * 3600.0, slack = 3 * 3600.0

    /// Daily, unless another Mac did it; that Mac also gets three hours' start next time. Once more when a model in use has no price,
    /// on the Mac that last checked: only it knows when each model was looked for.
    func due(now: Date, last: Date?, mine: Bool, unknown: [String], interval: Double = PriceLists.day) -> Bool {
        if busy { return false }
        if let n = state.next, now < n, n.timeIntervalSince(now) <= Self.day { return false }
        guard let last, now >= last else { return true }
        if now.timeIntervalSince(last) >= max(Self.day, interval) + (mine ? 0 : Self.slack) { return true }
        return interval <= Self.day && mine && unknown.contains { m in state.tried[m].map { now.timeIntervalSince($0) >= Self.again || now < $0 } ?? true }
    }
    func begin() -> Bool { if busy { return false }; busy = true; return true }
    func end() { busy = false }

    func read(now: Date) async throws -> PriceReading {
        let old = state
        let x = await fetch(.litellm, old.litellm, now); let y = await fetch(.modelsDev, old.modelsDev, now)
        // Keep a new list before reporting failure of the other one. A 304 reuses the entire saved entry.
        if case .success((let k, true)) = x { state.litellm = k; unsaved = true }
        if case .success((let k, true)) = y { state.modelsDev = k; unsaved = true }
        if unsaved { try save() }
        let (l, m) = (try x.get(), try y.get())
        if !l.downloaded && !m.downloaded {
            // Repair a missing or exposed cache even when neither list needs replacing.
            let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
            if attrs?[.type] as? FileAttributeType != .typeRegular || attrs?[.posixPermissions] as? Int != 0o600 { try save() }
        }
        return PriceReading(litellm: l.list.figures, modelsDev: m.list.figures)
    }
    private nonisolated func fetch(_ l: PriceList, _ old: Kept?, _ now: Date) async -> Result<(list: Kept, downloaded: Bool), Error> {
        do {
            switch try await web.get(l, etag: old?.etag) {
            case .unchanged: guard let old else { throw Failure(.failed, "\(l.rawValue) sent no list.") }; return .success((old, false))
            case .new(let d, let etag):
                guard d.count <= PriceWeb.cap else { throw Failure(.failed, "\(l.rawValue) sent more than 20 MB.") }
                var f = try autoreleasepool { try PriceParser.parse(l, d) }
                for (k, was) in old?.figures ?? [:] { if let new = f[k] { f[k]!.changed = new.same(was) ? was.changed : Day(now) } }
                return .success((Kept(etag: etag, figures: f), true))
            }
        } catch { return .failure(error) }
    }
    func worked(unknown: [String], now: Date) throws {
        // A model that is not in this count may be in the next, so its time is kept until it runs out.
        let tried = state.tried.filter { (0..<Self.again).contains(now.timeIntervalSince($0.value)) }.merging(unknown.map { ($0, now) }) { _, b in b }
        guard unsaved || state.tried != tried || state.failures != 0 || state.next != nil || state.failedAt != nil || state.why != nil else { return }
        state.failures = 0; state.next = nil; state.failedAt = nil; state.why = nil; state.tried = tried
        try save()
    }
    /// After an hour, then two, four and so on, up to a day. True the first time, so it is said once.
    func failed(_ e: Error, now: Date) throws -> Bool {
        state.failures += 1; state.failedAt = now; state.why = Text.safe((e as? Failure)?.message ?? "\(e)", max: 160)
        state.next = now.addingTimeInterval(min(Self.day, 3600 * pow(2, Double(min(state.failures, 10) - 1)))); try save(); return state.failures == 1
    }
    func trouble() -> (at: Date, why: String, next: Date)? { if let a = state.failedAt, let w = state.why, let n = state.next { (a, w, n) } else { nil } }
    private func save() throws {
        unsaved = true
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Wire.encoder().encode(state).write(to: file, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        unsaved = false
    }
}

extension Router {
    private static let plainNumber = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...6))
    /// Called every few minutes; nearly always decides there is nothing to do.
    func checkPricesIfDue(now: Date = Date()) async {
        let auto = await catalogue.auto; guard await catalogue.checksPrices else { return }      // off, or a catalogue that cannot be saved: nothing is fetched for it
        // A due check reads the IDs itself. Do not launch a second background read on a cold start.
        var used = await models.cachedIDs ?? []
        let interval = await ctx.config.value.interval(.prices)
        guard await prices.due(now: now, last: auto.at, mine: auto.mac == hub.macID, unknown: catalogue.value.unknownModels(in: used, at: now), interval: Double(interval)) else {
            _ = await models.known()
            return
        }
        guard await prices.begin() else { return }
        // Only catalogue check needs the priced report. If history fails, still check the models we know.
        do { used = try await models.fresh(unpriced: false) } catch { used = await models.known() ?? used }
        do {
            let done = try await catalogue.take(prices.read(now: now), used: used, mac: hub.macID, now: now)
            try await prices.worked(unknown: catalogue.value.unknownModels(in: used, at: now), now: now)
            for t in done {
                // The change's id comes first, because the log keeps 160 characters. Dollars are written as they are in the catalogue.
                let p = t.price.map { "is now $\($0.rates.input.formatted(Self.plainNumber)) in, $\($0.rates.output.formatted(Self.plainNumber)) out from \($0.from), as on both public lists" } ?? "has different prices waiting; the one in use stays"
                await hub.log("catalogue", "Change \(t.revision.id) by the automatic price check: \(Say.quote(t.id)) \(p).")
            }
        } catch {
            let first = (try? await prices.failed(error, now: now)) ?? true
            if first { await hub.log("catalogue", "The automatic price check did not finish. It will try again later. \(Text.safe((error as? Failure)?.message ?? "\(error)", max: 80))") }
        }
        await prices.end()
    }

    func setAutoPrices(_ args: Args, _ who: Who) async throws -> Answer {
        guard let v = try args.text("value"), v == "on" || v == "off" else { throw Failure(.usage, "Use on or off. Nothing was changed.", fix: "MacAgentHelper catalogue auto on|off --owner") }
        try await catalogue.setAuto(v == "on"); await hub.log("catalogue", "\(Say.tool(who.author)) turned the automatic price check \(v).")
        return Answer(req: "", text: v == "on" ? "The automatic price check is on. It reads two public price lists once a day, and again when a model in use has no price." : "The automatic price check is off on all the owner's Macs from the next sync. The prices we have are kept.")
    }
    /// What `catalogue show` says about it.
    func autoPriceWords(now: Date = Date()) async -> String {
        let a = await catalogue.auto; guard a.on else { return "Automatic price check: off." }
        var s = "Automatic price check: on. "
        if let t = a.at {
            let peers = await ctx.config.value.peers, by = a.mac == hub.macID ? "" : " on " + Say.quote(peers.first { $0.id == a.mac }?.title ?? a.mac ?? "another Mac", max: 40)
            s += "Last checked \(Say.clock(t, now: now))\(by): \(a.changed == 0 ? "no price changed" : "\(Say.n(a.changed, "price")) changed"), \(a.waiting == 0 ? "nothing waiting" : "\(Say.n(a.waiting, "model")) waiting (MacAgentHelper catalogue check)")."
        } else { s += "Not checked yet." }
        if let f = await prices.trouble() { s += " The try at \(Say.clock(f.at, now: now)) failed: \(f.why) Next try after \(Say.clock(f.next, now: now))." }
        return s
    }
}
