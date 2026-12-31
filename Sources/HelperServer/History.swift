import HelperOperations
import CoreWLAN
import Foundation
import HelperCore

/// Copies of agent history: what the owner chose, when a copy starts, and the answers about it. The copying is in BackupKit/Copies*.
extension Router {
    static let historyReads: Set = ["history"], historyActs: Set = ["history-set", "chat-ended"]
    static let noCopies = Failure(.appDown, "This helper cannot save chats. Nothing was done.", fix: "Update Mac Agent Helper.")

    func historyPlan() async throws -> HistoryPlan { HistoryPlan(try await hub.setupStore.choices()) }

    // MARK: Reading
    func history(_ who: Who, what: JSONValue? = nil, args: Args = [:]) async throws -> Answer {
        if let what {
            if let w = what.string, Self.keptReads.contains(w) { return try await keptRead(w, args) }
            guard what == "originals" else { throw Failure(.usage, LevelWords.whatInvalid) }
            guard let service = s.copies as? OriginalsService else { throw Self.noCopies }
            let places = await service.places()
            guard places.place != nil, !places.folders.isEmpty else {
                return Answer(req: "", outcome: .notDone, text: places.place != nil && !places.connected ? LevelWords.originalsAway : LevelWords.originalsNone, data: Wire.value(places))
            }
            let lines = places.folders.map { "\(Say.id($0.mac))  \(Say.name($0.tool, max: 40))  \($0.level.rawValue)  \(Say.quote($0.path, max: 400))" }
            return Answer(req: "", text: lines.joined(separator: "\n"), data: Wire.value(places))
        }
        let r = try await historyReport(who); return Answer(req: "", text: Say.fit(Say.history(r), tokens: 500, more: "MacAgentHelper history --json"), data: Wire.value(r), next: r.problems.first?.fix.map { [$0] } ?? [])
    }
    func historyReport(_ who: Who) async throws -> HistoryReport {
        let p = try await setupPicture()
        var plan = HistoryPlan(p.kept)
        plan.narrow(p.marks)
        let status = await s.copies?.status() ?? CopiesStatus(), now = Date(), step = plan.step(await moment(plan, status))
        var wait = plan.on ? status.waitingFor : nil; if wait == nil, case .wait(let w) = step { wait = w }
        var place = status.place; if place == nil, let r = p.config.roots.first(where: { $0.id == plan.place }) { place = CopyPlace(id: r.id, title: Text.safe(r.title, max: 40), kind: r.kind.rawValue, path: r.path, connected: nil, freeBytes: nil, keepFreeBytes: Int64(p.config.defaultKeepFreeGB * 1e9)) }
        var st = status; st.place = place; let paused = await historyPaused(); let n = status.counts
        // The pause holds a change of folder too: said on the move itself, so nobody reads it as still going.
        if plan.on && paused { st.move?.paused = true; st.backup?.move?.paused = true }
        // Keep the local check and wait in their own fields. A checked archive
        // alone does not mean that the requested second copy was verified.
        let summary: (state: String, message: String)
        if let p = status.progress {
            summary = ("running", p.of.map { "\(p.step) \(p.done) of \($0)" } ?? p.step)
        } else if !plan.on {
            summary = ("off", n.versions + n.waiting > 0 ? "Chats aren’t being saved now. What is saved stays." : "Chats aren’t being saved. Nothing is saved until you choose.")
        } else if paused {
            summary = ("paused", "Saving paused. What is saved stays.")
        } else if plan.place == nil {
            summary = ("no_place", "Choose a folder to save chats in.")
        } else if let move = status.move {
            summary = ("moving", move.message)
        } else if let wait {
            summary = ("waiting", wait.text)
        } else if !status.problems.isEmpty || status.failed || n.uncopied > 0 || (status.lastChecked == nil && n.versions > 0) {
            let fallback = n.uncopied == 0 ? "Some chats weren’t saved. It carries on next time." : "Some chats weren’t saved. \(n.uncopied == 1 ? "1 file still needs" : "\(n.uncopied) files still need") saving."
            summary = ("incomplete", status.problems.first?.text ?? status.leftOut.first { $0.why == "changing" }?.text ?? fallback)
        } else if let second = status.backup?.secondCopyIssue {
            summary = (second.state, second.message)
        } else if plan.backup != nil && status.backup == nil {
            summary = ("incomplete", "The second copy’s status is unavailable.")
        } else if status.lastChecked == nil {
            summary = ("waiting", "Nothing saved yet.")
        } else {
            summary = ("checked", n.items == 0 ? "No chats found yet." : "\(n.items == 1 ? "1 file" : "\(n.items) files") saved.")
        }
        let mine = try await hub.setupStore.history(limit: 200).filter { $0.fields.contains { $0.field.hasPrefix("history.") } }, old = await hub.oldBackup
        // The backups from before there was a choice are read and restored, never added to. In the place that is used now there is nothing to say of them.
        let earlier = old?.lastFinished != nil && p.config.libraryRootID != plan.place ? p.config.roots.first { $0.id == p.config.libraryRootID }.map { "Chats saved earlier stay in \(Say.quote($0.title, max: 40))." } : nil
        var r = HistoryReport(mac: hub.macID, on: plan.on, state: summary.state, message: summary.message, status: st, fields: SetupFields.all.filter { $0.group == "history" }.map { p.field($0, for: who) }, next: plan.on && !paused && plan.place != nil ? plan.slot(after: now) : nil, waitingFor: wait, endSignals: await endSignals(), earlier: earlier, changes: Array(mine.prefix(20)), paused: paused)
        r.level = plan.level; if var o = r.originals { for i in o.tools.indices { o.tools[i].text = LevelWords.line(o.tools[i], o.waitingFor) }; r.originals = o }
        r.offer = HistoryOffer(p.kept, chosen: p.marks["history.data"] != nil); return r
    }
    private func endSignals() async -> [String: Date] {
        var o: [String: Date] = [:]; for p in Provider.allCases { if let v = try? await ctx.db.get("history.ended." + p.rawValue), let t = Double(v) { o[p.rawValue] = Date(timeIntervalSince1970: t) } }; return o
    }

