import Foundation
import HelperCore

extension Router {
    func perform(_ id: String, _ verb: String, _ args: Args, _ who: Who) async throws -> Answer {
        let cfg = await ctx.config.value, title = Text.safe(cfg.macTitle, max: 30)
        switch verb {
        case "hold": return try await hold(args, who, title)
        case "release": return try await release(id, args, who, title)
        case "here": return try await here(args, who, title)
        case "awake-set": return try await awakeSet(id, args, who, title)
        case "report": return try await report(args, who)
        case "export-file": return try await exportFile(args, who)
        case "limit-import-old":
            if let from = args["from"]?.string {
                guard from.hasPrefix("/"), from.utf8.count <= 1024, from == Text.safe(from, max: 1024) else { throw Failure(.usage, OldCopyWords.needFile, fix: OldCopyWords.needFileFix) }
                let count = try await s.usage.importOldCopy(from: from)
                return Answer(req: id, text: OldCopyWords.answer(count) { Say.clock($0) }, raw: Wire.bytes(count))
            }
            let counts = try await s.usage.importOldReadings()
            return Answer(req: id, text: counts.map { OldReadingText.answer($0) { Say.clock($0) } }.joined(separator: "\n"), raw: Wire.bytes(counts))
        case "review-save": return try await reviewSave(args, who)
        case "review-answer": return try await reviewAnswer(args, who)
        case "review-delete": return try await reviewDelete(args)
        case "review-restore": return try await reviewRestore(args)
        case "label": let a = try await label(args, who); await tellNames(); return a
        case "organise": return try await organise(args, who)
        case "vpn": return try await vpn(args, who, title)
        case "mailbox": return try await mailboxSet(id, args, who)
        case "uninstall": return try await uninstall(id, args)
        case "catalogue": return try await catalogue(args, who)
        case "catalogue-accept": return try await acceptPrice(args, who)
        case "blocked": return try await blocked(args, who)
        case "setup-set": let a = try await setupSet(id, args, who); await tellNames(); return a
        case "history-set": return try await historySet(id, args, who)
        case "carry-set": return try await carrySet(id, args, who)
        case "chat-ended": return try await chatEnded(args, who)
        case "restore": return try await restoreCopy(id, args, who)
        case "sync":
            let force = try args.flag("force") ?? false
            // It would end at once and leave nothing behind, so a wait for its end would never be over.
            if !force, await !ctx.config.value.syncEnabled, await !s.sync.isAskedToSync() { throw Failure(.notMet, "Sync is turned off. Nothing was started.", fix: "MacAgentHelper setup macs.share_chats") }
            switch await hub.reserveSync(force: force) {
            case .running: return Answer(req: id, text: "A sync is already running on \(title).", next: ["MacAgentHelper show sync"])
            case .after: return Answer(req: id, text: "An ordinary sync is running on \(title). The full one starts as soon as it ends.", next: ["MacAgentHelper show sync"])
            case .now: Task(executorPreference: Lanes.work) { await self.syncReserved(force: force) }
            }
            await hub.log("sync", "\(Say.tool(who.agent)) started a \(force ? "forced " : "")sync.", said: Said("event.sync.started", Say.doer(who.owner ? "owner" : who.agent)))
            return Answer(req: id, text: "\(force ? "Forced sync" : "Sync") started on \(title). It runs in the background.", next: ["MacAgentHelper show sync"])
        case "backup": return try await backupAct(id, args, who, title)
        case "storage-plan":
            let p = try await s.storage.plan(store: args.need("store"), to: Self.root(args))
            return Answer(req: id, text: Self.words(p), data: Wire.value(p))
        case "storage-move": return try await move(id, args, who)
        case "speed-test": return try await speedTest(id, args, who, title)
        case "clear-need", "snooze-need", "undo-need": return try await settleNeed(id, verb, args, who)
        case "link-remove", "link-readd": return try await linkAct(id, verb, args)
        default:
            let a = try await owner(id, verb, args, who)
            await hub.refreshConfig(); if verb == "set" { await tellNames() }; return a
        }
    }
    private static func root(_ args: Args) throws -> String? { let r = try args.need("root"); return r == "original" ? nil : r }
    static func words(_ p: StorePlan) -> String {
        (["\(p.store): \(Say.n(p.files, "file")), \(Text.bytes(p.bytes)), from \(Say.quote(p.from, max: 160)) to \(Say.quote(p.to, max: 160)).", "\(Text.bytes(p.freeAtTarget)) free there. \(Say.n(p.openFiles, "file")) open now."] + p.blockers.map { "Cannot move: \(Text.safe($0, max: 200))" } + p.warnings.map { "Note: \(Text.safe($0, max: 200))" }).joined(separator: "\n")
    }

