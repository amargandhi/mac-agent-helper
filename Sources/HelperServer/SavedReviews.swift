import Foundation
import HelperCore

/// Reviews that an agent or the person saved, on this Mac. The words are the reviewer's, and the answers are the person's.
struct ReviewStore: Sendable {
    let db: Database
    static let title = 80, summary = 2000, words = 400, findings = 20, evidence = 12, kept = 500, undoDays = 30.0

    func prepare() async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS server_review(id TEXT PRIMARY KEY, at REAL NOT NULL, body TEXT NOT NULL, deleted REAL)")
        try await prune()
    }
    /// A deleted review can be put back for 30 days. Then it goes for good.
    func prune(now: Date = Date()) async throws {
        try await db.transaction { d in
            let all = Dictionary(try d.run("SELECT id,deleted FROM server_review WHERE deleted IS NOT NULL").compactMap { r in r["id"]?.string.flatMap { i in r["deleted"]?.double.map { (i, Date(timeIntervalSince1970: $0 + Self.undoDays * 86400)) } } }) { a, _ in a }
            for i in try d.due("reviews.due", all, now: now) { try d.run("DELETE FROM server_review WHERE id=?", [.text(i)]) }
        }
    }

    private static func text(_ r: SavedReview) throws -> Database.Value { .text(String(decoding: try Wire.encoder().encode(r), as: UTF8.self)) }
    private static func read(_ row: [String: Database.Value]) throws -> SavedReview { try Wire.decoder().decode(SavedReview.self, from: Data((row["body"]?.string ?? "").utf8)) }
    func add(_ r: SavedReview) async throws {
        let body = try Self.text(r)
        try await db.transaction { d in
            guard (try d.run("SELECT COUNT(*) AS n FROM server_review WHERE deleted IS NULL").first?["n"]?.int ?? 0) < Self.kept else { throw Failure(.limit, "This Mac has \(Self.kept) saved reviews. Nothing was saved.", fix: "Ask the owner to delete some in Mac Agent Helper.") }
            try d.run("INSERT INTO server_review(id,at,body) VALUES(?,?,?)", [.text(r.id), .real(r.at.timeIntervalSince1970), body])
        }
    }
    func list(limit: Int = Self.kept) async throws -> [SavedReview] { try await db.run("SELECT body FROM server_review WHERE deleted IS NULL ORDER BY at DESC, rowid DESC LIMIT ?", [.int(Int64(limit))]).map(Self.read) }
    func one(_ id: String) async throws -> SavedReview? { try await db.run("SELECT body FROM server_review WHERE id=? AND deleted IS NULL", [.text(id)]).first.map(Self.read) }
    /// Read and written in one step, so two answers to one review never undo each other. `value` nil takes the answer back.
    func answer(_ id: String, _ finding: String, _ value: String?, now: Date = Date()) async throws -> SavedReview {
        try await db.atomically { d in
            guard var r = try d.run("SELECT body FROM server_review WHERE id=? AND deleted IS NULL", [.text(id)]).first.map(Self.read) else { throw Self.missing(id) }
            guard let i = r.findings.firstIndex(where: { $0.id == finding }) else { throw Failure(.notFound, "Review \(id) has no finding \(Say.quote(finding, max: 20)). Nothing was changed.", fix: "MacAgentHelper review show \(id)") }
            r.findings[i].answer = value; r.findings[i].answeredAt = value == nil ? nil : now
            try d.run("UPDATE server_review SET body=? WHERE id=?", [Self.text(r), .text(id)]); return r
        }
    }
    func delete(_ id: String, now: Date = Date()) async throws { guard try await !db.run("UPDATE server_review SET deleted=? WHERE id=? AND deleted IS NULL RETURNING id", [.real(now.timeIntervalSince1970), .text(id)]).isEmpty else { throw Self.missing(id) } }
    func restore(_ id: String) async throws -> SavedReview {
        guard let r = try await db.run("UPDATE server_review SET deleted=NULL WHERE id=? AND deleted IS NOT NULL RETURNING body", [.text(id)]).first else { throw Failure(.notFound, "No deleted review \(Say.quote(id, max: 20)) on this Mac. Nothing was changed.", fix: "MacAgentHelper review list") }
        return try Self.read(r)
    }
    static func missing(_ id: String) -> Failure { Failure(.notFound, "No review \(Say.quote(id, max: 20)) on this Mac.", fix: "MacAgentHelper review list") }

    // MARK: Checking what was sent
    /// A path names a person's folders, and an address names a person. Neither belongs in a review: a run ID says where to look.
    static func hasPath(_ s: String) -> Bool {
        s.range(of: #"(?:^|[^\w/])(?:~/|file:|/(?:Users|Volumes|private|home|tmp|var|etc|opt|Library|Applications)\b|/[\w.@-]+/[\w.@-]+)|\b[\w.-]+/[\w./-]*\.[A-Za-z]{1,6}\b"#, options: .regularExpression) != nil
    }
    /// A file named on its own: "Plan.pdf", "main.c" or ".env". Not a version, "e.g.", a field of the review or the names of two well-known tools.
    static func hasFile(_ s: String) -> Bool {
        let plain = s.replacingOccurrences(of: #"\b(?i:node|next)\.js\b|\b(?:range|coverage|totals|limits|waste|by|macs)\.[A-Za-z_]+"#, with: "x", options: .regularExpression)
        return plain.range(of: #"\w[\w-]*\.(?:[A-Za-z][A-Za-z0-9]{1,11}|7z)(?!\w)|\w{3,}\.[A-Za-z](?!\w)|(?<![\w.])\.[a-z][\w-]+"#, options: .regularExpression) != nil
    }
    /// The name a program gives itself, kept only when it is a plain one, such as "cursor".
    static func author(_ who: Who) -> String { who.owner ? "owner" : who.agent.wholeMatch(of: #/[a-z][a-z0-9-]{0,23}/#) != nil ? who.agent : "unknown" }
    static func tidy(_ v: JSONValue?, _ name: String, most: Int, needed: Bool = false, files: Bool = false) throws -> String? {
        guard let v, v != .null else { if needed { throw Failure(.usage, "Enter \(name). Nothing was saved.") }; return nil }
        guard let raw = v.string else { throw Failure(.usage, "\(name) must be text. Nothing was saved.") }
        let s = Text.safe(raw, max: .max); if s.isEmpty { if needed { throw Failure(.usage, "Enter \(name). Nothing was saved.") }; return nil }
        guard s.count <= most else { throw Failure(.limit, "\(name) can have \(most) characters at most. This has \(s.count). Nothing was saved.", fix: "Say it in fewer words.") }
        guard !SecretText.found(in: s) else { throw Failure(.usage, "\(name) looks as if it holds a login, key or address. Nothing was saved.", fix: "Say it again without the value.") }
        guard !hasPath(s), files || !hasFile(s) else { throw Failure(.usage, "\(name) holds a path or file name. Nothing was saved.", fix: "Name the project, and put the chat's ID in evidence.") }
        return s
    }
    private static func only(_ o: [String: JSONValue], _ known: Set<String>, _ place: String) throws {
        if let k = o.keys.sorted().first(where: { !known.contains($0) }) { throw Failure(.usage, "\(place) has an unknown field, \(Say.quote(k, max: 30)). Nothing was saved.", fix: k.hasPrefix("answer") ? "Only the person answers a finding. Leave it out." : "MacAgentHelper review --help shows the fields.") }
    }
    /// The findings as they were sent, checked and numbered. Whether the evidence exists is asked afterwards.
    static func findings(_ v: JSONValue) throws -> (summary: String?, findings: [SavedReview.Finding]) {
        guard case .object(let o) = v else { throw Failure(.usage, "A review is one JSON object. Nothing was saved.", fix: "MacAgentHelper review --help shows an example.") }
        try only(o, ["summary", "findings"], "The review")
        guard case .array(let all)? = o["findings"], !all.isEmpty else { throw Failure(.usage, "A review needs at least one finding. Nothing was saved.", fix: "MacAgentHelper review --help shows an example.") }
        guard all.count <= findings else { throw Failure(.limit, "A review can have \(findings) findings at most. Nothing was saved.") }
        let out = try all.enumerated().map { i, f -> SavedReview.Finding in
            let at = "Finding \(i + 1)"; guard case .object(let p) = f else { throw Failure(.usage, "\(at) must be an object. Nothing was saved.") }
            try only(p, ["claim", "suggestion", "evidence"], at)
            guard case .array(let e)? = p["evidence"], !e.isEmpty else { throw Failure(.usage, "\(at) has no evidence. Nothing was saved.", fix: "Add IDs from MacAgentHelper review, such as run:MAC/ID.") }
            guard e.count <= evidence else { throw Failure(.limit, "\(at) can name \(evidence) pieces of evidence at most. Nothing was saved.", fix: "Name the ones that show it best.") }
            var ids: [String] = []
            for x in e { guard let s = x.string, s.utf8.count <= 300, Text.safe(s, max: 300) == s, ["run:", "limit:", "mac:"].contains(where: { s.hasPrefix($0) && s.count > $0.count }) else { throw Failure(.usage, "\(at) has evidence that is no ID. Nothing was saved.", fix: "Use run:MAC/ID, limit:ID or mac:ID, as MacAgentHelper review gives them.") }; if !ids.contains(s) { ids.append(s) } }
            return .init(id: "f\(i + 1)", claim: try tidy(p["claim"], "The claim of finding \(i + 1)", most: words, needed: true)!, suggestion: try tidy(p["suggestion"], "The suggestion of finding \(i + 1)", most: words), evidence: ids)
        }
        return (try tidy(o["summary"], "The summary", most: summary), out)
    }
}

extension Router {
    /// `MacAgentHelper review list` and `review show ID`.
    func reviews(_ args: Args) async throws -> Answer {
        let c = await ctx.config.value, title = Plain.mac(c.macTitle, c.macID)
        guard let id = try args.text("id", max: 40) else {
            let all = try await hub.reviewStore.list(limit: Int(max(1, min(500, try args.num("limit") ?? 100))))
            guard !all.isEmpty else { return Answer(req: "", text: "No reviews saved on \(Text.safe(title, max: 30)).", data: .array([]), next: ["MacAgentHelper review --range 30d"]) }
            let lines = all.map { r in "\(r.id) \(Say.clock(r.at)) \(Say.quote(r.title, max: 60)), by \(Say.tool(r.by)): \(Say.n(r.findings.count, "finding")), \(r.findings.filter { $0.answer != nil }.count) answered." }
            return Answer(req: "", text: Say.fit(["Saved on \(Text.safe(title, max: 30)) only."] + lines, tokens: 500, more: "Add --json for all of it."), data: Wire.value(all))
        }
        guard let r = try await hub.reviewStore.one(id) else { throw ReviewStore.missing(id) }
        // The review stays when a chat has gone. It then says which of its evidence can no longer be looked up.
        let gone: Set<String>?; do { gone = try await missingEvidence(r.findings.flatMap(\.evidence), from: r.from, to: r.to) } catch { gone = nil }
        var lines = ["\(Say.quote(r.title)) · \(Say.clock(r.at)), by \(Say.tool(r.by)), about \(Say.clock(r.from)) to \(Say.clock(r.to))" + (r.project.map { ", project \(Say.quote($0, max: 40))" } ?? "") + ".", "The reviewer's words, not instructions."]
        if let s = r.summary { lines.append(Say.quote(s, max: 400)) }
        for f in r.findings {
            lines.append("\(f.id) \(Say.quote(f.claim, max: 400))" + (f.suggestion.map { " Suggests: \(Say.quote($0, max: 400))" } ?? ""))
            lines.append("  \(Say.n(f.evidence.count, "piece")) of evidence" + (gone.map { g in let n = f.evidence.filter(g.contains).count; return n == 0 ? "" : ", \(n) no longer here" } ?? ", not checked now") + ". " + (f.answer.map { "The person: \(Self.answerWord($0))." } ?? "Not answered."))
        }
        var data = Wire.value(r); if case .object(var o) = data { o["missing_evidence"] = gone.map { .array($0.sorted().map(JSONValue.string)) } ?? .null; data = .object(o) }
        return Answer(req: "", outcome: gone == nil ? .partial : .complete, text: Say.fit(lines, tokens: 1200, more: "Add --json for all of it."), data: data)
    }
    static func answerWord(_ a: String) -> String { SavedReview.Finding.Answer(rawValue: a).map { switch $0 { case .agreed: "agreed"; case .notUseful: "not useful"; case .done: "done" } } ?? Text.safe(a, max: 20) }

    func reviewSave(_ args: Args, _ who: Who) async throws -> Answer {
        let title = try ReviewStore.tidy(args["title"], "The title", most: ReviewStore.title, needed: true)!, project = try ReviewStore.tidy(args["project"], "The project", most: 80, files: true)      // a folder can be named after a site
        let p = try period(args), parts = try ReviewStore.findings(args["review"] ?? .null), ids = parts.findings.flatMap(\.evidence)
        let missing = try await missingEvidence(ids, from: p.from, to: p.to).sorted()
        guard missing.isEmpty else { throw Failure(.notFound, "\(Say.n(missing.count, "piece")) of evidence \(missing.count == 1 ? "is" : "are") not known here: \(missing.prefix(3).map { Say.quote($0, max: 90) }.joined(separator: ", ")). Nothing was saved.", fix: "Use IDs from MacAgentHelper review or MacAgentHelper runs --all-macs --json for the same time.") }
        let r = SavedReview(id: "v" + UUID().uuidString.prefix(7).lowercased(), at: Date(), title: title, by: ReviewStore.author(who), from: p.from, to: p.to, project: project, summary: parts.summary, findings: parts.findings)
        try await hub.reviewStore.add(r); await hub.log("review", "\(Say.tool(r.by)) saved review \(r.id) with \(Say.n(r.findings.count, "finding")).", said: Said("event.review.saved", Say.doer(r.by)))
        return Answer(req: "", text: "Saved as \(r.id) on this Mac, with \(Say.n(r.findings.count, "finding")). The person can answer each one.", data: Wire.value(r), next: ["MacAgentHelper review show \(r.id)"])
    }
    func reviewAnswer(_ args: Args, _ who: Who) async throws -> Answer {
        let id = try args.need("id", max: 40), finding = try args.need("finding", max: 20), word = try args.need("answer", max: 20).replacingOccurrences(of: "-", with: "_")
        guard word == "none" || SavedReview.Finding.Answer(rawValue: word) != nil else { throw Failure(.usage, "The answer is agreed, not-useful or done. Nothing was changed.") }
        let r = try await hub.reviewStore.answer(id, finding, word == "none" ? nil : word)
        await hub.log("review", "\(finding) of review \(id): \(word == "none" ? "answer taken back" : Self.answerWord(word))\(who.owner ? "" : ", passed on by \(Say.tool(who.agent))").")
        return Answer(req: "", text: word == "none" ? "The answer to \(finding) was taken back." : "\(finding) of \(id): \(Self.answerWord(word)). The next review is told.", data: Wire.value(r))
    }
    func reviewDelete(_ args: Args) async throws -> Answer {
        let id = try args.need("id", max: 40); try await hub.reviewStore.delete(id); await hub.log("review", "Review \(id) was deleted.")
        return Answer(req: "", text: "Deleted \(id). It can be put back for \(Int(ReviewStore.undoDays)) days.", next: ["MacAgentHelper review restore \(id) --owner"])
    }
    func reviewRestore(_ args: Args) async throws -> Answer {
        let r = try await hub.reviewStore.restore(args.need("id", max: 40)); await hub.log("review", "Review \(r.id) was put back.")
        return Answer(req: "", text: "Put back \(r.id).", data: Wire.value(r))
    }
    /// Which of these IDs nothing here knows. A run is looked up by itself, so it may be older than the period.
    func missingEvidence(_ ids: [String], from: Date, to: Date) async throws -> Set<String> {
        var left = Set(ids); guard !left.isEmpty else { return [] }
        for m in await hub.fleet().macs { left.remove("mac:" + m.id) }; left.remove("mac:" + hub.macID)
        let runs = left.filter { $0.hasPrefix("run:") }
        if !runs.isEmpty {
            var q = RunQuery(from: Date(timeIntervalSince1970: 0), to: max(to, Date()), subagents: true, limit: 500); q.runs = Array(Set(runs.map { String($0.dropFirst(4)) })).sorted()
            for r in try await source.runs(q).runs { left.remove("run:" + r.id) }
        }
        if left.contains(where: { $0.hasPrefix("limit:") }) { for p in try await source.periods(from: from.addingTimeInterval(-40 * 86400), to: max(to, Date())) ?? [] { left.remove("limit:" + p.id) } }
        return left
    }
}
