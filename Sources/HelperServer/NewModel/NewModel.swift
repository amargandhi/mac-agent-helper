import Foundation
import HelperCore

/// `MacAgentHelper setup scan`, `MacAgentHelper changes` and `MacAgentHelper switch`. They read and propose; none of them edits a file or runs a tool.
extension Router {
    // MARK: Scan
    /// What a review is about. The folder is a path as text, or an object that also names the product, the two models and how wide to look.
    /// An older helper refuses the object, so nothing in it can be quietly ignored.
    struct Review: Sendable, Equatable { var folder: String?, shared = false, product: ToolProduct?, from: String?, to: String?, local = false }
    static func review(_ args: Args) throws -> Review {
        var r = Review(); guard let v = args["folder"] else { return r }
        func no(_ why: String) -> Failure { Failure(.usage, "\(why) Nothing was read.", fix: "MacAgentHelper switch --help") }
        func path(_ v: JSONValue?) throws -> String {
            let s = try ["folder": v ?? .null].exact("folder"); guard !s.allSatisfy(\.isWhitespace) else { throw no("The folder has no name.") }; return s
        }
        guard case .object(let o) = v else { r.folder = try path(v); return r }
        if let k = o.keys.sorted().first(where: { !["path", "product", "from_model", "to_model", "include_shared", "local"].contains($0) }) { throw no("A review has nothing called \(Say.quote(k, max: 30)).") }
        if let p = o["path"], p != .null { r.folder = try path(p) }
        r.shared = try o.flag("include_shared") ?? false; r.local = try o.flag("local") ?? false
        if let p = try o.text("product", max: 30) { guard let known = ToolProduct(rawValue: p) else { throw no("There is no product called \(Say.quote(p, max: 30)). Use \(ToolProduct.allCases.map(\.rawValue).joined(separator: ", ")).") }; r.product = known }
        func model(_ k: String) throws -> String? { try o.text(k, max: 80).map { m in guard SetupScan.isWord(m) else { throw no("\(k) must be a model id, such as claude-opus-5-6.") }; return m.lowercased() } }
        r.from = try model("from_model"); r.to = try model("to_model")
        for m in [r.from, r.to].compactMap({ $0 }) {
            let maker: Provider? = m.hasPrefix("claude-") ? .claude : m.hasPrefix("gpt-") ? .codex : m.hasPrefix("gemini-") ? .antigravity : nil
            // Antigravity runs other makers' models too, so only a plain mismatch is refused.
            if let maker, let p = r.product, p != .antigravity, p.provider != maker { throw no("\(p.title) does not run \(Say.quote(m, max: 60)).") }
        }
        return r
    }