    // MARK: Holds
    private func hold(_ args: Args, _ who: Who, _ title: String) async throws -> Answer {
        guard let secs = try args.num("for_s"), secs >= 1 else { throw Failure(.usage, "Say how long, for example --for 2h. No request added.") }
        let most: Double = who.owner ? 7 * 86400 : 4 * 3600
        guard secs <= most else { throw Failure(.limit, "A hold can last \(who.owner ? "7 days" : "4 hours") at most. No request added.", fix: "MacAgentHelper hold --for 4h --reason <text>, then renew it.") }
        guard let holder = who.holder else { throw Self.unknownRun(title) }
        let reason = try args.whole("reason", most: 80, "Nothing is held."); var pid: Int32?
        if let p = try args.num("pid") {
            guard let n = Int32(exactly: p), n > 1, n < 10_000_000 else { throw Failure(.usage, "That is not a process number. No request added.", fix: "Give a whole number from 2 to 9999999.") }
            guard kill(n, 0) == 0 || errno == EPERM else { throw Failure(.notFound, "There is no process \(n) on \(title). No request added.") }
            pid = n
        }
        // The same run asking again for the same reason renews its hold: PowerKit finds it, in one step.
        let new = "h_" + UUID().uuidString.prefix(6).lowercased()
        let h = try await s.power.hold(id: new, reason: reason, by: who.agent, who: holder, proof: who.proof, pid: pid, until: Date().addingTimeInterval(secs), agent: who.agentPid), renewed = h.id != new
        await hub.refreshAwake()
        // Renewal keeps the id. Neither an earlier list nor a reason for the old expiry confirms it.
        let m = await hub.me(), now = Date()
        let st = Say.holdsCurrent(m, local: true, now: now) && m.awake?.holds.contains(where: { $0.id == h.id && $0.until >= h.until }) == true ? m.awake : nil
        let state = st?.report?.reasons.first { $0.id == h.id }?.state, active = st.flatMap { Say.active(h, $0, now: now) }, held = active == true
        var fact = Say.fact(h, on: hub.macID, state: active == nil ? .unknown : .live); fact.values["active"] = active.map(JSONValue.bool) ?? .null
        await hub.log("hold", "\(Say.tool(who.agent))\(who.viaPeer.map { " on \($0)" } ?? "") saved hold \(h.id) on \(title) until \(Say.clock(h.until)).", said: Said("event.hold.until", Say.doer(who.agent), .time(h.until)))
        let why: String
        if active == nil { why = "It is not confirmed yet. Check MacAgentHelper show holds." }
        else if st?.mode == .off { why = "Keep awake is turned off by the owner." }
        else if state == .limited { why = "\(st?.report?.pause?.word ?? "A limit stops it")." }
        else { why = Say.force(h, st?.report).trimmingCharacters(in: .whitespaces) }
        return Answer(req: "", outcome: held ? .complete : .partial, text: (held ? "\(renewed ? "Renewed" : "Done"): \(title) is held awake until \(Say.clock(h.until)). Hold \(h.id)." : "Saved, but \(title) may sleep. \(why) Hold \(h.id) until \(Say.clock(h.until)).") + (st?.note.map { " " + Text.safe($0, max: 160) } ?? ""), facts: [fact], data: Wire.value(h), next: ["MacAgentHelper release \(h.id)"])
    }
    private func release(_ id: String, _ args: Args, _ who: Who, _ title: String) async throws -> Answer {
        let hid = try args.need("id", max: 40), theirs = await s.power.holdOwner(hid)
        guard let theirs else {
            if let m = try Self.onlyOne(who.stays ? [] : await hub.farHold(hid), hid) { return try await forward(id, "release", args, who, to: m) }
            throw Failure(.notFound, "There is no hold \(hid). It may have ended already.", fix: "MacAgentHelper show holds", retry: "safe")
        }
        if !who.owner { guard theirs == who.holder else { throw Failure(.notYours, "Hold \(hid) belongs to another run. It was not ended.", fix: "Ask the owner to end it in Mac Agent Helper.") } }
        let h = try await s.power.release(hid)
        await hub.refreshAwake(); await hub.log("hold", "\(Say.tool(who.agent)) released hold \(hid) on \(title).", said: who.owner ? Said("event.awake.changed", Say.doer("owner")) : Said("event.hold.over", Say.doer(who.agent)))
        return Answer(req: "", text: "Released \(hid) on \(title). " + Say.awake(await hub.me()), data: Wire.value(h))
    }

    static func unknownRun(_ title: String) -> Failure { Failure(.notMet, "This program can’t be told from others, so nothing would end its hold. No request added.", fix: "Use Keep awake in Mac Agent Helper on \(Say.quote(title, max: 30)).") }

    /// An item found on other Macs. Two with the same id is a question, not a guess.
    static func onlyOne(_ macs: [String], _ item: String) throws -> String? {
        guard macs.count < 2 else { throw Failure(.ambiguous, "\(item) is on more than one Mac. Nothing was changed.", fix: "Name one Mac with --on.") }; return macs.first
    }

