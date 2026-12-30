import Foundation
import HelperCore

/// Which models have been used lately. Read from the history now and then, so no answer waits for it.
actor ModelsInUse {
    private let history: HistoryService, macs: @Sendable () async -> [String: String], prices: @Sendable () async -> PriceBook?
    private(set) var cachedIDs: [String]?
    private var readAt = Date.distantPast, reading = false
    private let names: @Sendable (Date) async -> [String]?
    /// Why the list may be short: chats not counted yet, or a Mac not heard from. Empty when everything was counted.
    private(set) var gaps: [String] = []
    /// Use in the period that got no price, whether or not the model has one today.
    private(set) var unpriced: [UnpricedUse] = []
    init(_ h: HistoryService, macs: @escaping @Sendable () async -> [String: String] = { [:] }, prices: @escaping @Sendable () async -> PriceBook? = { nil }, names: @escaping @Sendable (Date) async -> [String]? = { _ in nil }) { history = h; self.macs = macs; self.prices = prices; self.names = names }
    /// What is known already, while a newer list is fetched behind it. Nil means not read yet, not that none are in use.
    /// Asked all day long, and only for the names. So they come from the hours that are added up already, and the report of a whole month is made only while there are none.
    func known() -> [String]? {
        if !reading, abs(Date().timeIntervalSince(readAt)) > 600 { reading = true; Task(executorPreference: Lanes.work) {
            if let n = await self.names(Date().addingTimeInterval(-30 * 86400)) { await self.took(n) } else { do { _ = try await self.fresh(unpriced: false) } catch { await self.failed() } }
        } }
        return cachedIDs
    }
    /// For tests: as if the clock had been moved.
    func age(by s: Double) { readAt.addTimeInterval(-s) }
    private func took(_ n: [String]) { cachedIDs = Array(Set(n)).sorted(); readAt = Date(); reading = false }
    /// nil: nothing is counted yet, or it could not be read.
    static func names(in db: Database, since: Date) async -> [String]? {
        let rows = try? await db.run("SELECT text FROM usage_name WHERE text<>'' AND id IN (SELECT DISTINCT model FROM usage_hour WHERE hour>=?)", [.int(Int64(since.timeIntervalSince1970))])
        return rows.flatMap { $0.isEmpty ? nil : $0.compactMap { $0["text"]?.string } }
    }
    private func failed() { reading = false; readAt = Date() }      // tried again in ten minutes; `catalogue check` says why it failed
    func fresh(unpriced wanted: Bool = true) async throws -> [String] { try await read(unpriced: wanted).ids }
    fileprivate func read(unpriced wanted: Bool) async throws -> (ids: [String], gaps: [String], use: [UnpricedUse]?) {
        let now = Date(); var all: [String] = [], short: [String] = []
        // The counter sums every request of the period, on every Mac. A list of runs stops at its longest page.
        if let u = history as? UsageCounting {
            let r = try await u.usage(UsageQuery(.days30, compare: false), prices: nil, macs: await macs(), now: now)
            // Without prices the hourly sums name every recorded id. No need to look up effort for each request.
            all = (r.rows.map(\.id) + r.unpricedModels).filter { !$0.isEmpty }
            if wanted {
                unpriced = if let p = await prices() { try await u.usage(UsageQuery(.days30, compare: false), prices: p, macs: [:], now: now).unpricedUse ?? [] } else { [] }
            }
            for m in r.coverage.macs {
                let t = Say.quote(m.title, max: 40)
                if m.state == .unknown { short.append("nothing has come from \(t) yet") } else if !m.covers(r.from) { short.append("chats on \(t) are still being counted") }
                else if m.state != .live { short.append("\(t) was last heard from \(m.to.map { Text.age(now.timeIntervalSince($0)) } ?? "at an unknown time")") }
                else if m.notRead > 0 { short.append("\(Say.n(m.notRead, "chat file")) on \(t) could not be read") }
            }
        } else {
            let runs = try await history.runs(from: now.addingTimeInterval(-30 * 86400), limit: 2000); all = runs.compactMap(\.model)
            if runs.count >= 2000 { short.append("only the latest 2000 runs were looked at") }
        }
        gaps = short; cachedIDs = Array(Set(all)).sorted(); readAt = Date(); reading = false; return (cachedIDs ?? [], short, wanted ? unpriced : nil)
    }
}

