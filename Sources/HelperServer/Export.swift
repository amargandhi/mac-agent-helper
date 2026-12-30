import Foundation
import HelperCore

/// `MacAgentHelper export`: the same records `review` adds up, one page at a time. HelperCore/ExportSchema.swift says what each field means.
extension Router {
    enum ExportWhat: String { case runs, limits, macs, git, all
        func has(_ w: Self) -> Bool { self == .all || self == w } }
    /// `words`: the names, subjects, file paths and addresses that git has, which are left out unless asked for.
    private func exportAsk(_ args: Args, _ who: Who) throws -> (what: ExportWhat, titles: Bool, words: Bool) {
        guard let w = ExportWhat(rawValue: try args.need("what", max: 20)) else { throw Failure(.usage, "Export runs, limits, macs, git or all.", fix: "MacAgentHelper export --help") }
        let with = Set((try args.text("with", max: 20) ?? "").split(separator: ",").map(String.init)); guard with.isSubset(of: ["titles", "git"]) else { throw Failure(.usage, "Only titles and git can be added with --with.") }
        guard with.isEmpty || who.mayReadTitles else { throw Failure(.usage, "\(Who.noTitles) Nothing was exported.") }
        return (w, with.contains("titles"), with.contains("git"))
    }
    private static var exportChanged: Failure {
        Failure(.stale, "The records changed or a page was incomplete. The export stopped.", fix: "Discard any partial output and start the export again.", retry: "safe")
    }

    /// No rows, names or titles are retained between requests. The mark binds the cursor to
    /// the query and this helper's database connection, including changes that keep the same count.
    private struct ExportCursor: Codable, Sendable, Hashable {
        var step: String, from: Date, to: Date
        var total: Int?, coverage: Int?, previous: Int?, after: String?
        var seen = 0
        var mark: Int?
        /// The last commit given, as PROJECT:ID. Apart from `after`, which the runs leave behind.
        var git: String?
    }

    /// A helper can write on its own connection (invisible to data_version) and another
    /// connection can commit (invisible to total_changes). Neither counter alone is enough.
    private func exportRevision() async throws -> Int {
        try await ctx.db.reading { db in
            guard let local = try db.run("SELECT total_changes() n").first?["n"]?.int,
                  let external = try db.run("PRAGMA main.data_version").first?["data_version"]?.int,
                  let schema = try db.run("PRAGMA main.schema_version").first?["schema_version"]?.int else { throw Self.exportChanged }
            var h = Hasher()
            h.combine(ObjectIdentifier(db)); h.combine(local); h.combine(external); h.combine(schema)
            return h.finalize()
        }
    }

    /// One page: {"records": […], "next": …}. Fix the period even for callers repeating a relative range.
    func export(_ args: Args, _ who: Who) async throws -> Answer {
        let (what, titles, words) = try exportAsk(args, who)
        let p = try period(args), after = try args.text("after", max: 400) ?? "start"
        let cursor: ExportCursor
        if ["start", "runs", "limits", "macs", "git"].contains(after) {
            cursor = ExportCursor(step: after, from: p.from, to: p.to)
        } else {
            guard let data = Data(base64Encoded: after), let saved = try? Wire.decoder().decode(ExportCursor.self, from: data),
                  saved.mark != nil, saved.step != "start",
                  args["from"] == nil || (Wire.value(p.from) == Wire.value(saved.from) && Wire.value(p.to) == Wire.value(saved.to))
            else { throw Failure(.usage, "That is not the start of a page.", fix: "Leave out --after to begin again.") }
            cursor = saved
        }
        let (records, next) = try await within(25, ends: true) { [self] in
            let data = try await exportInputs(args, cursor)
            return try await exportPage(what, titles, words, p.zone, data, cursor)
        }
        let token = try next.map { JSONValue.string(try Wire.encoder().encode($0).base64EncodedString()) }
        return Answer(req: "", text: "\(Say.n(records.count, "record")).", data: .object(["records": .array(records), "next": token ?? .null, "from": Wire.value(cursor.from), "to": Wire.value(cursor.to)]))
    }