    // MARK: Labels
    /// By id, name or label, including drives seen before.
    func drive(_ q: String) async throws -> (id: String, name: String) {
        let low = q.lowercased(); var found: [String: String] = [:]
        let live = await hub.fleet().macs.flatMap(\.drives).map { ($0.id, $0.name, $0.label) }, seen = try await hub.seenDrives().map { ($0.id, $0.name, $0.label) }
        for (i, n, l) in live + seen { if i == q { return (i, n) }; if n.lowercased() == low || l?.lowercased() == low { found[i] = n } }
        if found.count == 1 { return (found.first!.key, found.first!.value) }
        if found.count > 1 { throw Failure(.ambiguous, "\(found.count) drives are called \(Say.quote(q, max: 40)). Nothing was changed.", fix: "Use the drive id from: MacAgentHelper find <name>") }
        throw Failure(.notFound, "No drive called \(Say.quote(q, max: 40)) has been seen. Nothing was changed.", fix: "MacAgentHelper show drives")
    }
    private func label(_ args: Args, _ who: Who) async throws -> Answer {
        let d = try await drive(args.need("drive")), new = try args.need("label", max: 60), purpose = try args.text("purpose", max: 80), keep = try args.num("keep_free_gb")
        if let keep, !(0...100_000).contains(keep) { throw Failure(.usage, "keep_free_gb must be 0 or more. Nothing was changed.") }
        let by = who.owner ? "owner" : who.agent
        // What was not sent stays as it is at this moment, not as it was when the request came in.
        let old = try await ctx.config.edit { c in let old = c.driveLabels[d.id]; c.driveLabels[d.id] = .init(label: new, purpose: purpose ?? old?.purpose, keepFreeGB: keep ?? old?.keepFreeGB, by: by); return old }
        await hub.refreshConfig(); await hub.log("drive", "\(Say.tool(who.agent)) named drive \(Say.quote(d.name, max: 30)) \(Say.quote(new, max: 40))\(old?.by == "owner" && !who.owner ? ", replacing the owner's label" : "").")
        Task(executorPreference: Lanes.work) { await self.hub.refreshDrives() }
        return Answer(req: "", text: "Drive \(Say.quote(d.name, max: 40)) is now \(Say.quote(new, max: 60))." + (old.map { " It was \(Say.quote($0.label, max: 60))." } ?? ""))
    }

    // MARK: Moving a store
    private func move(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        let store = try args.need("store"), root = try Self.root(args), said = try args.text("owner_said")
        guard await !moves.has(store) else { throw Failure(.failed, "\(store) is already being moved. Nothing new was started.", fix: "MacAgentHelper show storage", retry: "look_up_first") }
        // A plan can take minutes on a big store. It is waited for, because the move would look at the same drive beside it. The caller gets the request's id when its own time is up.
        let plan = try await s.storage.plan(store: store, to: root), b = plan.blockers
        if !b.isEmpty { throw Failure(.failed, "Not moved: " + b.map { Text.safe($0, max: 200) }.joined(separator: " "), fix: "Fix that, then ask again.") }
        let place = try await moves.add(store, root); guard place.new else { throw Failure(.failed, "\(store) is already being moved. Nothing new was started.", retry: "look_up_first") }
        await hub.log("storage", "Move of \(store) to \(root ?? "its original place") \(place.behind ? "waits for another to finish" : "started")" + (who.owner ? "." : ", relayed by \(Say.tool(who.agent))."))
        if !who.owner { await hub.log("owner", "Owner's words: \(Say.quote(said ?? "", max: 140))") }   // its own line, so they are not cut short
        return Answer(req: id, text: (place.behind ? "Waiting for another move to finish. It then starts by itself." : "Started.") + " The original stays in place until every copied file has been checked.\n" + Self.words(plan), data: Wire.value(plan), next: ["MacAgentHelper show storage"])
    }

    // MARK: Long jobs, shared with the scheduler
    func runSync(force: Bool) async {
        if await hub.reserveSync(force: force) == .now { await syncReserved(force: force) }
    }
    /// The place is already taken. A full sync that was asked for during an ordinary one follows it, before the place is given up.
    private func syncReserved(force: Bool) async {
        await syncOnce(force: force)
        while await hub.releaseSync() { await syncOnce(force: true) }
        await hub.refreshSync()
    }
    private func syncOnce(force: Bool) async {
        let h = hub
        do {
            let r = try await s.sync.sync(force: force) { l in Task { await h.progress("sync", l) } }
            // The sync's own words. A count of files says neither that chats are off nor what was left out.
            let moved = r.perPeer.contains { $0.filesMoved > 0 }, bad = r.perPeer.contains { $0.error != nil || !$0.reachable }
            if force || moved || bad { await hub.log("sync", "Sync ended\(bad ? " incomplete" : ""). \(Text.safe(r.message, max: 300))", said: Said(bad ? "event.sync.part" : "event.sync.done")) }
        } catch { await hub.log("sync", "Sync did not run: \(Self.failed("", error).text)", said: Said("event.sync.not")) }
    }
}
