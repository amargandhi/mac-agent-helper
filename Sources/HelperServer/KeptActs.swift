import Foundation
import os
import HelperCore

/// Moving and clearing what was saved, and clearing this app's own records. An agent may ask what would happen. Clearing, putting back and deleting are a person's own (`AccessTable`).
extension Router {
    static let keptReads: Set = ["move", "clear", "cleared", "records"]
    static let clears: [String: Set<String>] = ["clear": ["action", "choice", "mark", "now"], "put-back": ["action", "id"], "delete-now": ["action", "id"], "clear-records": ["action", "group", "mark"], "move": ["action", "to", "owner_said"]]
    private func kept() throws -> KeptHistoryService { guard let k = s.copies as? KeptHistoryService else { throw Self.noCopies }; return k }
    private func records() throws -> RecordsService { guard let r = s.records else { throw Self.noCopies }; return r }
    private static func size(_ b: Int64) -> String { b > 0 && b < 1_000_000 ? "1 MB" : Text.bytes(b) }
    private static func w(_ t: String, _ v: [String: String]) -> String { KeptWords.fill(t, v) }
    private static func spell(_ s: Double) -> String { s < 60 ? "\(max(1, Int(s.rounded(.up)))) s" : s < 5400 ? "\(Int((s / 60).rounded(.up))) min" : String(format: "%.1f h", s / 3600) }
    private static func day(_ d: Date?) -> String { d.map { Say.fmt("d MMM yyyy").string(from: $0) } ?? "–" }