    /// Resolve filters, labels, aliases and prices once per file. A stream checks these
    /// same inputs again because each page is a separate request.
    private struct ExportInputs: Sendable {
        let query: RunQuery, facts: RunFactAsk, accounts: [JSONValue]
    }
    private func exportInputs(_ args: Args, _ p: ExportCursor) async throws -> ExportInputs {
        var ask = args
        for k in ["what", "with", "format", "folder", "after", "limit", "days", "range"] { ask[k] = nil }
        ask["from"] = Wire.value(p.from); ask["to"] = Wire.value(p.to)
        let accounts = await hub.mergedAccounts()
        let (query, facts) = try await runQuery(ask, accounts: accounts)
        let labels: [JSONValue] = accounts.filter { !Accounts.isBlank($0) }.map {
            .object(["record": "account", "account": .string($0.id), "provider": .string($0.provider.rawValue), "name": .string(Plain.account($0))])
        }
        return ExportInputs(query: query, facts: facts, accounts: labels)
    }

    private func exportPage(_ what: ExportWhat, _ titles: Bool, _ words: Bool, _ zone: String, _ data: ExportInputs, _ cursor: ExportCursor) async throws -> ([JSONValue], ExportCursor?) {
        func rest(after s: String) -> String? { let all = ["start", "runs", "limits", "macs", "git"]; return all.drop { $0 != s }.dropFirst().first { ExportWhat(rawValue: $0).map(what.has) == true } }
        var p = cursor
        let query = data.query, inputs = data.facts
        var q = query; q.subagents = true; q.limit = 500
        p.from = q.from; p.to = q.to
        func mark(_ position: ExportCursor, _ revision: Int) -> Int {
            var h = Hasher()
            h.combine(position); h.combine(revision); h.combine(what.rawValue); h.combine(titles); h.combine(words); h.combine(query)
            h.combine(inputs.aliases); h.combine(inputs.prices?.version); h.combine(inputs.macs); h.combine(data.accounts)
            return h.finalize()
        }
        func runs(_ q: RunQuery, titles: Bool = false) async throws -> RunFactPage {
            if let source = factPlace.source { return try await source.runs(q, titles: titles) }
            var with = inputs; with.titles = titles
            return try await facting().runFacts(q, with)
        }
        var revision = try await exportRevision()
        if let expected = p.mark {
            p.mark = nil
            guard mark(p, revision) == expected else { throw Self.exportChanged }
        }
        let records: [JSONValue], next: String?
        switch p.step {
        case "start":
            // The first read can itself join pending runs. Retry once before exposing any rows.
            var one = q; one.limit = 1
            var first = try await runs(one)
            let after = try await exportRevision()
            if after != revision { revision = after; first = try await runs(one) }
            p.total = first.total; p.coverage = first.coverage.hashValue
            let c = await whole(first.coverage)
            func number(_ d: Double?) -> JSONValue { d.map(JSONValue.number) ?? .null }
            var out: [JSONValue] = [.object(["record": "export", "schema": .string(ExportSchema.version), "what": .string(what.rawValue), "made_at": ExportSchema.stamp(Date()), "from": ExportSchema.stamp(p.from), "to": ExportSchema.stamp(p.to), "zone": .string(zone),
                                             "account_known": number(c.accountKnown), "stop_known": number(c.stopKnown), "limits_since": ExportSchema.stamp(c.limitsSince), "mac_state_since": ExportSchema.stamp(c.macStateSince)])]
            out += c.macs.map { .object(["record": "coverage", "mac": .string($0.mac), "title": .string($0.title), "to": ExportSchema.stamp($0.to), "complete": .bool($0.complete)]) }
            if what != .macs { out += data.accounts }
            records = out; next = rest(after: "start")
        case "limits":
            let all = try await source.periods(from: p.from, to: p.to) ?? []
            records = all.filter { q.account == nil || $0.account == q.account }.map(ExportRows.limit) + (try await exportAround(from: p.from, to: p.to, account: q.account)); next = rest(after: "limits")
        case "macs":
            let macs = await hub.fleet().macs.filter { q.mac == nil || $0.id == q.mac }, specs = try await source.specs() ?? []
            records = macs.flatMap { m in let s = specs.filter { $0.mac == m.id && ($0.until ?? .distantFuture) >= p.from && $0.from <= p.to }; return s.isEmpty ? [ExportRows.mac(m, nil)] : s.sorted { $0.from < $1.from }.map { ExportRows.mac(m, $0) } }
            next = rest(after: "macs")
        case "git":
            let (rows, last) = try await ExportRows.git(ctx.db, mac: hub.macID, from: p.from, to: p.to, after: p.git, words: words)
            records = rows; p.git = last; next = last == nil ? rest(after: "git") : "git"
        case "runs":
            q.uses = true; q.after = p.after
            let page = try await runs(q, titles: titles)
            guard let total = page.total, p.total == nil || p.total == total, p.coverage == nil || p.coverage == page.coverage.hashValue,
                  p.seen >= 0, p.seen <= total, page.runs.count <= total - p.seen, page.runs.count <= q.limit,
                  Set(page.runs.map(\.id)).count == page.runs.count,
                  !page.runs.contains(where: { $0.id.hashValue == p.previous }) else { throw Self.exportChanged }
            p.seen += page.runs.count; p.total = total; p.coverage = page.coverage.hashValue
            if let after = page.next {
                guard p.seen < total, !page.runs.isEmpty, !after.isEmpty, after != q.after else { throw Self.exportChanged }
                p.after = after; p.previous = page.runs.last?.id.hashValue; next = "runs"
            } else {
                guard p.seen == total else { throw Self.exportChanged }
                next = rest(after: "runs")
            }
            records = page.runs.flatMap { ExportRows.run($0, title: titles && $0.mac == hub.macID ? page.titles?[$0.run] : nil) }
        default: throw Self.exportChanged
        }
        guard try await exportRevision() == revision else { throw Self.exportChanged }
        guard let next else { return (records, nil) }
        p.step = next; p.mark = mark(p, revision)
        return (records, p)
    }