    // MARK: When
    /// What must be known before a copy starts by itself. A reading older than two minutes is no reading.
    func moment(_ plan: HistoryPlan, _ st: CopiesStatus, driveBack: Bool = false, lastTry: Date? = nil) async -> HistoryMoment {
        let cell = await hub.host, fresh = cell.at.map { Date().timeIntervalSince($0) < 120 } == true && cell.why == nil ? cell.value : nil, word = fresh?.busyWord
        return HistoryMoment(onPower: fresh?.knownOnBattery.map { !$0 }, wifi: plan.wifi == nil ? .unknown : hub.wifi(), quiet: word == nil || word == "unknown" ? nil : word == "quiet", lastStarted: st.lastStarted, lastTry: lastTry, failed: BackupSchedule.needsRetry(st), chatEnded: await endSignals().values.max(), driveBack: driveBack)
    }
    /// Looked at once a minute. The drive is only asked while copies wait for it, or every ten minutes.
    func copyIfDue(lastTry: Date?, lastLook: Date?) async -> (tried: Bool, looked: Bool) {
        await (s.copies as? KeptHistoryService)?.tidyCleared(); await s.records?.purgeOld()
        // Without a desktop session there is nobody to measure. Without a reading of the last two minutes nobody knows.
        await s.records?.wipe { [hub] in let h = await hub.host; guard let v = h.value, h.why == nil, let at = h.at, abs(at.timeIntervalSinceNow) < 120 else { return false }; return v.ownerIdleSeconds.map { $0 > 300 } ?? true }
        if let f = await hub.ctx.db.file(), DatabaseCare.wantsCopy(f) { await hub.backUp() }
        guard let c = s.copies, let plan = try? await historyPlan(), plan.on, plan.place != nil, await !historyPaused(), await !moves.busy, await !hub.running("backup") else { return (false, false) }
        let st = await c.status()
        let (look, away) = BackupSchedule.check(st, lastLook: lastLook)
        let here = look ? await c.look() : false
        guard case .run(let why) = plan.step(await moment(plan, st, driveBack: away && here, lastTry: lastTry)) else { return (false, look) }
        Task(executorPreference: Lanes.work) { await self.runCopies(why) }; return (true, look)
    }
    /// `reserved`: the caller has begun it already, so nobody else can start it in between.
    func runCopies(_ why: String, reserved: Bool = false) async {
        guard let c = s.copies else { return }; if !reserved { guard await hub.begin("backup") else { return } }
        // Looked at now, not when it was asked for: it may have been paused since, or the Mac may be on battery.
        if let no = await heldBack() { await c.withdraw(no); await hub.note("backup", nil); await hub.refreshBackup(); if why == "asked" { await hub.log("backup", "Saving was asked for and did not start. \(no)") }; return }
        let h = hub, before = await c.status(), st = await c.run(why) { l in Task { await h.progress("backup", l) } }
        await hub.note("backup", nil); await hub.refreshBackup()
        // Said once for each new fault, not again on every try.
        func said(_ s: CopiesStatus) -> String? {
            s.waitingFor?.text ?? s.problems.first?.text ?? s.backup?.secondCopyIssue?.message
        }
        if let trouble = said(st) {
            if trouble != said(before) {
                let uncertain = st.backup?.countsUnavailable == true || st.problems.contains { $0.id == "counts" }
                let lead = uncertain ? "Saving could not be confirmed." : "Not everything was saved."
                await hub.log("backup", "\(lead) \(trouble)", said: Said("event.saved.part"))
            }
        } else if why == "asked" || before.counts.versions != st.counts.versions { await hub.log("backup", "\(Say.n(max(0, st.counts.versions - before.counts.versions), "new version")) saved and checked.", said: Said("event.saved.all")) }
        // Said before anything goes, and again when it has gone.
        if let e = st.expiry, let from = e.from, let n = e.due, e.from != before.expiry?.from { await hub.log("backup", "\(CopyRemoval(count: n, bytes: e.bytes ?? 0).words), will be deleted from \(Say.clock(from)), because older versions are kept for \(Say.n(e.days, "day")). The newest version of each chat stays.") }
        if let r = st.removed, r.at != before.removed?.at { await hub.log("backup", "Deleted \(r.words), kept longer than chosen. The newest version of each chat stays.") }
        // Asked for while the last one was ending: that job runs too.
        if await c.status().job?.state == "accepted", await !historyPaused(), await hub.begin("backup") { return await runCopies("asked", reserved: true) }
        if let i = s.history as? CopyIndexing { _ = await i.index(copies: c, deadline: 60) }
    }
    /// What keeps a copy from starting now, whoever asked for it.
    private func heldBack() async -> String? {
        if await historyPaused() { return "Saving is paused." }; guard let plan = try? await historyPlan() else { return "The choices could not be read." }
        return plan.waits(await moment(plan, CopiesStatus()))?.text
    }
    /// `backup`, whoever asked. Nothing is copied until somebody has said yes, and named a folder.
    func mayBackUp() async throws -> CopyService {
        let plan = try await historyPlan(); guard let copies = s.copies else { throw Self.noCopies }
        guard plan.chosen else { throw Failure(.notMet, "No chats are saved yet. Choose a folder for them first. Nothing was saved.", fix: "MacAgentHelper setup history") }
        guard plan.on else { throw Failure(.notMet, "Saving is paused. Nothing was saved.", fix: "MacAgentHelper history set '{\"enabled\":true}'") }
        guard plan.place != nil else { throw Failure(.notMet, "Choose a folder to save chats in. Nothing was saved.", fix: "MacAgentHelper setup history.place") }
        guard await !historyPaused() else { throw Failure(.notMet, "Saving is paused. Nothing was saved.", fix: "MacAgentHelper backup --resume") }
        // Asked for or not, it keeps to the power and the network that were chosen.
        if let w = plan.waits(await moment(plan, CopiesStatus())) { throw Failure(.notMet, "\(w.text) Nothing was saved yet.", fix: "MacAgentHelper history") }
        return copies
    }
    func historyPaused() async -> Bool { (try? await ctx.db.get("history.paused")) == "1" }
    /// `backup`: starts one, or pauses and resumes them all. The run has its ID before anybody is told it started.
    func backupAct(_ id: String, _ args: Args, _ who: Who, _ title: String) async throws -> Answer {
        switch try args.text("action", max: 20) ?? "start" {
        case "start": break
        case "pause", "resume":
            let pause = args["action"] == "pause"
            guard try await historyPlan().on, let c = s.copies else { throw Failure(.notMet, "Saving chats is not switched on. Nothing was changed.", fix: "MacAgentHelper history") }
            guard await historyPaused() != pause else { return Answer(req: id, text: pause ? "Saving is paused already." : "Saving is not paused.") }
            try await ctx.db.set("history.paused", pause ? "1" : "0"); if pause { await c.stop() } else { Task(executorPreference: Lanes.work) { if (try? await self.mayBackUp()) != nil { await self.runCopies("schedule") } } }
            await hub.refreshBackup(); await hub.log("backup", "\(Say.tool(who.author)) \(pause ? "paused" : "resumed") saving chats.")
            return Answer(req: id, text: pause ? "Saving paused. It stops after the current part. Everything saved stays." : "Saving resumed.", next: [pause ? "MacAgentHelper backup --resume" : "MacAgentHelper history"])
        default: throw Failure(.usage, "Use pause or resume. Nothing was changed.", fix: "MacAgentHelper history --help")
        }
        let c = try await mayBackUp()
        // Begun first, in one step: two that ask together get one job, and only one of them is told that it started.
        var mine = await hub.begin("backup"); let j: CopyJob
        do { j = try await c.accept("asked") } catch { if mine { await hub.note("backup", nil) }; throw error }
        if !mine { mine = await hub.begin("backup") }       // the one that was running has just ended
        let data: JSONValue = .object(["jobID": .string(j.id), "state": .string(j.state), "job": Wire.value(j)])
        guard mine else { return Answer(req: id, text: "Chats are already being saved on \(title).", data: data, next: ["MacAgentHelper history"]) }
        Task(executorPreference: Lanes.work) { await self.runCopies("asked", reserved: true) }; await hub.log("backup", "\(Say.tool(who.agent)) started saving chats.")
        return Answer(req: id, text: "Saving started on \(title). It runs in the background.", data: data, next: ["MacAgentHelper history"])
    }