    // MARK: Asking
    func keptRead(_ what: String, _ args: Args) async throws -> Answer {
        switch what {
        case "move":
            guard let to = try args.text("to", max: 1000), !to.isEmpty else { throw Failure(.usage, KeptWords.placeUnknown, fix: "MacAgentHelper history move PLACE --plan") }
            let p = try await kept().movePlan(to: try await place(to)); return Answer(req: "", outcome: p.problem == nil || p.problem == "cloud" ? .complete : .notDone, text: Self.move(p).joined(separator: "\n"), data: Wire.value(p))
        case "clear":
            var c = try choice(args); if let p = c.place { c.place = try await place(p) }
            let p = try await kept().clearPlan(c), isNow = try args.flag("now") ?? false
            return Answer(req: "", outcome: p.goes.files == 0 ? .notDone : .complete, text: Self.clear(p, now: isNow).joined(separator: "\n"), data: Wire.value(p), next: p.goes.files == 0 ? [] : [Self.command(p, now: isNow)])
        case "cleared":
            let all = try await kept().cleared(), records = await s.records?.cleared() ?? []; var lines = all.map { "\($0.id)  " + Self.line($0) }
            lines += records.map { "\($0.id)  " + Self.w(KeptWords.recordsHeld, ["group": Self.title($0.group), "date": Self.day($0.until)]) }
            return Answer(req: "", text: lines.isEmpty ? KeptWords.clearedNone : lines.joined(separator: "\n"), data: .object(["cleared": Wire.value(all), "records": Wire.value(records)]))
        default:
            let p = try await records().preview(try group(args)); return Answer(req: "", outcome: p.rows == 0 ? .notDone : .complete, text: p.rows == 0 ? KeptWords.clearNothing : Self.w(KeptWords.planRecords, ["rows": "\(p.rows)", "group": Self.title(p.group), "from": Self.day(p.from), "to": Self.day(p.to)]) + "\n" + KeptWords.planClearNext, data: Wire.value(p), next: p.rows == 0 ? [] : ["MacAgentHelper history clear-records \(p.group.rawValue) --mark \(p.mark) --owner"])
        }
    }
    private func group(_ a: Args) throws -> RecordGroup { guard let g = try a.text("group", max: 20).flatMap(RecordGroup.init) else { throw Failure(.usage, "Choose tokens, limits or chats. Nothing was changed.") }; return g }
    static func title(_ g: RecordGroup) -> String { switch g { case .tokens: KeptWords.recordsTokens; case .limits: KeptWords.recordsLimits; case .chats: KeptWords.recordsChats } }
    /// A place by its name on the list, its title or its folder. A new folder keeps its path.
    private func place(_ s: String) async throws -> String {
        if s == HistoryPlan.here { return s }; let roots = await ctx.config.value.roots; if let r = roots.first(where: { $0.id == s }) ?? roots.last(where: { $0.path == s }) { return r.id }
        let named = roots.filter { $0.title.lowercased() == s.lowercased() }; if named.count == 1 { return named[0].id }; guard s.hasPrefix("/") else { throw Failure(.notFound, KeptWords.placeUnknown, fix: "MacAgentHelper setup history.place") }; return s
    }
    private func choice(_ a: Args) throws -> ClearChoice {
        guard let o = a["choice"], case .object = o, let c = try? Wire.decode(ClearChoice.self, from: o) else { throw Failure(.usage, "The choice could not be read. Nothing was changed.", fix: "MacAgentHelper history --help") }
        guard case .object(let o)? = a["choice"], Set(o.keys).isSubset(of: ClearChoice.names), c.chats.count <= 200, c.chats.allSatisfy({ !$0.isEmpty && $0.count <= 200 }), !c.chats.isEmpty || o["chats"] == nil || o["chats"] == .null, c.chats.isEmpty || !c.everything,
            c.days.map({ (0...36500).contains($0) }) ?? true, c.downTo.map({ $0 >= 0 }) ?? true else { throw Failure(.usage, "The choice could not be read. Nothing was changed.", fix: "MacAgentHelper history --help") }; return c
    }
    static func move(_ p: KeptMovePlan) -> [String] {
        let v = ["files": "\(p.files)", "size": size(p.bytes), "from": Say.quote(p.fromTitle, max: 40), "to": Say.quote(p.toTitle, max: 40), "time": p.seconds.map(spell) ?? "–", "count": "\(p.already)", "macs": p.others.map { Text.safe($0, max: 30) }.joined(separator: ", "), "free": size(p.free ?? 0), "keep": size(p.keepFree)]
        switch p.problem {
            case "same": return [KeptWords.moveSame]; case "inside": return [KeptWords.placeInside]; case "away": return [w(KeptWords.planMoveAway, v)]
            default: break }
        // Without room nothing was tried out, so there is no time to give. What stands in the way says enough.
        var o = p.files == 0 ? [w(KeptWords.planMoveNone, v)] : p.seconds == nil ? [] : [w(KeptWords.planMove, v)]; if p.sharesBlocks, p.files > 0 { o.append(KeptWords.planMoveShared) }; if p.already > 0, p.files > 0 { o.append(w(KeptWords.planMoveAlready, v)) }
        switch p.problem { case "full": o.append(w(KeptWords.planMoveFull, v)); case "limit": o.append(KeptWords.planMoveLimit); case "names": o.append(w(KeptWords.moveNames, ["count": "\(p.refused)"])); case "cloud": o.append(KeptWords.planMoveCloud); default: break }
        if !p.others.isEmpty { o.append(w(KeptWords.planMoveOthers, v)) }; return o + [KeptWords.planMoveStays]
    }
    static func clear(_ p: ClearPlan, now: Bool) -> [String] {
        var v = ["place": Say.quote(p.title, max: 40), "chats": "\(p.goes.chats)", "files": "\(p.goes.files)", "size": size(p.goes.bytes), "from": day(p.from), "to": day(p.to)]; var o = [p.goes.files == 0 ? KeptWords.clearNothing : w(KeptWords.planClear, v)]
        if p.last.files > 0 { v["count"] = "\(p.last.chats)"; v["size"] = size(p.last.bytes); o.append(w(p.choice.lastOnes || p.choice.everything ? KeptWords.planClearLastToo : KeptWords.planClearLast, v))
            o += p.named.prefix(10).map { "  " + w(KeptWords.planClearLastName, ["title": Say.quote($0.title, max: 60), "tool": Text.safe($0.tool, max: 24), "size": size($0.bytes)]) } }
        if p.unknown > 0 { o.append(w(KeptWords.planClearUnknown, ["count": "\(p.unknown)"])) }; if p.waiting > 0 { o.append(w(KeptWords.planClearWaiting, ["count": "\(p.waiting)"])) }
        guard p.goes.files > 0 else { return o }; return o + [now ? KeptWords.planClearNow : w(KeptWords.planClearHeld, v), p.choice.words ? KeptWords.planClearWords : KeptWords.planClearSearch, KeptWords.clearedElsewhere, KeptWords.planClearNext]
    }
    /// The same choice again, with the mark of what was shown.
    static func command(_ p: ClearPlan, now: Bool) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }; let c = p.choice; var o = ["MacAgentHelper history clear"]
        if let x = c.place { o.append("--place " + q(x)) }; if let d = c.days { o.append("--older-than \(d)") }; if !c.tools.isEmpty { o.append("--tool " + q(c.tools.joined(separator: ","))) }; if let x = c.projects.first { o.append("--project " + q(x)) }; if !c.chats.isEmpty { o.append("--chat " + q(c.chats.joined(separator: ","))) }
        if !c.what.isEmpty { o.append("--kind " + c.what.map(\.rawValue).joined(separator: ",")) }; if let b = c.downTo { o.append("--down-to \(Double(b) / 1e9)") }; if c.lastOnes { o.append("--last-ones") }; if c.everything { o.append("--everything") }; if c.words { o.append("--words-too") }; if now { o.append("--now") }
        return (o + ["--mark \(p.mark) --owner"]).joined(separator: " ")
    }
    static func line(_ c: ClearedHistory) -> String {
        let v = ["place": Say.quote(c.title, max: 40), "chats": "\(c.chats)", "size": size(c.bytes), "date": day(c.until)]
        return c.state == "held" ? w(KeptWords.clearedLine, v) : w(KeptWords.clearedLater, v)
    }

    // MARK: Doing
    func keptAct(_ id: String, _ action: String, _ args: Args, _ who: Who) async throws -> Answer {
        switch action {
        case "move": return try await keptMove(id, args, who)
        case "clear":
            guard let mark = try args.text("mark", max: 40), !mark.isEmpty else { throw Failure(.usage, KeptWords.clearNeedsMark, fix: "MacAgentHelper history clear --plan") }
            var c = try choice(args); if let p = c.place { c.place = try await place(p) }; let isNow = try args.flag("now") ?? false, k = try kept(), choice = c
            return try await settle { try await k.clear(choice, mark: mark, now: isNow) }
        case "put-back", "delete-now":
            guard let x = try args.text("id", max: 60) else { throw Failure(.usage, KeptWords.clearedUnknown, fix: "MacAgentHelper history cleared") }
            if let r = await s.records?.cleared().first(where: { $0.id == x }) {
                let v = ["group": Self.title(r.group)]; if action == "put-back" { try await records().restore(x) } else { try await records().deleteNow(x) }
                await hub.log("backup", "The owner \(action == "put-back" ? "put back" : "deleted") records of this app."); return Answer(req: "", text: Self.w(action == "put-back" ? KeptWords.recordsBack : KeptWords.recordsGone + "\n" + KeptWords.clearedElsewhere, v))
            }
            let k = try kept(); return try await settle { action == "put-back" ? try await k.putBack(x) : try await k.deleteNow(x) }
        default:
            guard let mark = try args.text("mark", max: 80), !mark.isEmpty else { throw Failure(.usage, KeptWords.clearNeedsMark, fix: "MacAgentHelper history clear-records GROUP --plan") }
            let r = try await records().clear(try group(args), mark: mark); await hub.log("backup", "The owner cleared records of this app.");
            return Answer(req: "", text: Self.w(KeptWords.recordsHeld, ["group": Self.title(r.group), "date": Self.day(r.until)]), data: Wire.value(r), next: ["MacAgentHelper history put-back \(r.id) --owner"])
        }
    }
    /// Many files take longer than a caller waits. Then it goes on by itself, and the list says how far it is.
    private func settle(_ f: @escaping @Sendable () async throws -> ClearedHistory) async throws -> Answer {
        let work = Task(executorPreference: Lanes.work) { try await f() }
        guard let c = try await Self.soon(45, work) else { return Answer(req: "", outcome: .partial, text: KeptWords.clearedGoing, next: ["MacAgentHelper history cleared"]) }
        await hub.refreshBackup(); let v = ["place": Say.quote(c.title, max: 40), "chats": "\(c.chats)", "size": Self.size(c.bytes), "date": Self.day(c.until)]
        let line = switch c.state { case "held": KeptWords.clearedHeld; case "deleted": KeptWords.clearedGone; case "restored": KeptWords.clearedBack; default: KeptWords.clearedLater }
        var t = Self.w(line, v); if c.stayed > 0 { t += "\n" + Self.w(KeptWords.clearedStayed, ["count": "\(c.stayed)"]) }; if c.state == "deleted" { t += "\n" + KeptWords.clearedElsewhere }
        await hub.log("backup", t.components(separatedBy: "\n")[0]); return Answer(req: "", outcome: ["held", "deleted", "restored"].contains(c.state) ? .complete : .partial, text: t, data: Wire.value(c), next: c.state == "held" ? ["MacAgentHelper history put-back \(c.id) --owner"] : [])
    }
    /// Whichever comes first is the answer. A task group would wait for the slower one as well.
    static func soon<T: Sendable>(_ seconds: Double, _ work: Task<T, any Error>) async throws -> T? {
        let first = OSAllocatedUnfairLock<CheckedContinuation<T?, any Error>?>(initialState: nil)
        return try await withCheckedThrowingContinuation { c in
            first.withLock { $0 = c }; let say: @Sendable (Result<T?, any Error>) -> Void = { r in first.withLock { let k = $0; $0 = nil; return k }?.resume(with: r) }
            let clock = Task { try await Task.sleep(for: .seconds(seconds)); say(.success(nil)) }
            Task { let r = await work.result; clock.cancel(); say(r.map { $0 }) }
        }
    }
    /// A change of the place, with the question of what is already saved answered: it comes along.
    private func keptMove(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        guard let raw = try args.text("to", max: 1000), !raw.isEmpty else { throw Failure(.usage, KeptWords.placeUnknown, fix: "MacAgentHelper history move PLACE --plan") }
        let to = try await place(raw), plan = try await historyPlan(), k = try kept(); guard plan.on else { throw Failure(.notMet, KeptWords.moveNeedsOn, fix: "MacAgentHelper history") }
        let p = try await k.movePlan(to: to); if let why = p.problem, why != "cloud" || !who.owner { return Answer(req: "", outcome: .notDone, text: Self.move(p).joined(separator: "\n"), data: Wire.value(p)) }
        let values: [String: JSONValue] = to == HistoryPlan.here ? ["history.keep": true, "history.on": false] : plan.backup != nil || !plan.keepsHere ? ["history.place": .string(to)] : ["history.keep": false, "history.on": true, "history.place": .string(to)]
        try await k.wantsMove(to: to); var r: Answer; do { r = try await changeSetup(values, who, said: args["owner_said"]?.string, dry: false) } catch { try? await k.wantsMove(to: nil); throw error }
        guard r.error == nil, r.outcome == .complete else { try await k.wantsMove(to: nil); return r }
        if (try? await mayBackUp()) != nil { Task(executorPreference: Lanes.work) { await self.runCopies("asked") } }
        r.text = Self.w(KeptWords.moveStarted, ["to": Say.quote(p.toTitle, max: 40)]) + "\n" + r.text; r.data = Wire.value(p); return r
    }
}