    func setupScan(_ args: Args, in places: SetupPlaces = .real) async throws -> Answer {
        let ask = try Self.review(args), all = try args.flag("all") ?? false, full = try args.flag("full") ?? false, r = try await scanned(ask, places)
        let lines = all ? Self.everything(r) : Self.summary(r)
        var data = Wire.value(r); if !full, !all, case .object(var o) = data { o["findings"] = Wire.value(Self.top(r, 5)); data = .object(o) }
        if case .object(var o) = data { o["counts"] = Self.counts(r, shown: full || all ? r.findings.count : Self.top(r, 5).count); data = .object(o) }
        return Answer(req: "", outcome: r.whole ? .complete : .partial, text: lines.joined(separator: "\n"), facts: [Self.fact(r)], data: data, next: r.folder == nil ? ["MacAgentHelper switch"] : ["MacAgentHelper setup scan FOLDER --all", "MacAgentHelper switch FOLDER"])
    }
    private static func fact(_ r: SetupScan.Report) -> Fact {
        Fact(what: "setup-scan", id: r.folder.map { Text.safe($0, max: 200) } ?? "all", state: .live, ageSeconds: 0, src: "files", why: r.stopped, values: Dictionary(uniqueKeysWithValues: SetupFinding.Group.allCases.map { g in (g.rawValue, .number(Double(r.findings.filter { $0.group == g }.count))) }))
    }
    private static func counts(_ r: SetupScan.Report, shown: Int) -> JSONValue {
        var o: [String: JSONValue] = Dictionary(uniqueKeysWithValues: SetupFinding.Group.allCases.map { g in (g.rawValue, .number(Double(r.findings.filter { $0.group == g }.count))) })
        o["keep"] = .number(Double(r.kept)); o["shown"] = .number(Double(shown)); o["omitted"] = .number(Double(r.findings.count - shown)); return .object(o)
    }
    /// Scans still at work, by what they read. A scan that is waiting on a dead disk is never joined by a second one.
    private static let scanning = InFlight()
    private func scanned(_ r: Review, _ places: SetupPlaces) async throws -> SetupScan.Report {
        let c = await catalogue.value, installed = await ToolWatch(places: places, db: ctx.db).installed(), authors = Self.authors(await catalogue.shared())
        let ask = SetupAsk(folder: r.folder, shared: r.shared, installed: installed, authors: authors), key = places.home + "\n" + (r.folder ?? "") + (r.shared ? "\n+" : "")
        guard Self.scanning.begin(key) else { throw Failure(.failed, "The same scan has been running since \(Self.scanning.since(key).map { Say.clock($0) } ?? "just now"). No second one was started.", fix: "Try again in a minute.", retry: "safe") }
        do { return try await within(50, on: Lanes.work) { defer { Self.scanning.end(key) }; var s = try SetupScan(places, c, ask); return s.run() } }
        catch is DeadlinePassed { throw Failure(.failed, "The scan did not finish in 50 seconds. A disk may not be answering. Nothing was changed.", fix: "Scan one project: MacAgentHelper setup scan FOLDER", retry: "safe") }
    }
    /// Who last changed each stale item. Their names go beside their words.
    static func authors(_ v: JSONValue) -> [String: SetupAsk.Author] {
        struct Head: Decodable { var by: String, at: Date }
        guard case .object(let o)? = v["entries"] else { return [:] }
        return o.reduce(into: [:]) { d, e in if e.key.hasPrefix("stale:"), let h = try? Wire.decode(Head.self, from: e.value) { d[String(e.key.dropFirst(6))] = .init(by: Text.safe(h.by, max: 24), at: h.at) } }
    }
    static func title(_ g: SetupFinding.Group) -> String { switch g { case .breaks: "May fail or be ignored"; case .conflict: "Possible conflicts"; case .stale: "Review"; case .info: "Information" } }
    static func line(_ f: SetupFinding, _ most: Int) -> String {
        "\(f.path)\(f.line.map { ":\($0)" } ?? "") \(f.what.contains(" ") && f.what != SetupScan.hidden ? "“\(Say.short(f.what, 60))”" : f.what) - \(f.keep == true && f.why != "Keep this limit." ? "Keep this limit. " : "")\(Say.short(f.why, most))\(f.note.map { " " + note($0) } ?? "")"
    }
    /// In quotation marks, with who and when. Never run, and never put forward as the maker's.
    static func note(_ n: SetupFinding.Note) -> String {
        "Note\(n.by.map { " from \(Say.tool($0))" } ?? "")\(n.at.map { ", \(Day($0).text)" } ?? ""): \(Say.quote(n.text + (n.instead.map { " Instead: \($0)" } ?? ""), max: 300))"
    }
    /// The most telling few of a group. One file, and one kind of finding, cannot fill the list.
    static func top(_ r: SetupScan.Report, _ n: Int) -> [SetupFinding] {
        SetupFinding.Group.allCases.filter { $0 != .info }.flatMap { g in
            let all = r.findings.filter { $0.group == g }; var out: [SetupFinding] = [], later: [SetupFinding] = [], files: [String: Int] = [:], kinds: [SetupFinding.Kind: Int] = [:]
            for f in all { if files[f.path, default: 0] < 1, kinds[f.kind, default: 0] < 2 { out.append(f); files[f.path, default: 0] += 1; kinds[f.kind, default: 0] += 1 } else { later.append(f) } }
            return Array((out + later).prefix(n))
        }
    }
    private static func kinds(_ all: [SetupFinding]) -> String {
        let names: [SetupFinding.Kind: String] = [.model: "model name", .effort: "effort setting", .setting: "setting", .command: "old command", .path: "path", .roles: "model role", .copy: "copy", .price: "price or token limit", .advice: "line of old advice", .rule: "always or never line", .size: "size"]
        let many: [SetupFinding.Kind: String] = [.copy: "copies", .price: "prices or token limits", .advice: "lines of old advice"]
        let counts = Dictionary(grouping: all, by: \.kind).mapValues(\.count).sorted { a, b in a.value == b.value ? a.key.rawValue < b.key.rawValue : a.value > b.value }
        return counts.map { k, n in n > 1 && many[k] != nil ? "\(n) \(many[k]!)" : Say.n(n, names[k]!) }.joined(separator: ", ")
    }
    static func summary(_ r: SetupScan.Report) -> [String] {
        let keep = r.kept, chosen = top(r, 5), n = Say.n(r.files, "file")
        var out = ["Read \(n) in \(r.folder.map { $0 + (r.shared ? " and the shared folders" : "") } ?? Say.n(r.projects.count, "project") + " and the shared folders"). Nothing was changed. These are questions for a person, not mistakes."]
        out += gaps(r)
        if r.findings.filter({ $0.group != .info }).isEmpty, r.whole { out.append("No changes suggested in the \(n) checked.") }
        for g in SetupFinding.Group.allCases {
            let all = r.findings.filter { $0.group == g }; out.append("\(title(g)): \(all.count)\(all.isEmpty ? "" : " (\(kinds(all.filter { g != .info || $0.kind != .rule || $0.keep != true }))\(g == .info && keep > 0 ? "; \(Say.n(keep, "line")) to keep as safety limits" : ""))")")
            if g != .info { out += chosen.filter { $0.group == g }.map { "  " + line($0, 110) } }
        }
        if let l = r.loaded.first { out.append("Most instructions loaded in one folder, about: Claude Code \(tokens(l.claude)) tokens, Codex \(tokens(l.codex)), in \(l.folder)." + (r.skillText.isEmpty ? "" : " Skill names add about \(tokens(r.skillText["claude"] ?? 0)) and \(tokens(r.skillText["codex"] ?? 0)).")) }
        out.append(r.folder == nil ? "Everything: MacAgentHelper setup scan --all, or --json" : "Everything: the same command with --all, or --json."); return out
    }
    /// What was not read comes before what was found, since it could change the answer.
    private static func gaps(_ r: SetupScan.Report) -> [String] {
        var out: [String] = []
        if let w = r.stopped { out.append("Not finished: \(w). What is below is from the files read until then.") }
        if !r.unread.isEmpty { out.append("\(Say.n(r.unread.count, "place")) could not be read: \(Say.short(r.unread.joined(separator: ", "), 160)). Other results are here.") }
        if r.folder != nil, !r.shared { out.append("Left out: shared rules, skills and settings, the folders above this one, and other projects. Add --include-shared for the shared ones.") }
        if r.notChecked > 0 { out.append("\(Say.n(r.notChecked, "path")) in the text \(r.notChecked == 1 ? "was" : "were") not checked: on a drive, in a private folder or outside this review.") }
        return out
    }
    static func everything(_ r: SetupScan.Report) -> [String] {
        var out = [summary(r)[0]] + gaps(r)
        for g in SetupFinding.Group.allCases {
            let all = r.findings.filter { $0.group == g }; out.append("\(title(g)): \(all.count)")
            out += all.map { "  " + line($0, 300) + ($0.also.map { " Also: \($0.joined(separator: ", "))" } ?? "") + Self.page($0) }
        }
        out.append("Loaded in each folder, in tokens, Claude Code then Codex:"); out += r.loaded.map { "  \($0.folder): \(tokens($0.claude)), \(tokens($0.codex))" }
        if !r.left.isEmpty { out.append("Left out: " + r.left.sorted { $0.key < $1.key }.map { k, n in k.hasPrefix("place ") ? "\(Say.n(n, "place"))\(k.dropFirst(5))" : "\(n) \(k)" }.joined(separator: "; ") + ".") }
        return out
    }
    private static func page(_ f: SetupFinding) -> String { f.kind == .rule ? "" : f.source.map { " [\($0), read \(f.checked?.text ?? "")]" } ?? "" }
    /// About four bytes to a token.
    static func tokens(_ bytes: Int) -> String { UsageWords.tokens(bytes / 4) }
    func staleWords(_ c: Catalogue, all: Bool) -> [String] {
        let s = c.stale.filter { $0.off != true }; guard all else { return ["\(Say.n(s.count, "item")) the makers removed, retired or advise against."] }
        return s.map { x in "\(x.id): \(x.match.prefix(3).map { Say.quote($0, max: 40) }.joined(separator: ", ")). \(x.shipped ? x.why : "A note, not the maker's words: " + Say.quote(x.why, max: 220))\(x.scope.map { " Only \($0.product.title)\($0.access == .chatgpt ? " with ChatGPT sign-in" : $0.access == .apiKey ? " with an API key" : "")\($0.version.map { " from \($0)" } ?? "")." } ?? "")\(x.from.map { " \($0)." } ?? "")" }
    }

    // MARK: Changes
    func noteTools(in places: SetupPlaces = .real) async {
        let w = ToolWatch(places: places, db: ctx.db)
        await hub.refreshTools()
        do { if let t = await hub.tools, try await w.note(t) { await hub.log("tools", "An app or a command changed version. Details: MacAgentHelper changes", said: Said("event.tools.version")) } } catch { await hub.log("tools", "Versions of apps and commands could not be noted: \(error)") }
        do { if try await w.look() { await hub.log("tools", "A tool, its settings or its model list changed. Details: MacAgentHelper changes", said: Said("event.tools.changed")) } } catch { await hub.log("tools", "Changes to the tools could not be noted: \(error)") }
        guard let h = s.history as? RunPaging else { return }; let uses = s.history as? ModelUses; try? await within(120, on: Lanes.work) { try await w.noteUse(h, uses: uses) }
    }
    /// `only`: another Mac asks, so this one answers for itself and asks nobody.
    func changes(_ args: Args, only: Bool = false, in places: SetupPlaces = .real) async throws -> Answer {
        let days = max(1, min(365, try args.num("days") ?? 30)), (logs, missing) = try await toolLogs(days, local: try args.flag("local") ?? false || only, places)
        // What is missing comes first: a long list is cut at its end.
        let lines = missing + Self.changeLines(logs, days: Int(days))
        return Answer(req: "", outcome: missing.isEmpty ? .complete : .partial, text: Say.fit(lines, tokens: 700, more: "Use --json, or fewer --days."), facts: Self.facts(logs), data: Wire.value(logs))
    }
    static func facts(_ logs: [ToolLog], now: Date = Date()) -> [Fact] {
        logs.map { l in Fact(what: "changes", id: Text.safe(l.mac, max: 60), state: l.saved == true ? .lastKnown : l.since == nil ? .unknown : .live, ageSeconds: l.readAt.map { max(0, Int(now.timeIntervalSince($0))) }, src: l.saved == true ? "saved copy" : "helper", values: l.more.map { ["omitted": .number(Double($0))] } ?? [:]) }
    }
    private static let asking = InFlight()
    /// Everything together takes eight seconds at most. This Mac's saved record is always there, a Mac that is late is left to finish on its own, and its last known record stands in for it.
    private func toolLogs(_ days: Double, local: Bool, look: Bool = true, _ places: SetupPlaces) async throws -> ([ToolLog], [String]) {
        let w = ToolWatch(places: places, db: ctx.db), c = await ctx.config.value, from = Date().addingTimeInterval(-days * 86400), until = Date().addingTimeInterval(8), peers = local ? [] : c.peers
        async let fresh: String? = {
            guard look else { return nil }
            do { _ = try await within(4, on: Lanes.work) { try await w.look() }; return nil }      // so a change made a minute ago is in the answer
            catch is DeadlinePassed { return "This Mac's settings took too long to read, so this is what was noted last." } catch { return "This Mac's settings could not be checked now, so this is what was noted last." }
        }()
        let asked = await withTaskGroup(of: (PeerSpec, Result<ToolLog, Error>).self) { g in
            for p in peers { g.addTask { [s, db = ctx.db] in
                let key = "\(ObjectIdentifier(db).hashValue) \(p.id)"; guard Self.asking.begin(key) else { return (p, .failure(DeadlinePassed())) }
                do {
                    return (p, .success(try await within(max(0.1, until.timeIntervalSinceNow)) {
                        defer { Self.asking.end(key) }
                        let a = try await s.sync.call(peer: p.id, verb: "changes", args: ["local": true, "days": .number(days)], caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 7)
                        if let e = a.error { throw e }; guard let d = a.data, let l = try Wire.decode([ToolLog].self, from: d).first else { throw Failure(.failed, "") }; return l
                    }))
                } catch { return (p, .failure(error)) }
            } }
            return await g.reduce(into: []) { $0.append($1) }
        }
        var missing = [await fresh].compactMap { $0 }, logs = [try await w.log(mac: c.macID, title: c.macTitle, from: from)]
        for x in logs[0].sources ?? [] where x.why != nil { missing.append("\(ToolWords.source(x.name)) \(x.why!)\(x.readAt.map { ". Last read \(Say.clock($0))" } ?? "").") }
        for (p, r) in asked.sorted(by: { $0.0.id < $1.0.id }) {
            let k = "setup.peer." + p.id, name = Text.safe(p.title, max: 40)
            switch r {
            case .success(let got):
                var l = got.checked(); l.mac = p.id; l.title = p.title; l.readAt = Date(); l.saved = nil; l.from = l.from ?? from; logs.append(l)
                if days >= 30 { try? await ctx.db.set(k, String(decoding: Wire.encoder().encode(l), as: UTF8.self)) }
            case .failure(let e):
                if (e as? Failure)?.code == .usage { missing.append("\(name) runs an older Agent Helper that keeps no record of changes."); continue }
                if let t = try? await ctx.db.get(k), var l = try? Wire.decoder().decode(ToolLog.self, from: Data(t.utf8)).checked() {
                    let has = l.from; l.changes.removeAll { $0.at < from }; l.used.removeAll { $0.at < from }; l.saved = true; logs.append(l)
                    missing.append("\(name) did not answer. This is its last known record\(l.readAt.map { ", from \(Say.clock($0))" } ?? "").\(has.map { $0 > from.addingTimeInterval(86400) ? " It goes back to \(Say.clock($0)) and not further." : "" } ?? "")")
                } else { missing.append("\(name) did not answer, so its changes are not known.") }
            }
        }
        return (logs, missing)
    }
    static func changeLines(_ logs: [ToolLog], days: Int) -> [String] {
        logs.flatMap { l in
            let name = Text.safe(l.title, max: 40) + (l.saved == true ? " (as it was\(l.readAt.map { " \(Say.clock($0))" } ?? ""))" : ""), start = Date().addingTimeInterval(-Double(days) * 86400)
            guard let since = l.since else { return ["\(name): no record yet. It begins at the next look, within 15 minutes."] }
            var out = ["\(name):" + (since > start ? " record kept since \(Say.clock(since)). Earlier settings are unknown." : "")]
            // Two versions of one tool can write the same list in turn, which is one thing to say, not twenty.
            for (_, all) in Dictionary(grouping: l.changes, by: \.key).sorted(by: { ($1.value[0].at, $0.key) < ($0.value[0].at, $1.key) }) {
                var one = all[0]; if all.count > 3 { one.was = all.last!.was; out.append("  \(Say.clock(one.at)) \(ToolWords.title(one.key)) changed \(all.count) times; now \(one.now.map { Text.safe($0.components(separatedBy: "|")[0], max: 40) } ?? "gone")."); continue }
                out += all.flatMap { c in ToolWords.say(c).map { "  \(Say.clock(c.at)) \($0)." } }
            }
            if l.changes.isEmpty { out.append("  No changes to versions, default models, efforts or Codex's model list.") }
            out += l.used.prefix(8).map { u in
                let what = "\(u.kind == "version" ? (u.tool == "claude" ? "Claude Code" : Say.tool(u.tool)) + " " : "")\(Text.safe(u.value, max: 40))"
                return "  First observed: \(what), \(u.start.map { u.at.timeIntervalSince($0) > 60 ? "in a chat from \(Say.clock($0)) to \(Say.clock(u.at))" : Say.clock(u.at) } ?? Say.clock(u.at))\(u.reported == false ? ", as the model asked for: the reply did not name one" : "")."
            }
            let left = max(0, l.used.count - 8) + (l.more ?? 0); if left > 0 { out.append("  +\(left) more, in --json or with fewer --days.") }
            if let u = l.usedSince { out.append("  Use is known from the chats back to \(Say.clock(u)).") }
            return out
        }
    }

    // MARK: Switch
    func modelSwitch(_ args: Args, only: Bool = false, in places: SetupPlaces = .real) async throws -> Answer {
        let ask = try Self.review(args), alone = ask.folder != nil && !ask.shared, all = try args.flag("all") ?? false
        // One copy of the catalogue for the whole review, so a change halfway through cannot mix two of them.
        let c = await catalogue.value, authors = Self.authors(await catalogue.shared()), report = try await scanned(ask, places)
        // A review of one project asks no other Mac and reads no shared settings. It uses what was noted already, with its date.
        let (logs, missing) = try await toolLogs(30, local: only || alone || ask.local, look: !alone, places)
        let log = logs[0], now = log.now, stale = c.stale.filter { $0.off != true }, names = ModelNames(c, today: Day(Date())), product = ask.product
        func ours(_ s: StaleItem) -> Bool { product.map { s.provider == $0.provider } ?? true }

        var lines = ["This only proposes. Nothing was edited or run."]
        if product != nil || ask.to != nil { lines.append("Review: \([product?.title, ask.from, ask.to.map { "to \($0)" }].compactMap { $0 }.joined(separator: " · "))") }
        for m in [ask.from, ask.to].compactMap({ $0 }) where names.isAlias(m) { lines.append("\(Say.quote(m)) is an alias. Which model it means now is not known, so nothing is matched to it.") }
        lines.append("1. What changed in 30 days")
        let changed = missing + Self.changeLines(logs, days: 30); lines += changed.prefix(9).map { "  " + $0 }; if changed.count > 9 { lines.append("  +\(changed.count - 9) more: MacAgentHelper changes") }
        // A file that could not be read says nothing about now.
        let failed = Set((log.sources ?? []).filter { $0.why != nil }.map(\.name)), keys = [("claude.model", "claude settings"), ("claude.effort", "claude settings"), ("codex.model", "codex settings"), ("codex.effort", "codex settings"), ("antigravity.model", "antigravity settings")].filter { k in !failed.contains(k.1) && (product.map { k.0.hasPrefix($0.provider.rawValue) } ?? true) }
        let set = keys.compactMap { k, _ in now[k].map { "\(ToolWords.title(k)) \(Say.quote($0, max: 50))" } }, seen = (log.sources ?? []).filter { s in keys.contains { $0.1 == s.name } }.compactMap(\.readAt).min()
        lines.append("  Saved user defaults\(seen.map { ", read \(Say.clock($0))" } ?? ""): " + (set.isEmpty ? "no model named" : set.joined(separator: ", ")) + ". A project, a session or your organisation can override them.")

        lines.append("2. What to review: " + SetupFinding.Group.allCases.filter { $0 != .info }.map { g in "\(report.findings.filter { $0.group == g }.count) \(Self.title(g).lowercased())" }.joined(separator: ", ") + ". \(Say.n(report.kept, "line")) to keep as safety limits.")
        lines += Self.gaps(report).map { "  " + $0 }
        let chosen = all ? report.findings : Self.top(report, 5); lines += (all ? chosen : Self.top(report, 2)).map { "  " + Self.line($0, all ? 300 : 80) }
        if !all { lines.append(ask.folder == nil ? "  All of it: MacAgentHelper setup scan --all" : "  All of it: the same command with --all") }

        lines.append("3. The makers' notes")
        // A note belongs to the model it names. Nothing is matched to an alias, or to the newest model there happens to be.
        let about: [(String, String)] = ask.to.map { t in [(t, "For")] + (ask.from.map { [($0, "For the old model,")] } ?? []) } ?? keys.filter { $0.0.hasSuffix(".model") }.compactMap { now[$0.0]?.lowercased() }.map { ($0, "For the saved default,") }
        var notes: [StaleItem] = []
        for (m, word) in about { for n in stale where n.kind == .note && n.shipped && ours(n) && n.covers(m) && !notes.contains(n) { notes.append(n); lines.append("  \(word) \(m): \(n.why), \(n.source)") } }
        let facts = Self.release(stale, ask); for f in facts { lines.append("  \(f.scope!.product.title), from \(f.match[0]): \(f.why) \(f.source)") }
        if ask.to == nil { lines.append("  No new model was named. Add --product codex --to-model MODEL, with the model's own id.") } else if notes.isEmpty, facts.isEmpty { lines.append("  No maker's notes saved for this model.") }
        let added = stale.filter { s in !s.shipped && ours(s) && [.note, .tool].contains(s.kind) && (s.kind == .tool || about.contains { s.covers($0.0) }) }.map { s in SetupFinding.Note(id: s.id, text: s.why, instead: s.instead, by: authors[s.id]?.by, at: authors[s.id]?.at, source: s.source, checked: s.checked) }
        for n in added.prefix(3) { lines.append("  \(Self.note(n)) Added to the catalogue here, not by the maker.") }

        lines.append("4. The makers' own checks, for you to run")
        var tools: [StaleItem] = []
        for t in stale where t.kind == .tool && t.shipped && ours(t) {
            if t.provider != .codex { tools.append(t); lines.append("  In \(t.provider == .claude ? "Claude Code" : t.provider.title): \(t.match[0]) - \(t.why)") }
            // The migration names its target. That is only ever the model asked about, never the one saved now.
            else if let to = ask.to, ModelName(to)?.maker == "gpt" { var x = t; x.match = ["\(t.match[0]) \(to)"]; tools.append(x); lines.append("  Migration, in Codex: \(x.match[0]) - \(t.why)") }
            else { lines.append("  Migration, in Codex: OpenAI has a skill for it. Name the new model with --to-model to see the line.") }
        }
        if let to = ask.to, ModelName(to) != nil, let p = product, p == .claudeCode || p == .codex { lines.append("5. To try it for one session: \(p == .codex ? "codex -m" : "claude --model") \(to). It uses your usual allowance or billing. Your saved default stays. Check the model the next reply names.") }
        lines.append("Not built yet: running your saved tasks on the old and new model and comparing them. So nothing here says the new model does your work better.")
        let data: [String: JSONValue] = ["changes": Wire.value(logs), "findings": Wire.value(chosen), "counts": Self.counts(report, shown: chosen.count), "notes": Wire.value(notes), "release": Wire.value(facts), "tools": Wire.value(tools), "catalogue_notes": Wire.value(added), "task_comparison": "not built",
            "review": .object(["folder": report.folder.map { .string($0) } ?? .null, "shared": .bool(report.shared), "product": product.map { .string($0.rawValue) } ?? .null, "from_model": ask.from.map { .string($0) } ?? .null, "to_model": ask.to.map { .string($0) } ?? .null]),
            "unread": Wire.value(report.unread), "left": Wire.value(report.left), "not_checked": .number(Double(report.notChecked)), "stopped": report.stopped.map { .string($0) } ?? .null]
        return Answer(req: "", outcome: missing.isEmpty && report.whole ? .complete : .partial, text: lines.joined(separator: "\n"), facts: [Self.fact(report)] + Self.facts(logs), data: .object(data), next: [ask.folder == nil ? "MacAgentHelper setup scan --all" : "MacAgentHelper setup scan FOLDER --all"])
    }
    /// What a move between two models brings: each release after the old one, up to the new one, for the product asked about.
    static func release(_ stale: [StaleItem], _ ask: Review) -> [StaleItem] {
        guard let to = ask.to.flatMap({ ModelName($0) }) else { return [] }; let from = ask.from.flatMap { ModelName($0) }
        return stale.filter { s in
            guard s.shipped, let c = s.scope, c.subject == .model, [.defaultChanged, .advice].contains(c.effect), ask.product.map({ $0 == c.product }) ?? true, let at = ModelName(s.match[0]), at.maker == to.maker, at.family == to.family, !to.isOlder(than: at) else { return false }
            return from.map { $0.family == at.family ? $0.isOlder(than: at) : true } ?? (at == to)
        }
    }
}