    /// Beside a new number of days, before and after it is saved: what it would and would not delete.
    func keepNote(_ days: JSONValue??) async -> [String] {
        guard let d = days??.double, d >= 1, d <= 36500, let c = s.copies else { return [] }; let n = Int(d)
        guard let x = try? await c.older(than: n) else { return ["How many older versions there are could not be read. Nothing is deleted now."] }
        return ["  \(x.count == 0 ? "No older version is" : "Already older than that: \(x.words). They were saved before this choice, so they stay. None is") deleted now.".replacingOccurrences(of: "None is deleted now", with: "Nothing is deleted now"),
                "  Versions saved from now on go \(Say.n(n, "day")) after they were checked, once there is a newer one. How many, and how much space, is said a day before the first ones go. The newest version of each chat always stays."]
    }

    // MARK: Changing
    func historySet(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        let action = try args.text("action") ?? "set", allowed: Set<String> = switch action { case "set": ["action", "values", "dry_run", "owner_said"]; case "undo", "cancel", "leave": ["action", "id"]; case "delete-expired": ["action", "count"]; default: ["action"] }
        if let k = args.keys.sorted().first(where: { !(Self.clears[action] ?? allowed).contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with history \(Say.quote(action, max: 20)). Nothing was changed.", fix: "MacAgentHelper history --help") }
        guard let copies = s.copies else { throw Self.noCopies }; if Self.clears[action] != nil { return try await keptAct(id, action, args, who) }
        switch action {
        case "set":
            guard case .object(let o)? = args["values"], !o.isEmpty else { throw Failure(.usage, "Name what to change. Nothing was changed.", fix: "MacAgentHelper history --help") }
            var a: Args = ["action": "set", "values": .object(try Self.fields(o, now: try await historyPlan()))]; a["dry_run"] = args["dry_run"]; a["owner_said"] = args["owner_said"]
            var r = try await setupSet(id, a, who)
            if try args.flag("dry_run") != true { let now = try await historyReport(who); r.text += "\n" + now.message + (now.next.map { " Next save \(Say.clock($0))." } ?? "") }
            return r
        case "undo":
            let list = try await hub.setupStore.history(limit: 200)
            func ours(_ c: SetupChange) -> Bool { c.fields.contains { $0.field.hasPrefix("history.") } }
            let named = try args.changeID("MacAgentHelper history")
            if let named, let c = try await hub.setupStore.change(named), !ours(c) { throw Failure(.usage, "\(named) did not change agent history. Nothing was changed.", fix: "MacAgentHelper setup undo \(named)") }
            guard let c = named != nil ? try await hub.setupStore.change(named!) : list.first(where: { !$0.undone && $0.undoes == nil && (who.owner || !$0.person) && ours($0) }) else { throw Failure(.notFound, "There is no change to agent history to undo. Nothing was changed.", fix: "MacAgentHelper history") }
            return try await setupSet(id, ["action": "undo", "id": .string(c.id)], who)
        case "cancel":
            let now = await copies.status(); guard let m = now.move ?? now.backup?.move, try args.changeID("MacAgentHelper history").map({ $0 == m.id }) ?? true else { throw Failure(.usage, "The folder for saved chats is not being changed. Nothing was changed.") }
            guard let c = try await hub.setupStore.history(limit: 200).first(where: { !$0.undone && $0.fields.contains { ["history.place", "history.keep"].contains($0.field) } }) else { throw Failure(.notFound, "There is no change to stop. Nothing was changed.") }
            await copies.stop(); try? await (copies as? KeptHistoryService)?.wantsMove(to: nil)
            // Only the folder goes back. Other choices made in the same change stay.
            if c.fields.allSatisfy({ ["history.place", "history.keep", "history.on"].contains($0.field) }) { var r = try await setupSet(id, ["action": "undo", "id": .string(c.id)], who); if r.error == nil { r.text = "Folder unchanged. Chats already saved in the other folder stay there.\n" + r.text }; return r }
            guard who.owner || !c.person else { throw Failure(.ownerOnly, "The owner made that change, so only the owner can stop it. Nothing was changed.") }
            return try await changeSetup(m.from == HistoryPlan.here ? ["history.keep": true] : ["history.place": .string(m.from)], who, said: nil, dry: false, trusted: true)
        case "leave":
            let now = await copies.status(); guard let m = now.move ?? now.backup?.move, try args.text("id", max: 40).map({ $0 == m.id }) ?? true else { throw Failure(.usage, "The folder for saved chats is not being changed. Nothing was changed.") }
            let st = try await copies.leave(); await hub.refreshBackup(); await hub.log("backup", "\(Say.tool(who.author)) chose to use the new folder for saved chats now.")
            let byHand = try await historyPlan().onlyWhenAsked; if (try? await mayBackUp()) != nil { Task(executorPreference: Lanes.work) { await self.runCopies(byHand ? "retry" : "asked") } }
            return Answer(req: "", text: "Chats are now saved in \(Say.quote(st.place?.title ?? "the new folder", max: 40)). Earlier saved chats stay where they are.\(byHand ? " Nothing is saved there until you ask." : "")", data: Wire.value(try await historyReport(who)))
        case "delete-expired":
            // First how many and how much. Then the same number has to come back, so nothing goes that was not said.
            let x = try await copies.expired(); guard x.count > 0 else { return Answer(req: "", text: "No version has expired. Nothing was deleted.", data: Wire.value(x)) }
            guard let c = try args.num("count"), Int(exactly: c) == x.count else { return Answer(req: "", outcome: .notDone, text: "This would delete \(x.words), for good. The newest version of each chat stays, and so do the original files. Nothing was deleted yet.", data: Wire.value(x), next: ["MacAgentHelper history delete-expired \(x.count) --owner"]) }
            let n = try await copies.deleteExpired(x.count); await hub.refreshBackup(); guard n > 0 else { return Answer(req: "", outcome: .notDone, text: "Something changed meanwhile. Nothing was deleted. Ask again.", next: ["MacAgentHelper history delete-expired --owner"]) }
            await hub.log("backup", "The owner deleted \(x.words).")
            return Answer(req: "", text: "Deleted \(x.words). Original files were not touched.")
        default: throw Failure(.usage, "There is no history command called \(Say.quote(action, max: 20)). Nothing was changed.", fix: "MacAgentHelper history --help")
        }
    }
    /// The short names of `MacAgentHelper history set`, as the set-up fields they stand for.
    static func fields(_ o: [String: JSONValue], now: HistoryPlan) throws -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        func put(_ f: String, _ v: JSONValue) throws { guard out[f] == nil else { throw Failure(.usage, "\(f) is there twice. Nothing was changed.") }; out[f] = v }
        func kinds(_ v: JSONValue, _ none: JSONValue) throws -> JSONValue {
            if v == .null { return "same" }; let list: [JSONValue]
            // Something that is not a list must never read as "keep nothing".
            if case .array(let a) = v { list = a } else if let w = v.string?.trimmingCharacters(in: .whitespaces), !w.isEmpty { list = w.lowercased() == "none" ? [] : w.split(separator: ",", omittingEmptySubsequences: false).map { .string($0.trimmingCharacters(in: .whitespaces)) } } else { throw Failure(.usage, "keep needs a list for each, such as [\"chats\"]. Use [] for nothing. Nothing was changed.") }
            return list.isEmpty ? none : .array(list.map { $0.string.flatMap(HistoryKind.named).map { .string($0.rawValue) } ?? $0 })
        }
        for (k, v) in o.sorted(by: { $0.key < $1.key }) {
            switch k {
            case "enabled": try put("history.on", v)
            case "here": try put("history.keep", v)
            case "to": try put("history.place", v)
            case "hours": try put("history.every_h", v == .null ? .number(0) : v)
            case "from": try put("history.from", v)
            case "afterEnd": try put("history.after_chat", v)
            case "wifi": try put("history.wifi", v)
            case "days": try put("history.keep_days", v)
            case "maxGB": try put("history.max_gb", v)
            case "level": try put("history.level", v)
            case "away": try put("history.away", v)
            case "mains", "quiet":
                guard let b = v.bool else { throw Failure(.usage, "\(k) is true or false. Nothing was changed.") }; let word = k == "mains" ? "power" : "quiet"
                var w = Set<String>(); if case .array(let a)? = out["history.when"] { w = Set(a.compactMap(\.string)) } else { if now.power { w.insert("power") }; if now.quiet { w.insert("quiet") } }
                if b { w.insert(word) } else { w.remove(word) }; out["history.when"] = .array(w.sorted().map(JSONValue.string))
            case "keep":
                guard case .object(let who) = v, !who.isEmpty else { throw Failure(.usage, "keep names all, claude, codex or antigravity, each with a list. Nothing was changed.", fix: #"MacAgentHelper history set '{"keep":{"all":["chats","subagents"]}}'"#) }
                for (p, list) in who { if p == "all" { guard list != .null else { throw Failure(.usage, "all needs a list. Nothing was changed.") }; try put("history.data", try kinds(list, .array([]))) } else if Provider(rawValue: p) != nil { try put("history.data_" + p, try kinds(list, "none")) } else { throw Failure(.usage, "\(Say.quote(p, max: 20)) is not a provider. Nothing was changed.", fix: "Use all, claude, codex or antigravity.") } }
            case _ where k.hasPrefix("history."): try put(k, v)
            default: throw Failure(.usage, "Changes not saved. Check \(Say.quote(k, max: 30)). Nothing was changed.", fix: "MacAgentHelper history --help")
            }
        }
        return out
    }
    /// After a set-up change that touched agent history.
    func historyChanged() async {
        guard let c = s.copies, let plan = try? await historyPlan() else { return }
        if !plan.on { await c.stop() } else { await c.choicesChanged() }; await hub.refreshBackup()
    }

    /// What was never chosen is shown as what applies.
    static func show(_ id: String, _ v: JSONValue?) -> String { let s = SetupFields.byID[id]; return show(s?.group == "history" && (v == nil || v == .null) ? s?.fallback : v) }

    // MARK: A chat ended
    /// From a tool's own hook. Silence is never taken for an end.
    func chatEnded(_ args: Args, _ who: Who) async throws -> Answer {
        guard let p = Provider(rawValue: try args.text("tool", max: 20) ?? who.agent) else { throw Failure(.usage, "tool must be claude, codex or antigravity. Nothing was done.") }
        try await ctx.db.set("history.ended." + p.rawValue, "\(Date().timeIntervalSince1970)")
        let plan = try await historyPlan(); return Answer(req: "", text: plan.on && plan.afterChat ? "Noted. The chat will be saved soon." : "Noted.")
    }

    // MARK: Restoring
    func restoreCopy(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        let folder = try args.exact("folder"), what = try args.exact("id"), mac = try args.text("mac", max: 60)
        // Another Mac's chats are its own until both agree. A Mac that is gone cannot, so a person may name it.
        guard mac == nil || who.owner else { throw Failure(.ownerOnly, "Only a person can restore what another Mac saved. Nothing was restored.", fix: "Ask the owner to run it.") }
        guard folder.hasPrefix("/") else { throw Failure(.usage, "The folder must be complete, starting with /. Nothing was restored.") }
        let to = URL(fileURLWithPath: folder); var u: URL, lacks: RestoredChat?
        if let c = s.copies { do { let r = try await c.restored(what, to: to, mac: mac); u = r.folder; lacks = r } catch let f as Failure where f.code == .notFound {
            do { u = try await s.backup.restore(what, to: to, mac: mac) } catch { throw Self.notRestored(what, f, older: error, has: await ctx.config.value.libraryRootID != nil) } } } else { u = try await s.backup.restore(what, to: to, mac: mac) }
        await hub.log("backup", "A saved chat was restored to a new folder.")
        return Answer(req: id, text: "Restored to \(Say.quote(u.path, max: 300)). Existing files unchanged. You can read the chat. It may not reopen in the app." + (lacks?.words.map { " " + $0 } ?? ""), data: .object(["path": .string(u.path), "missing": .array((lacks?.missing ?? []).map { .string($0.rawValue) })]))
    }
    /// Why a chat was not found. Without an older backup, that backup's missing folder is not the reason.
    static func notRestored(_ asked: String, _ copies: Failure, older: Error, has: Bool) -> Error { asked.hasPrefix("v_") || !has ? copies : older }
    /// A place that holds the copies in use stays on the list.
    func refusePlaceInUse(_ r: String) async throws {
        if await s.copies?.waits(for: r) == true { throw Failure(.notMet, "Saved chats still wait on this Mac for that folder. Nothing was removed.", fix: "Connect its drive, then run MacAgentHelper backup") }
        let st = await s.copies?.status(); guard let plan = try? await historyPlan(), plan.place == r || st?.place?.id == r || st?.move?.to == r else { return }
        throw Failure(.notMet, "That folder holds your saved chats. Nothing was removed.", fix: "Choose another folder first: MacAgentHelper setup history.place")
    }

    // MARK: The week and finding
    func historyWeek(_ end: Date) async -> HistoryWeek? {
        guard let c = s.copies, let plan = try? await historyPlan(), plan.chosen, let span = Calendar.current.dateInterval(of: .weekOfYear, for: end), var w = try? await c.week(span) else { return nil }
        let next = plan.on ? plan.slot(after: Date()) : nil
        w.changes = ((try? await hub.setupStore.history(limit: 200)) ?? []).filter { span.contains($0.at) && $0.fields.contains { $0.field.hasPrefix("history.") } }.prefix(20).map { c in
            let parts = c.fields.filter { $0.field.hasPrefix("history.") }.map { "\(SetupFields.byID[$0.field]?.title.lowercased() ?? $0.field) to \(Self.show($0.after))" }
            return .init(at: c.at, text: "\(Say.tool(c.by)) \(c.undoes == nil ? "changed" : "undid") \(parts.joined(separator: ", "))." + (c.fields.contains { $0.field == "history.every_h" } && !c.undone && next != nil ? " Next save \(Say.clock(next!))." : "")) }
        return w
    }
    private static let savedPlaces = SameLook()
    func historyFind(_ args: Args) async throws -> Answer {
        if let k = args.keys.sorted().first(where: { !["q", "saved", "provider", "mac", "date", "limit"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with finding saved chats.", fix: "MacAgentHelper find --help") }
        guard let h = s.history as? CopyIndexing else { throw Self.noCopies }
        let p = try args.text("provider", max: 20); if let p, Provider(rawValue: p) == nil { throw Failure(.usage, "provider must be claude, codex or antigravity.") }
        var day: DateInterval?; if let d = try args.text("date", max: 10) {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false; guard let t = f.date(from: d) else { throw Failure(.usage, "date is a day such as 2026-12-12.") }; day = Calendar.current.dateInterval(of: .day, for: t) }
        let limit = Int(min(100, max(1, try args.num("limit") ?? 20))), find = CopySearch(words: try args.text("q", max: 200), provider: p, mac: try args.text("mac", max: 60), day: day, limit: limit)
        let kept = Paths.base.appending(path: "SavedHistory").path, roots = await ctx.config.value.roots + [StorageRoot(id: HistoryPlan.here, title: "This Mac", kind: .local, driveID: nil, path: kept)]
        // Whether each folder can be read now is asked quickly, and not guessed. A folder that does not answer is away.
        var here = Set<String>()
        for r in roots { let p = r.path; if await Self.savedPlaces.ask(p, 1, { FileManager.default.isReadableFile(atPath: p + "/history") }) == true { here.insert(r.id) } }
        let places = here, titles = Dictionary(roots.map { ($0.id, Text.safe($0.title, max: 40)) }, uniquingKeysWith: { a, _ in a })
        let r = try await within(8, ends: true) { try await h.find(copies: find, here: places, titles: titles) }
        return Answer(req: "", text: Say.fit(Say.found(r), tokens: 700, more: "Add --provider, --mac or --date."), data: Wire.value(r), next: r.items.first.map { ["MacAgentHelper restore \($0.id) --to FOLDER"] } ?? [])
    }
}

extension Hub {
    /// The network's name needs the owner's leave in Location Services. Without it, nothing is guessed.
    /// Nor waited for longer than a second: copies are looked at once a minute, and a Wi-Fi service that does not answer must not stop that.
    nonisolated func wifi() -> HistoryMoment.Wifi { Self.air.now() ?? .unknown }
    private static let air = LateAnswer<HistoryMoment.Wifi> {
        guard let i = CWWiFiClient.shared().interface() else { return HistoryMoment.Wifi.none }
        if let n = i.ssid() { return .name(n) }; return i.powerOn() && i.wlanChannel() != nil ? .unknown : HistoryMoment.Wifi.none
    }
}
extension Say {
    static func history(_ r: HistoryReport) -> [String] {
        func field(_ k: String) -> String { Router.show(r.fields.first { $0.id == k }?.value) }
        var l = [r.message]
        l += r.originals?.tools.compactMap(\.text) ?? []; if let w = LevelWords.why(r.originals?.waitingFor) { l.append(w) }
        if let p = r.place { l.append("Folder: \(quote(p.title, max: 40)), \(p.kind)\(p.connected == false ? ", disconnected" : "")\(p.freeBytes.map { ", \(Text.bytes($0)) free" } ?? "").") }
        let kept = Provider.allCases.map { p in (p, r.kinds.filter { $0.provider == p && $0.kept }.map { $0.title.lowercased() }) }.filter { !$0.1.isEmpty }; if !kept.isEmpty { l += kept.map { "\($0.0.title): \($0.1.joined(separator: ", "))." } }
        if r.on { l.append(field("history.every_h") == "0" ? "Saved only when asked." : "Every \(field("history.every_h")) hours from \(field("history.from"))\(field("history.after_chat") == "on" ? ", and after a chat ends" : "").\(r.next.map { " Next \(clock($0))." } ?? "")") }
        let n = r.counts
        let known = !r.problems.contains { $0.id == "counts" || $0.id == "state" }
        if known, n.versions + n.waiting + n.uncopied > 0 {
            l.append("\(n.items) checked, \(n.versions) versions, \(n.waiting) waiting on this Mac, \(n.uncopied) not saved yet, \(Text.bytes(n.bytes)). Last check \(age(r.lastChecked)).")
        }
        if let b = r.backup {
            let unavailable = b.countsUnavailable
            let driveAway = b.waitingFor?.what == "drive"
            if let checked = b.lastChecked {
                if unavailable || driveAway {
                    l.append("Last check of the second copy \(clock(checked)).")
                } else {
                    l.append(KeptWords.fill(KeptWords.backupOn, ["n": "\(b.chats)", "size": Text.bytes(b.counts.bytes), "time": clock(checked)]))
                }
            }
            if driveAway, b.waitingFor?.text != r.message {
                if let place = b.place {
                    l.append(KeptWords.fill(KeptWords.backupAway, ["place": quote(place.title, max: 40)]))
                } else { l.append("Waiting for the second drive.") }
            } else if let wait = b.waitingFor, !unavailable, wait.text != r.message {
                l.append(wait.text)
            }
            if let issue = b.secondCopyIssue, !l.contains(issue.message), b.waitingFor == nil { l.append(issue.message) }
            for problem in b.problems where !l.contains(problem.text) && !(unavailable && problem.id == "behind") {
                l.append(problem.text)
            }
            if let m = b.move { l.append(m.message) }
        }
        if let w = r.waitingFor, w.text != r.message { l.append(w.text) }; if let g = r.gap { l.append("Oldest gap from \(clock(g.from)).") }; l += r.problems.map(\.text).filter { $0 != r.message } + r.leftOut.map(\.text)
        if let o = r.offer { l.append("\(o.text) Ask the owner. With a yes: MacAgentHelper history set '{\"keep\":{\"all\":[\(o.data.map { "\"\($0.rawValue)\"" }.joined(separator: ","))]}}' --owner-said \"THEIR WORDS\"") }
        if known, n.gone > 0 { l.append("\(n.gone == 1 ? "1 original has" : "\(n.gone) originals have") gone. Earlier versions are kept.") }
        if let m = r.move, m.message != r.message { l.append(m.message) }; if let e = r.expiry { l.append("Older versions are kept for \(Say.n(e.days, "day")). The newest version of each chat always stays." + (e.from.map { f in " From \(clock(f)): \(CopyRemoval(count: e.due ?? 0, bytes: e.bytes ?? 0).words) to delete." } ?? "")) }; if let g = r.removed, let t = g.at { l.append("Last deleted: \(g.words), \(clock(t)).") }; if let e = r.earlier { l.append(e) }
        if let c = r.changes.first(where: { !$0.undone }) { l.append("Last change \(c.id) by \(tool(c.by)), \(clock(c.at)).") }
        return l
    }
    static func found(_ r: HistoryFound) -> [String] {
        guard !r.items.isEmpty else { return [r.note ?? "No matches. Clear filters."] }
        return r.items.flatMap { i in ["\(id(i.id)) \(quote(i.title)) \(tool(i.provider)), \(quote(i.mac, max: 30))\(i.lastAt.map { ", \(clock($0))" } ?? ""), \(n(i.versions.count, "version"))\(i.here ? "" : ". This saved chat is on a drive that is away. Reconnect \(quote(i.place ?? "the drive", max: 40))")"] + (i.snippet.map { ["  " + quote($0, max: 160)] } ?? []) } + (r.note.map { [$0] } ?? [])
    }
}
