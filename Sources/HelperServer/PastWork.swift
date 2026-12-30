import Foundation
import HelperCore

/// `MacAgentHelper history before WORDS`: have we done this before, on any Mac? Every Mac looks in its own index when it is asked. Nothing that comes back is kept here.
extension Router {
    static let otherMac: TimeInterval = 7
    func before(_ args: Args, _ who: Who) async throws -> Answer {
        let q = try args.need("q", max: 300), project = try args.text("project", max: 80), limit = Int(max(1, min(10, try args.num("limit") ?? 3))), cfg = await ctx.config.value
        // The chat that asks holds these words itself. Its ID goes along, because its copy can be on another Mac.
        let skip = try who.viaPeer == nil ? who.rawRun : args.text("not", max: 160)
        async let near = pastHere(q, project, skip, limit)
        var far: [(peer: PeerSpec, got: Result<PastAnswer, Error>, copy: SharedFound?)] = []
        if who.viaPeer == nil {
            var a: Args = ["q": .string(q), "limit": .number(Double(limit))]; a["project"] = project.map(JSONValue.string); a["not"] = skip.map(JSONValue.string); let sent = a, sync = s.sync, shared = s.shared, caller = Caller(agent: "agent-helper", pid: getpid(), proof: "process")
            far = await withTaskGroup(of: (Int, Result<PastAnswer, Error>, SharedFound?).self) { g in
                for (i, p) in cfg.peers.enumerated() { g.addTask {
                    do { return (i, .success(try await within(Self.otherMac + 1) {
                        let got = try await sync.call(peer: p.id, verb: "before", args: sent, caller: caller, timeout: Self.otherMac); if let e = got.error { throw e }
                        guard let d = got.data, let v = try? Wire.decode(PastAnswer.self, from: d) else { throw Failure(.usage, "older version") }; return v
                    }), nil) } catch {
                        // What it shared is still here. Asked only of a Mac that gave no answer, so no chat is looked for twice.
                        guard let shared else { return (i, .failure(error), nil) }
                        return (i, .failure(error), try? await within(6, ends: true) { try await shared.past(q, of: p.id, project: project, skip: skip, limit: limit) })
                    }
                } }
                var out: [(Int, Result<PastAnswer, Error>, SharedFound?)] = []; for await x in g { out.append(x) }
                return out.sorted { $0.0 < $1.0 }.map { (cfg.peers[$0.0], $0.1, $0.2) }
            }
        }
        var missed: [PastAnswer.Mac] = [], rows: [(place: Int, chat: PastChat)] = []
        var unread: [PastGap] = []
        do { let n = try await near; unread = n.unread; rows = n.chats.enumerated().map { ($0.offset, $0.element) } } catch { missed.append(.init(id: cfg.macID, title: Text.safe(cfg.macTitle, max: 30), why: "could not search just now")) }
        let here = Set(rows.map(\.chat.run))       // a chat that was copied is on two Macs. The one here is the one that can be opened
        var copies: [PastAnswer.Copy] = []
        for (p, got, copy) in far {
            switch got {
            case .success(let v):
                // A forwarded search runs on that Mac alone. Use the identity we asked, as for its chats.
                if !v.notSearched.isEmpty { missed.append(.init(id: p.id, title: Text.safe(p.title, max: 30), why: "could not search just now")) }
                rows += v.chats.prefix(limit).enumerated().map { i, c in (i, Self.tidy(c, from: p)) }.filter { !here.contains($0.1.run) }
            case .failure(let e):
                missed.append(.init(id: p.id, title: Text.safe(p.title, max: 30), why: (e as? Failure)?.code == .usage ? "runs an older version that cannot be asked this" : "did not answer"))
                guard let copy else { continue }
                copies.append(.init(id: p.id, title: Text.safe(p.title, max: 30), at: copy.at, isComplete: copy.isComplete))
                rows += copy.chats.prefix(limit).enumerated().map { i, c in var c = Self.tidy(c, from: p); c.sharedAt = copy.at; return (i, c) }.filter { !here.contains($0.1.run) }
            }
        }
        // Words that are not found on a Mac that is still reading may only be unread.
        var reading: [(id: String, title: String, gaps: [PastGap])] = unread.isEmpty ? [] : [(cfg.macID, Text.safe(cfg.macTitle, max: 30), unread)]
        for (p, got, _) in far { if case .success(let v) = got, v.stillReading?.isEmpty == false { let g = Array((v.gaps?.values.first ?? []).prefix(5)); reading.append((p.id, Text.safe(p.title, max: 30), g.isEmpty ? [PastGap(.reading, 0)] : g)) } }
        var seen: Set<String> = []; if let skip { seen.insert(skip) }
        let chats = rows.sorted { a, b in (b.chat.matched, a.place, b.chat.at ?? .distantPast) < (a.chat.matched, b.place, a.chat.at ?? .distantPast) }.map(\.chat).filter { seen.insert($0.run).inserted }.prefix(limit)
        var lines = chats.enumerated().map { i, c in "\(i + 1). " + Say.past(c, me: cfg.macID) }
        if chats.isEmpty { lines = [missed.isEmpty ? reading.isEmpty ? "No past chat has most of these words." : "No past chat read so far has most of these words." : "No past chat has most of these words on the Macs that were searched."]; lines.append(Say.searched) }
        let gaps = missed.map { m in Say.missed(m, copies.first { $0.id == m.id }) } + reading.flatMap { r in r.gaps.map { $0.kind == .reading ? "\(r.title) is still reading its chats, so there may be more. Ask again later." : "\(r.title): \($0.words)" } }
        var out = PastAnswer(chats: Array(chats), notSearched: missed); out.copies = copies.isEmpty ? nil : copies; out.stillReading = reading.isEmpty ? nil : reading.map(\.id)
        if !reading.isEmpty { out.gaps = Dictionary(reading.map { ($0.id, $0.gaps) }) { a, _ in a } }
        return Answer(req: "", outcome: missed.isEmpty && reading.isEmpty ? .complete : .partial, text: ([Say.fit(lines, tokens: 600, more: "Use --json.")] + gaps).joined(separator: "\n"), data: Wire.value(out))
    }
    /// After three bad starts the helper leaves the chats alone for a while, and then nothing that was written since can be found.
    func chatsAreOff() async -> Bool { await hub.me().still?.contains { $0.part == "chats" && $0.off == true } == true }
    /// Not known counts as not read.
    func pastRead() async -> Bool { if await chatsAreOff() { return false }; guard let h = s.history as? PastSearching else { return true }; return (try? await within(2) { try await h.pastRead() }) ?? false }
    func pastGaps() async -> [PastGap] { if await chatsAreOff() { return [PastGap(.reading, 0)] }; guard let h = s.history as? PastSearching else { return [] }; return (try? await within(2) { try await h.pastGaps() }) ?? [PastGap(.reading, 0)] }
    private func pastHere(_ q: String, _ project: String?, _ skip: String?, _ limit: Int) async throws -> (chats: [PastChat], unread: [PastGap]) {
        guard let h = s.history as? PastSearching else { throw Failure(.failed, "Past chats cannot be searched on this Mac.") }
        var all = try await within(5, ends: true) { try await h.past(q, project: project, skip: skip, limit: limit) }
        // What is still unread is asked right after the search. By the time anything else has answered it can be read, and was missing all the same.
        let unread = await pastGaps(); guard !all.isEmpty else { return ([], unread) }
        // How it ended is in the joined record. Without it the rest of the answer still stands.
        var ask = RunQuery(from: .init(timeIntervalSince1970: 0), to: Date(), subagents: true, limit: 50); ask.runs = all.map(\.id)
        let known = Dictionary(((try? await source.runs(ask))?.runs ?? []).map { ($0.run, $0) }) { a, _ in a }, title = Text.safe(await ctx.config.value.macTitle, max: 40), roots = await ctx.config.value.roots
        for i in all.indices {
            let c = all[i], r = known[c.run]; all[i].macTitle = title; all[i].project = Plain.word(c.project ?? r?.project, max: 60); all[i].app = Plain.name(r?.app, max: 40); all[i].stop = r?.stop == .unknown ? nil : r?.stop; all[i].claim = c.claim ?? r?.claim
            if let p = c.savedIn { all[i].savedIn = Plain.word(roots.first { $0.id == p }?.title, max: 40) }
        }
        return (all, unread)
    }
    /// Words from another Mac are cleaned again here, and it cannot name a command or another Mac.
    private static func tidy(_ c: PastChat, from p: PeerSpec) -> PastChat {
        var c = c; c.sharedAt = nil; c.mac = p.id; c.macTitle = Text.safe(p.title, max: 40); c.run = Text.safe(c.run, max: 160); c.title = Text.safe(c.title, max: 80); c.snippet = Text.safe(c.snippet, max: 200); c.project = Plain.word(c.project, max: 60); c.app = Plain.name(c.app, max: 40)
        c.tool = Text.safe(c.tool, max: 24); c.claim = c.claim.map { Text.safe($0, max: 24) }; c.verdict = nil; if SecretText.found(in: c.title) { c.title = "Untitled" }; if SecretText.found(in: c.snippet) { c.snippet = "" }; c.id = "\(c.mac)/\(c.run)"
        if c.saved?.wholeMatch(of: #/[A-Za-z0-9_-]{1,80}/#) == nil { c.saved = nil }; c.savedIn = c.saved == nil ? nil : Plain.word(c.savedIn, max: 40); return c
    }
}
extension Say {
    static func missed(_ m: PastAnswer.Mac, _ c: PastAnswer.Copy?) -> String {
        guard let c else { return "\(m.title) \(m.why), so its chats are not in this." }
        return "\(m.title) \(m.why). Its shared chats, copied \(clock(c.at)), were searched instead. \(c.isComplete ? "Anything" : "Not all of them are ready to search yet, and anything") newer is not included."
    }
    static func past(_ c: PastChat, me: String) -> String {
        var end: [String] = []
        if let s = c.stop { end.append(["finished": "finished", "limit": "stopped by a limit", "error": "stopped by an error", "interrupted": "stopped by the person", "open": "still open"][s.rawValue] ?? "end not known") }
        if let x = c.claim { end.append("reported \(name(x))") }; if end.isEmpty { end = ["how it ended is not known"] }
        // An ID that opens nothing is not given to open.
        let there = c.mac == me ? "" : ", on that Mac", open = c.gone != true ? "ID \(id(c.run))" : c.saved.map { "The original is gone. Its saved copy\(c.savedIn.map { " in " + quote($0, max: 40) } ?? "")\(there): MacAgentHelper restore \($0) --to NEW-FOLDER" } ?? "The original is gone and no saved copy is known, so it cannot be opened."
        let place = [c.project.map { quote($0, max: 40) }, c.app.map { name($0, max: 40) } ?? tool(c.tool), c.mac == me ? nil : "on \(Text.safe(c.macTitle ?? c.mac, max: 30))", c.sharedAt.map { "from its shared copy of \(clock($0))" }].compactMap { $0 }.joined(separator: ", ")
        return "\(quote(c.title, max: 70)) \(c.at.map { clock($0) } ?? "date not known"), \(place): \(end.joined(separator: ", ")). \(c.matched) of \(c.asked) words. \(quote(c.snippet, max: 160)) \(open)"
    }
}