extension Router {
    /// One line for an agent, made of counts only. Never an alert for the owner.
    func catalogueNote() async -> String? {
        guard let used = await models.known() else { return nil }
        let s = await catalogue.value.staleness(inUse: used, confirmed: catalogue.auto.confirmed); guard s.needsLook else { return nil }
        let parts = [s.unknown.isEmpty ? nil : "\(Say.n(s.unknown.count, "model")) in use \(s.unknown.count == 1 ? "has" : "have") no price", s.old.isEmpty ? nil : "\(Say.n(s.old.count, "price")) last checked over 30 days ago", s.unsettled.isEmpty ? nil : "the public lists do not settle \(Say.n(s.unsettled.count, "price"))"].compactMap { $0 }
        return "Prices: \(parts.joined(separator: ", ")). Agents can fix this from the official page: run MacAgentHelper catalogue check."
    }

    func catalogue(_ args: Args, _ who: Who) async throws -> Answer {
        let action = try args.text("action") ?? "show"
        let allowed: Set<String> = switch action { case "show": ["action", "section"]; case "set": ["action", "entries", "source"]; case "undo": ["action", "id"]; case "auto": ["action", "value"]; default: ["action"] }
        if let k = args.keys.sorted().first(where: { !allowed.contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with catalogue \(Say.quote(action, max: 20)). The catalogue was not changed.", fix: "MacAgentHelper catalogue --help") }
        switch action {
        case "show": return try await showCatalogue(args.text("section"))
        case "check": return await checkCatalogue()
        case "history": return try await catalogueHistory()
        case "auto": return try await setAutoPrices(args, who)
        case "set":
            guard let v = args["entries"] else { throw Failure(.usage, "There were no entries. The catalogue was not changed.", fix: "MacAgentHelper catalogue --help") }
            var source: String?
            if let s = args["source"], s != .null { guard let t = s.string else { throw Failure(.usage, "source must be text. The catalogue was not changed.") }; source = t }
            guard let r = try await catalogue.set(v, source: source, by: Self.author(who), owner: who.owner) else { return Answer(req: "", text: "Nothing was different, so the catalogue was not changed.") }
            return await changed(r, who, "Saved")
        case "undo":
            let r = try await catalogue.undo(try Self.changeID(args["id"]), by: Self.author(who), owner: who.owner)
            return await changed(r, who, "Undid \(r.undoes ?? "the last change") and saved")
        default: throw Failure(.usage, "There is no catalogue action called \(Say.quote(action, max: 20)). The catalogue was not changed.", fix: "Use show, check, set, undo, history or auto.")
        }
    }
    func acceptPrice(_ args: Args, _ who: Who) async throws -> Answer {
        guard who.owner else { throw Failure(.ownerOnly, "Only the owner can accept a price. The catalogue was not changed.", fix: "Ask the owner to use the Mac Agent Helper app.") }
        return await changed(try await catalogue.accept(args.need("id", max: 40)), who, "Accepted")
    }
    /// Only a missing id means the latest change. A broken one must not undo something else.
    private static func changeID(_ v: JSONValue?) throws -> String? {
        guard let v else { return nil }
        guard let s = v.string, (1...40).contains(s.utf8.count), s.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }) else { throw Failure(.usage, "Invalid change ID. The catalogue was not changed.", fix: "Run MacAgentHelper catalogue history.") }
        return s
    }
    private static func author(_ who: Who) -> String { who.owner ? "owner" : who.agent }

    /// The log and the answer hold counts and our own ids: what an agent wrote is only in the catalogue itself.
    private func changed(_ r: CatalogueRevision, _ who: Who, _ did: String) async -> Answer {
        let n = Say.n(r.changes.count, "item"), c = await catalogue.value
        await hub.log("catalogue", "\(Say.tool(who.agent))\(who.viaPeer.map { " on \($0)" } ?? "") changed the catalogue (\(r.what), \(n)). Change \(r.id).")
        let touched = Set(r.changes.map(\.key)), waiting = c.models.filter { touched.contains("model:" + $0.id) }.flatMap(Self.waiting)
        var lines = ["\(did) \(n). Change \(r.id). The owner's other Macs get it at the next sync."]
        if !waiting.isEmpty { lines.append("\(Say.n(waiting.count, "price")) \(waiting.count == 1 ? "waits" : "wait") for the owner, and \(waiting.count == 1 ? "is" : "are") not used until accepted:"); lines += waiting }
        return Answer(req: "", outcome: waiting.isEmpty ? .complete : .partial, text: Say.fit(lines, tokens: 400, more: "MacAgentHelper catalogue check"), facts: [Fact(what: "catalogue", id: r.id, state: .live, ageSeconds: 0, src: "helper", values: ["items": .number(Double(r.changes.count)), "proposed": .number(Double(waiting.count))])], data: Wire.value(r), next: ["MacAgentHelper catalogue undo \(r.id)"])
    }
    private static func waiting(_ m: CatalogueModel) -> [String] {
        (m.proposed ?? []).map { p in "\(m.proposalID(p)) \(Say.quote(m.name)): \(CatalogueRules.words(p)). Now \(m.price(at: Date()).map(CatalogueRules.words) ?? "no price"). Read at \(Say.quote(p.source, max: 300))" }
    }