    /// Resets, and what the status pages said of that time. Of one account only the pages of its provider.
    private func exportAround(from: Date, to: Date, account: String?) async throws -> [JSONValue] {
        let (resets, outages) = try await ctx.db.reading { try (LimitReset.all(from: from, to: to, $0), Outages.list(from: from, to: to, $0) ?? []) }
        return resets.filter { account == nil || $0.account == account }.map(ExportRows.reset) + outages.filter { o in account.map { $0.hasPrefix(o.provider + "/") } ?? true }.map(ExportRows.outage)
    }

    /// Written here, page by page, and copied to its place when all of it is there.
    func exportFile(_ args: Args, _ who: Who) async throws -> Answer {
        let (what, titles, words) = try exportAsk(args, who); guard let format = ExportFile.Format(rawValue: try args.need("format", max: 10)) else { throw Failure(.usage, "The format is jsonl or sqlite.") }
        guard who.viaPeer == nil else { throw Failure(.usage, "A file is only written on this Mac.") }
        let folder = try Self.exportFolder(try args.exact("folder"), home: factPlace.home), p = try period(args), work = ctx.folder.appending(path: "exports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func draft() async throws -> ExportFile {
            let file = try ExportFile(format, in: work)
            let start = ExportCursor(step: "start", from: p.from, to: p.to)
            let inputs = try await exportInputs(args, start)
            var page: ExportCursor? = start
            while let current = page {
                try Task.checkCancellation()
                let (records, next) = try await exportPage(what, titles, words, p.zone, inputs, current)
                try file.add(records); page = next
            }
            return file
        }
        let file: ExportFile
        do { file = try await draft() }
        catch let e as Failure where e.code == .stale { file = try await draft() }
        try Task.checkCancellation()
        try file.add([.object(["record": "end", "complete": true, "records": .number(Double(file.records))])])
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmm"
        let made = try file.finish("agent-history-\(what.rawValue)-\(f.string(from: Date()))", in: folder); await hub.log("review", "\(Say.tool(who.agent)) exported \(what.rawValue) to a new file\(titles ? ", with titles" : "")\(words ? ", with git's words" : "").")
        return Answer(req: "", text: "Made \(Say.quote(made.url.path, max: 300)), \(Text.bytes(made.bytes)), \(Say.n(file.records, "record")). \(titles ? "It holds the titles of this Mac's chats." : "It holds no titles or words of chats.")\(words ? " It holds git's names, subjects, paths and addresses." : "")", data: .object(["path": .string(made.url.path), "bytes": .number(Double(made.bytes)), "records": .number(Double(file.records))]), next: ["MacAgentHelper export --schema"])
    }
    /// A folder of the person's own that is already there. Never one that macOS guards, another drive, or a hidden or system place.
    static func exportFolder(_ path: String, home: String = NSHomeDirectory()) throws -> URL {
        let other = "Use a folder such as ~/Developer, or write it yourself: MacAgentHelper export all --format jsonl > FILE", real: String
        do { guard let r = try SafePath(home: home).resolve(path) else { throw Failure(.notFound, "That folder is not there. No file was made.", fix: "Make it first, or choose another.") }; real = r } catch let e as SafePath.Refusal { throw Failure(.notMet, "The helper does not write there. It is \(e.words). No file was made.", fix: other) }
        var folder: ObjCBool = false; guard FileManager.default.fileExists(atPath: real, isDirectory: &folder), folder.boolValue else { throw Failure(.usage, "That is not a folder. No file was made.") }
        // The home itself can be behind a link. Both are compared with every link followed.
        guard let top = try? SafePath(home: home).resolve(home), real == top || real.hasPrefix(top + "/"), case let inside = real.dropFirst(top.count).split(separator: "/"), !inside.contains(where: { $0.hasPrefix(".") }), inside.first?.lowercased() != "library" else { throw Failure(.notMet, "The helper only writes in a visible folder of this home. No file was made.", fix: other) }
        return URL(fileURLWithPath: real, isDirectory: true)
    }
}

/// Every field in the schema, always, with null for what is not known.
enum ExportRows {
    static func text(_ s: String?, _ max: Int = 200) -> JSONValue { s.map { Text.safe($0, max: max) }.flatMap { $0.isEmpty ? nil : .string($0) } ?? .null }
    static func n(_ i: Int?) -> JSONValue { i.map { .number(Double($0)) } ?? .null }
    static func n(_ d: Double?) -> JSONValue { d.flatMap { $0.isFinite ? .number($0) : nil } ?? .null }
    static func b(_ x: Bool?) -> JSONValue { x.map(JSONValue.bool) ?? .null }
    /// A title can be the first words somebody typed. One with a login, an address or a path is left out whole. Looked at as it would be written, and without its hidden characters, which could split a path in two.
    static func title(_ s: String?) -> JSONValue {
        guard let s, !SecretText.found(in: s), case let v = text(s), let shown = v.string, !SecretText.found(in: shown) else { return .null }
        let bare = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        return ReviewStore.hasPath(shown) || ReviewStore.hasPath(bare) ? .null : v
    }
    static func run(_ r: RunFact, title: String?) -> [JSONValue] {
        let t = r.tokens, x = r.tools, l = r.load, id: JSONValue = .string(r.id), at = ExportSchema.stamp, name = { (s: String?) in Plain.name(s, max: 80).map(JSONValue.string) ?? .null }
        var o: [String: JSONValue] = ["record": "run", "run_id": id, "mac": text(r.mac), "run": .string(r.run), "chat": text(r.chat), "parent": text(r.parent), "provider": .string(r.provider.rawValue), "title": self.title(title)]
        o["app"] = name(r.app); o["app_word"] = name(r.appWord); o["app_version"] = name(r.appVersion); o["app_how"] = name(r.appHow); o["engine"] = name(r.engine); o["route"] = name(r.route); o["tool_version"] = name(r.toolVersion)
        o["model"] = name(r.models.max { ($0.tokens, $1.id) < ($1.tokens, $0.id) }?.id); o["chosen_model"] = name(r.chosenModel); o["effort"] = name(r.effort); o["account"] = name(r.accountProof == .mixed ? nil : r.account); o["account_proof"] = .string(r.accountProof.rawValue); o["account_from"] = name(r.accountFrom); o["project"] = Plain.word(r.project, max: 80).map(JSONValue.string) ?? .null
        o["started"] = at(r.started); o["last_request"] = at(r.lastRequest); o["ended"] = at(r.ended); o["turns"] = n(r.turns); o["owner_prompts"] = n(r.ownerPrompts); o["active_s"] = n(r.activeSeconds); o["requests"] = n(r.requests)
        o["tokens_input"] = n(t?.input); o["tokens_cache_read"] = n(t?.cacheRead); o["tokens_cache_write"] = n(t?.cacheWrite); o["tokens_output"] = n(t?.output); o["tokens_thinking"] = n(t?.thinking); o["tokens_total"] = n(t?.total); o["api_estimate_usd"] = n(r.usd); o["api_estimate_partial"] = b(r.usdPartial)
        o["tools_used"] = n(x?.used); o["tools_failed"] = n(x?.failed); o["files_changed"] = n(x?.filesChanged); o["lines_added"] = n(x?.linesAdded); o["lines_removed"] = n(x?.linesRemoved)
        o["stop"] = .string(r.stop.rawValue); o["stop_at"] = at(r.stopAt); o["claim"] = name(r.claim); o["saved"] = b(r.saved)
        o["started_by"] = text(r.startedBy?.id); o["started_how"] = text(r.startedBy?.how.rawValue); o["started_others"] = n(r.startedOthers); let halts = r.halts.flatMap { $0.waits > 0 ? $0 : nil }; o["waits"] = n(halts?.waits); o["wait_s"] = n(halts?.waitSeconds)
        o["mac_covered"] = n(l?.covered); o["cpu_average_pct"] = n(l?.cpuAverage); o["cpu_most_pct"] = n(l?.cpuMost); o["memory_pressure_most"] = n(l?.pressureMost); o["heat_most"] = n(l?.heatMost); o["swap_most_bytes"] = n(l?.swapMostBytes); o["agents_most"] = n(l?.agentsMost); o["no_room_s"] = n(l?.noRoomSeconds); o["power"] = name(l?.power); o["network"] = name(l?.network)
        let accounts = r.accounts ?? (r.requests.map { [RunAccount(id: r.account ?? "", requests: $0, tokens: t?.total ?? 0)] } ?? [])
        let uses = (r.uses ?? []).map { u in
            JSONValue.object(["record": "run_use", "run_id": id, "model": name(u.model), "model_told": b(u.modelTold), "effort": name(u.effort), "effort_how": name(u.effortHow), "speed": name(u.speed), "tier": name(u.tier), "fast": b(u.fast),
                              "requests": n(u.requests), "tokens_input": n(u.input), "tokens_cache_read": n(u.cacheRead), "tokens_cache_write": n(u.cacheWrite), "tokens_cache_write_5m": n(u.cacheWrite5m),
                              "tokens_cache_write_1h": n(u.cacheWrite1h), "tokens_output": n(u.output), "tokens_thinking": n(u.thinking), "cache_misses": n(u.cacheMisses)])
        }
        return [.object(o)] + accounts.map { .object(["record": "run_account", "run_id": id, "account": $0.id.isEmpty ? .null : name($0.id), "requests": n($0.requests), "tokens": n($0.tokens)]) } + r.models.map { .object(["record": "run_model", "run_id": id, "model": name($0.id), "requests": n($0.requests), "tokens": n($0.tokens)]) }
            + (r.halts?.list ?? []).map { .object(["record": "run_halt", "run_id": id, "kind": .string($0.kind.word), "at": at($0.at), "until": at($0.until), "answer": text($0.answer?.word)]) }
            + uses
            + (x?.byTool ?? [:]).sorted { $0.key < $1.key }.compactMap { k, v in Plain.name(k, max: 80).map { .object(["record": "run_tool", "run_id": id, "tool": .string($0), "used": n(v)]) } }
            + r.limits.map { .object(["record": "run_limit", "run_id": id, "account": name($0.account), "window": name($0.window), "before_pct": n($0.before), "before_at": at($0.beforeAt), "after_pct": n($0.after), "after_at": at($0.afterAt), "resets_at": at($0.resetsAt), "reset": b($0.reset), "others": n($0.others)]) }
    }
    static func limit(_ p: LimitPeriod) -> JSONValue {
        let at = ExportSchema.stamp
        return .object(["record": "limit", "limit_id": .string(p.id), "account": text(p.account), "window": text(p.window), "from": at(p.from), "resets_at": at(p.resetsAt), "most_pct": n(p.most), "last_pct": n(p.last), "last_at": at(p.lastAt), "first_80": at(p.first80), "first_95": at(p.first95), "first_100": at(p.first100), "hours_full": n(p.hoursFull), "complete": .bool(p.complete)])
    }
    static func reset(_ r: LimitReset) -> JSONValue {
        let at = ExportSchema.stamp
        return .object(["record": "limit_reset", "account": text(r.account), "window": text(r.window), "expected_at": at(r.expectedAt), "seen_at": at(r.observedAt), "early": .bool(r.isEarly), "before_pct": n(r.usedBefore), "before_at": at(r.readBefore), "after_pct": n(r.used), "resets_at": at(r.resetsAt)])
    }
    static func outage(_ o: ProviderOutage) -> JSONValue {
        let at = ExportSchema.stamp
        return .object(["record": "outage", "provider": text(o.provider), "incident": text(o.incident), "title": title(o.title), "impact": text(o.impact), "state": text(o.state), "parts": o.parts.isEmpty ? .null : title(o.parts.joined(separator: ", ")), "from": at(o.from), "until": at(o.until)])
    }
    /// One page of commits of this Mac's projects, committed in the period, with the projects on the first page. Words only with `words`.
    static func git(_ db: Database, mac: String, from: Date, to: Date, after: String?, words: Bool, page: Int = 200) async throws -> (rows: [JSONValue], last: String?) {
        try await db.reading { d in
            guard try !d.run("SELECT 1 x FROM sqlite_master WHERE name='git_commit'").isEmpty else { return ([], nil) }
            let at = ExportSchema.stamp, a = from.timeIntervalSince1970, b = to.timeIntervalSince1970
            func id(_ p: Int64?) -> JSONValue { p.map { .string("\(mac)/\($0)") } ?? .null }
            func hex(_ v: Database.Value?) -> String? { if case .blob(let x)? = v, !x.isEmpty { x.map { String(format: "%02x", $0) }.joined() } else { nil } }
            func time(_ v: Database.Value?) -> JSONValue { at(v?.double.map(Date.init(timeIntervalSince1970:))) }
            func bytes(_ h: Substring) -> Data? {
                guard h.utf8.count == 40 || h.utf8.count == 64 else { return nil }; var d = Data(), i = h.startIndex
                while i < h.endIndex { let j = h.index(i, offsetBy: 2); guard let b = UInt8(h[i..<j], radix: 16) else { return nil }; d.append(b); i = j }; return d
            }
            var out: [JSONValue] = []
            if after == nil {
                for r in try d.run("""
                    SELECT p.id,p.top,p.remote,p.main,p.since,p.first,p.last,(SELECT count(*) FROM git_folder f WHERE f.project=p.id) folders FROM git_project p
                    WHERE EXISTS (SELECT 1 FROM git_commit c WHERE c.project=p.id AND c.committed>=?1 AND c.committed<?2) ORDER BY p.id
                    """, [.real(a), .real(b)]) {
                    out.append(.object(["record": "git_project", "project": id(r["id"]?.int), "name": Plain.word((r["top"]?.string as NSString?)?.lastPathComponent, max: 80).map(JSONValue.string) ?? .null,
                                        "remote": words ? text(r["remote"]?.string) : .null, "main": text(r["main"]?.string, 80), "since": time(r["since"]), "first": time(r["first"]), "last": time(r["last"]), "folders": n(r["folders"]?.int.map(Int.init))]))
                }
            }
            let mark = after?.split(separator: ":"), project = mark.flatMap { $0.count == 2 ? Int64($0[0]) : nil } ?? -1, sha = mark.flatMap { $0.count == 2 ? bytes($0[1]) : nil } ?? Data()
            let rows = try d.run("""
                SELECT c.project,c.sha,c.parents,c.authored,c.committed,a.name author,e.name email,c.subject,c.coauthors,c.reverts,c.files,c.added,c.removed,c.seen,c.on_main,c.gone
                FROM git_commit c LEFT JOIN git_name a ON a.id=c.author LEFT JOIN git_name e ON e.id=c.email
                WHERE c.committed>=?1 AND c.committed<?2 AND (c.project>?3 OR c.project=?3 AND c.sha>?4) ORDER BY c.project,c.sha LIMIT \(page)
                """, [.real(a), .real(b), .int(project), .blob(sha)])
            for r in rows {
                guard let p = r["project"]?.int, let s = hex(r["sha"]) else { continue }
                let parents = hex(r["parents"]).map { all in stride(from: 0, to: all.count, by: s.count).map { i in String(all.dropFirst(i).prefix(s.count)) }.joined(separator: ",") }
                let co = r["coauthors"]?.string.map { $0.split(separator: "\n").map(String.init) } ?? []
                func said(_ v: String?, _ most: Int) -> JSONValue { guard words, let v, !SecretText.found(in: v) else { return .null }; return text(v, most) }
                out.append(.object(["record": "git_commit", "project": id(p), "sha": .string(s), "parents": text(parents, 1000), "authored": time(r["authored"]), "committed": time(r["committed"]),
                                    "author": said(r["author"]?.string, 120), "email": r["email"]?.string.map { .string(Text.shortHash($0)) } ?? .null, "subject": said(r["subject"]?.string, 300), "coauthors": n(co.count), "coauthor_names": words ? said(co.joined(separator: ", "), 1000) : .null,
                                    "reverts": text(hex(r["reverts"]), 64), "files": n(r["files"]?.int.map(Int.init)), "added": n(r["added"]?.int.map(Int.init)), "removed": n(r["removed"]?.int.map(Int.init)),
                                    "seen": time(r["seen"]), "on_main": time(r["on_main"]), "gone": time(r["gone"])]))
                guard words, case .blob(let b)? = r["sha"] else { continue }
                for f in try d.run("SELECT x.path,f.added,f.removed FROM git_file f JOIN git_path x ON x.id=f.path WHERE f.project=? AND f.sha=? ORDER BY x.path", [.int(p), .blob(b)]) {
                    out.append(.object(["record": "git_file", "project": id(p), "sha": .string(s), "path": text(f["path"]?.string, 400), "added": n(f["added"]?.int.map(Int.init)), "removed": n(f["removed"]?.int.map(Int.init))]))
                }
            }
            let last = rows.count == page ? rows.last.flatMap { r in r["project"]?.int.flatMap { p in hex(r["sha"]).map { "\(p):\($0)" } } } : nil
            return (out, last)
        }
    }
    static func mac(_ m: MacSnapshot, _ s: MacSpec?) -> JSONValue {
        .object(["record": "mac", "mac": .string(m.id), "title": text(Plain.name(m.title, max: 40)), "from": ExportSchema.stamp(s?.from), "until": ExportSchema.stamp(s?.until), "model_code": text(s?.modelCode ?? m.modelCode, 40), "chip": text(s?.chip, 40), "cores": n(s?.cores ?? m.host?.cores), "memory_bytes": s?.memoryBytes.map { .number(Double($0)) } ?? .null, "os": text(s?.os ?? m.osVersion, 40)])
    }
}