    private func showCatalogue(_ section: String?) async throws -> Answer {
        guard section == nil || ["models", "limits", "panel", "stale", "rates"].contains(section) else { throw Failure(.usage, "There is no section called \(Say.quote(section ?? "", max: 20)).", fix: "Use models, limits, panel, stale or rates.") }
        let c = await catalogue.value; var lines: [String] = [], data: [String: JSONValue] = [:]
        if section == nil || section == "models" { lines.append(await autoPriceWords()); data["auto"] = Wire.value(await catalogue.auto) }
        if section == nil || section == "panel" { lines.append("Panel, \(c.panel.size.rawValue): \(c.panel.sections.map(\.rawValue).joined(separator: ", "))."); data["panel"] = Wire.value(c.panel) }
        if section == nil || section == "limits" { lines += section == nil ? ["\(Say.n(c.limits.count, "limit title"))."] : c.limits.map { "\(Say.quote($0.limit)): \(Say.quote($0.title))" }; data["limits"] = Wire.value(c.limits) }
        if section == nil || section == "stale" { lines += staleWords(c, all: section != nil); data["stale"] = Wire.value(c.stale) }
        if section == nil || section == "models" {
            lines.append("\(Say.n(c.models.count, "model")). Prices are US dollars a million tokens.")
            lines += c.models.map { m in "\(Say.quote(m.id)) \(Say.quote(m.name)): \(m.price(at: Date()).map { CatalogueRules.words($0) + ", checked \($0.checked)" } ?? "no price now")" }; data["models"] = Wire.value(c.models)
        }
        if section == nil || section == "rates" {
            data["rates"] = Wire.value(c.rates)
            lines += section == nil ? ["\(Say.n(c.rates.count, "rate"))."] : c.rates.map { r in
                var figures = [("gain", r.gain), ("included", r.included), ("credits", r.credits)].compactMap { k, v in v.map { "\(k) \($0)" } }
                if let end = r.until { figures.append("until \(end.ISO8601Format())") }
                if r.off == true { figures.append("off") }
                return "\(Say.quote(r.id, max: 512)): \(figures.joined(separator: ", "))"
            }
        }
        if section == "rates" { return Answer(req: "", text: lines.joined(separator: "\n"), data: .object(data)) }
        return Answer(req: "", text: Say.fit(lines, tokens: 400, more: "Add --json for all of it."), data: .object(data))
    }
    private func checkCatalogue() async -> Answer {
        let c = await catalogue.value; var lines: [String] = [], used: [String] = [], gaps: [String] = [], use: [UnpricedUse]?, unread: String?
        do { (used, gaps, use) = try await models.read(unpriced: true) } catch { unread = "The chat history could not be read, so the models in use are not known: \(Text.safe((error as? Failure)?.message ?? "\(error)", max: 160))" }
        let s = c.staleness(inUse: used, confirmed: await catalogue.auto.confirmed), waiting = c.models.flatMap(Self.waiting)
        lines += [unread].compactMap { $0 }
        if !gaps.isEmpty { lines.append("A model may be missing from this check: \(gaps.prefix(3).joined(separator: ", "))\(gaps.count > 3 ? " and \(gaps.count - 3) more" : "").") }
        if !s.unknown.isEmpty { lines.append("In use with no price: " + s.unknown.prefix(12).map { Say.quote($0, max: 60) }.joined(separator: ", ") + (s.unknown.count > 12 ? " and \(s.unknown.count - 12) more." : ".")) }
        if !s.old.isEmpty { lines.append("Last checked over 30 days ago: " + s.old.prefix(12).map { Say.quote($0, max: 60) }.joined(separator: ", ") + (s.old.count > 12 ? " and \(s.old.count - 12) more." : ".")) }
        if !s.unsettled.isEmpty { lines.append("The public lists do not settle: " + s.unsettled.prefix(12).map { Say.quote($0, max: 60) }.joined(separator: ", ") + (s.unsettled.count > 12 ? " and \(s.unsettled.count - 12) more." : ". Their figures are below.")) }
        let past = (use ?? []).compactMap { Self.gap($0, c) }
        if !past.isEmpty { lines.append("\(s.needsLook ? "Some" : "Current prices checked. Some") earlier use has no price: " + past.prefix(8).joined(separator: "; ") + (past.count > 8 ? "; and \(past.count - 8) more." : ".")) }
        let own = Array(Set(used.filter { c.price(model: $0) == nil }.compactMap { Catalogue.unlisted[$0.lowercased()] })).sorted(); if !own.isEmpty { lines.append("No public price: \(own.joined(separator: ", ")). Their tokens are counted without a cost.") }
        if s.needsLook {
            lines.append("Read the official page, then use MacAgentHelper catalogue set. Leave out any price you cannot confirm there:")
            lines += Provider.allCases.map { "\($0.title): \(Catalogue.pricePage($0))" }
        }
        if !waiting.isEmpty { lines.append("Waiting for the owner (MacAgentHelper catalogue accept ID --owner):"); lines += waiting }
        lines += await catalogue.trouble.sorted { $0.key < $1.key }.map { ["file", "history", "lists"].contains($0.key) ? $0.value : "\(Say.quote($0.key, max: 40)): \($0.value)" }
        if lines.isEmpty { lines = [used.isEmpty ? "No models used in the last 30 days, and nothing is waiting." : "Every model used in the last 30 days has a price checked in that time. Nothing is waiting."] }
        let v: [String: JSONValue] = ["unknown": unread == nil ? .array(s.unknown.map { .string(Text.safe($0)) }) : .null, "old": unread == nil ? .array(s.old.map { .string(Text.safe($0)) }) : .null, "unsettled": unread == nil ? .array(s.unsettled.map { .string(Text.safe($0)) }) : .null, "gaps": .array(gaps.map { .string($0) }), "unpriced_use": Wire.value(use), "proposed": .number(Double(s.proposed)), "pages": .object(Dictionary(uniqueKeysWithValues: Provider.allCases.map { ($0.rawValue, .string(Catalogue.pricePage($0))) }))]
        return Answer(req: "", outcome: unread == nil && gaps.isEmpty ? .complete : .partial, text: Say.fit(lines, tokens: 500, more: "Add --json for all of it."), data: .object(v), next: s.needsLook ? ["MacAgentHelper catalogue --help"] : [])
    }
    /// What of a model's use has no price, for one that has a price today. The others are named as missing a price altogether.
    static func gap(_ u: UnpricedUse, _ c: Catalogue) -> String? {
        guard let p = c.price(model: u.model) else { return nil }; let name = Say.quote(c.title(model: u.model) ?? u.model, max: 60)
        if c.price(model: u.model, at: u.from) == nil { return "\(name) before \((c.model(u.model)?.prices.first ?? p).from)" }
        let words = u.kinds.map { switch $0 { case .newInput: "input"; case .output: "output"; case .cacheRead: "cache reads"; case .cacheWrite5m: u.provider == .codex ? "cache writes" : "5 min cache writes"; case .cacheWrite1h: "1 h cache writes" } }
        return "\(name) \(words.joined(separator: ", "))"
    }
    private func catalogueHistory() async throws -> Answer {
        let all = try await catalogue.history(), undone = CatalogueStore.undone(all)
        let lines = all.map { r in "\(r.id) \(Say.clock(r.at)) \(r.what == "sync" ? "from \(Say.quote(r.by, max: 40))" : "by \(Say.tool(r.by))"): \(r.what)\(r.undoes.map { " of \(Text.safe($0, max: 20))" } ?? ""), \(r.changes.prefix(3).map { Say.quote($0.key, max: 60) }.joined(separator: ", "))\(r.changes.count > 3 ? " and \(r.changes.count - 3) more" : "")\(undone.contains(r.id) ? " (undone)" : "")" }
        return Answer(req: "", text: Say.fit(lines.isEmpty ? ["The catalogue is as the app shipped it. No changes yet."] : lines, tokens: 400, more: "Add --json for the latest 50 in full."), data: Wire.value(Array(all.prefix(50))))
    }
}
