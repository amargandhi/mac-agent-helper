import Foundation
import HelperCore

extension Who {
    /// The name kept beside a change. "owner" only when that was proved.
    var author: String { owner ? "owner" : agent == "owner" ? "unknown" : agent }
}

/// Every change has a way back until the last one is made.
private struct WayBack: Sendable {
    var steps: [(what: String, back: @Sendable () async throws -> Void)] = [], holdsSync = false
    mutating func add(_ what: String, _ back: @escaping @Sendable () async throws -> Void) { steps.append((what, back)) }
    /// What could not be put back.
    func all() async -> [String] { var bad: [String] = []; for s in steps.reversed() { do { try await s.back() } catch { bad.append("\(s.what) (\(Router.failed("", error).text))") } }; return bad }
}

extension Router {
    func setupSet(_ id: String, _ args: Args, _ asker: Who) async throws -> Answer {
        var who = asker; if who.owner, try args.flag("cloud") == true { who.cloud = true }
        let action = try args.text("action") ?? "set"
        let allowed: Set<String> = switch action { case "set": ["action", "values", "dry_run", "each", "owner_said", "if_revision", "cloud"]; case "ask": ["action", "values", "each", "dry_run", "owner_said", "if_revision"]; case "undo", "approve", "decline": ["action", "id"]; case "step": ["action", "text"]; case "reach": ["action", "place"]; case "retry": ["action", "owner_said", "agent", "run", "started_at"]; case "stop": ["action", "agent", "run", "started_at", "id"]; default: ["action"] }
        if let k = args.keys.sorted().first(where: { !allowed.contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with setup \(Say.quote(action, max: 20)). Nothing was changed.", fix: "MacAgentHelper setup --help") }
        if !who.owner, ["set", "ask", "retry", "undo", "step", "done"].contains(action), await hub.desk.isStopped(agent: who.author, run: who.run) { throw Failure(.ownerOnly, "The owner stopped this set-up. Nothing was changed.", fix: "Ask the owner before going on.") }
        // Whose set-up the person was looking at when they pressed the button. By now it may be another one.
        let shown = try args.text("agent").map { SetupDesk.Shown(agent: $0, run: args["run"]?.string, startedAt: try args.date("started_at")) }, ended = Failure(.notMet, "That set-up has already ended. Nothing was changed.", fix: "MacAgentHelper setup status", retry: "no")
        switch action {
        case "retry":
            if let shown { guard let p = await hub.desk.current(), shown.is(p) else { throw ended } }
            // Another agent's list is not this one's to try.
            guard let p = await hub.desk.current(), shown?.is(p) ?? true, let f = p.failed, who.owner || p.agent == who.author && p.run == who.run else { return Answer(req: "", text: "Nothing is waiting to be tried again.") }
            let v = Dictionary(f.map { ($0.field, $0.value) }, uniquingKeysWith: { $1 })
            if who.owner { return try await setupEach(v, who, said: nil, again: true) }
            var a: Args = ["values": .object(v), "each": true]; a["owner_said"] = args["owner_said"]; return try await ask(a, who)        // it may have been a person who said yes the first time
        case "stop":
            guard who.owner else { throw Failure(.ownerOnly, "Only the owner can stop a set-up. Use done when you have finished.") }
            var did = await hub.desk.stop(shown); let id = try args.text("id", max: 40)
            if let a = try await hub.setupStore.asked()?.ask, shown.map({ $0.agent == a.by && $0.run == a.run && (a.run != nil || id == a.id || did) }) ?? true, try await hub.setupStore.turn(a.id, from: .waiting, to: .stopped) { await hub.desk.stop(agent: a.by, run: a.run); did = true }
            await refreshSetup(); if !did, shown != nil { throw ended }
            return Answer(req: "", text: did ? "Set-up stopped. Saved choices stay." : "No agent is setting up this Mac now.")
        case "set":
            guard case .object(let v)? = args["values"], !v.isEmpty else { throw Failure(.usage, "Name at least one field and its value. Nothing was changed.", fix: "MacAgentHelper setup --help") }
            let dry = try args.flag("dry_run") ?? false, each = try args.flag("each") ?? false, seen = try args.text("if_revision", max: 20), said = try args.text("owner_said")
            return each && !dry ? try await setupEach(v, who, said: said, seen: seen) : try await changeSetup(v, who, said: said, dry: dry, seen: seen)
        case "ask": return try await ask(args, who)
        case "approve": return try await approve(args.need("id", max: 40), who)
        case "decline": return try await decline(args.text("id", max: 40), who)
        case "reach":
            guard who.owner else { throw Failure(.ownerOnly, "Only the owner can do this. Nothing was done.") }
            return try await reach(args.need("place", max: 1000))
        case "undo":
            return try await undoSetup(try args.changeID("MacAgentHelper setup history"), who)
        case "history":
            let all = try await hub.setupStore.history(limit: 100), lines = all.map(Self.words)
            return Answer(req: "", text: Say.fit(lines.isEmpty ? ["No set-up changes yet."] : lines, tokens: 500, more: "Add --json for all of it."), data: Wire.value(all))
        case "step":
            let t = try args.need("text", max: 80); guard !SecretText.found(in: t) else { throw Failure(.usage, "That looks as if it holds a login, key or address. Nothing was shown.") }
            await hub.desk.note(agent: who.author, run: who.run, step: t); await refreshSetup(); return Answer(req: "", text: "Shown in the app.")
        case "done":
            let p = try await setupPicture(); if !who.owner, p.asked?.state == .waiting, try await hub.setupStore.asked()?.who == who.key { throw Failure(.notMet, "The owner has not answered your request yet. Set-up is not finished.", fix: "MacAgentHelper setup status") }
            // A yes to this caller's choices covers the end of the set-up they were for.
            let trusted = try await hub.setupStore.wasApproved(who.key), may = who.owner || p.access >= .manage || trusted || p.mayEnd(who)
            if may, !p.config.setupDone { _ = try await changeSetup(["setup.done": true], who, said: nil, dry: false, trusted: true) }
            if who.owner { await hub.desk.close() } else { await hub.desk.note(agent: who.author, run: who.run, finished: true) }; await refreshSetup()
            let left = p.left.filter { $0.who == "person" }, bad = await hub.desk.current()?.failed ?? []
            return Answer(req: "", text: (["Set-up finished on \(Text.safe(p.config.macTitle, max: 30))." + (may || p.config.setupDone ? "" : " The app still offers set-up, because this level cannot turn that off.")] + (left.isEmpty ? [] : ["Left for the owner:"] + left.map { "  \($0.what)" }) + bad.map { "Did not work: \($0.field). \($0.why)" }).joined(separator: "\n"), data: Wire.value(left), next: bad.isEmpty ? [] : ["MacAgentHelper setup retry"])
        default: throw Failure(.usage, "There is no setup action called \(Say.quote(action, max: 20)). Nothing was changed.", fix: "MacAgentHelper setup --help")
        }
    }

    // MARK: One group at a time
    /// Wrong values still change nothing. After that each group stands alone: one Mac that does not reply does not hold up the rest.
    func setupEach(_ v: [String: JSONValue], _ who: Who, said: String?, seen: String? = nil, again: Bool = false, asked: SetupRequest? = nil) async throws -> Answer {
        var seen = seen, changes: [String] = []; _ = try await changeSetup(v, who, said: said, dry: true, seen: seen, asked: asked)
        var done: [String] = [], failed: [SetupFailed] = [], lines: [String] = [], last: Failure?, tried: [String] = [], skipped: [String] = [], partly = false
        let by = asked?.by ?? who.author, run = asked != nil ? asked?.run : who.run        // whose choices they are, also when a person says yes to them
        for g in SetupFields.groups { let part = v.filter { SetupFields.resolve($0.key)?.spec.group == g.id }; guard !part.isEmpty else { continue }
            if !who.owner || asked != nil, await hub.desk.isStopped(agent: by, run: run) { skipped += part.keys.sorted(); continue }; tried += part.keys
            do { let a = try await changeSetup(part, who, said: said, dry: false, seen: seen, again: again, asked: asked); if let c = a.data?["id"]?.string { changes.append(c); if seen != nil { seen = c } }; lines.append(a.text); partly = partly || a.outcome == .partial; done += part.keys.sorted() }
            catch { let f = Self.failed("", error); last = f.error; failed += part.sorted { $0.key < $1.key }.map { SetupFailed($0.key, $0.value, why: f.text) }; lines.append("\(g.title) not changed. \(f.text)") } }
        if !skipped.isEmpty { lines.append("The owner stopped this set-up. Not tried: \(skipped.joined(separator: ", "))."); if done.isEmpty, last == nil { last = Failure(.ownerOnly, lines.last!) } }
        await hub.desk.tried(tried, done: done.compactMap { SetupFields.resolve($0)?.spec.id }, failed: failed, agent: who.author, run: who.run, inPlace: again || who.owner); await refreshSetup()
        return Answer(req: "", outcome: failed.isEmpty && skipped.isEmpty && !partly ? .complete : done.isEmpty ? .notDone : .partial, text: lines.joined(separator: "\n"), data: .object(["done": .array(done.map(JSONValue.string)), "failed": Wire.value(failed), "skipped": .array(skipped.map(JSONValue.string)), "changes": .array(changes.map(JSONValue.string))]), next: failed.isEmpty ? [] : ["MacAgentHelper setup retry"], error: done.isEmpty ? last : nil)
    }

    // MARK: Undo
    private func undoSetup(_ id: String?, _ who: Who) async throws -> Answer {
        let store = hub.setupStore
        guard let c = if let id { try await store.change(id) } else { try await store.history().first(where: { !$0.undone && $0.undoes == nil && (who.owner || !$0.person) }) } else { throw Failure(.notFound, id == nil ? "There is no change to undo. Nothing was changed." : "There is no change with that id. Nothing was changed.", fix: "MacAgentHelper setup history") }
        guard !c.undone else { throw Failure(.usage, "\(c.id) was already undone. Nothing was changed.", fix: "MacAgentHelper setup history") }
        guard who.owner || !c.person else { throw Failure(.ownerOnly, "The owner made that change, so only the owner can undo it. Nothing was changed.") }
        if let verb = c.service, let own = c.serviceID {        // it checks its own changes, and may have changed more than the fields say
            let a: Args = ["action": "undo", "id": .string(own)]; try await checkAccess(verb, a, who); return try await noting(verb, a, who) { try await perform("", verb, a, who) }
        }
        guard !c.fields.isEmpty else { throw Failure(.usage, "That change is undone another way. Nothing was changed.", fix: c.undo ?? "MacAgentHelper setup history") }
        let back = Dictionary(uniqueKeysWithValues: c.fields.map { ($0.field, $0.before ?? .null) })
        return try await changeSetup(back, who, said: nil, dry: false, undoing: c)
    }
    /// For a map, only the keys that changed. A name that is not there is null.
    static func part(_ v: JSONValue?, of s: SetupSpec, like: JSONValue?) -> JSONValue? {
        guard s.kind == .map, case .object(let keys)? = like else { return v }
        return .object(Dictionary(uniqueKeysWithValues: keys.keys.map { ($0, v?[$0] ?? .null) }))
    }

    // MARK: Set
    /// Checks everything, then changes everything or puts back what it had changed.
    /// `seen`: the newest change when it was asked for. `again`: the caller keeps the list of what an agent did.
    func changeSetup(_ raw: [String: JSONValue], _ who: Who, said: String?, dry: Bool, undoing: SetupChange? = nil, seen: String? = nil, again: Bool = false, trusted: Bool = false, asked: SetupRequest? = nil) async throws -> Answer {
        if dry { return try await changing(raw, who, said: said, dry: true, undoing: undoing, seen: seen, again: again, trusted: trusted, asked: asked).answer }
        var ids = Set(raw.keys.compactMap { SetupFields.resolve($0)?.spec.id })
        // These are checked against each other: the VPN may go through a Mac on the list, and a folder may be taken with the choice of it.
        if ids.contains(where: { $0.hasPrefix("vpn.") || $0 == "macs.others" }) { ids.formUnion(Self.whole("vpn")) }; if ids.contains(where: { $0.hasPrefix("history.") }) { ids.formUnion(Self.whole("history")) }
        return try await holding(ids) { try await changing(raw, who, said: said, dry: false, undoing: undoing, seen: seen, again: again, trusted: trusted, asked: asked).answer }
    }
    private static func whole(_ group: String) -> [String] { SetupFields.all.filter { $0.group == group }.map(\.id) }
    func holding(_ ids: Set<String>, _ go: () async throws -> Answer) async throws -> Answer {
        let desk = hub.desk; try await desk.begin(ids)
        do { let a = try await go(); await desk.end(ids); return a } catch { await desk.end(ids); throw error }
    }

    /// `trusted`: a person said yes to it. `asking`: only what a person would be asked, so the level does not count. `asked`: what they said yes to.
    func changing(_ raw: [String: JSONValue], _ who: Who, said: String?, dry: Bool, undoing: SetupChange? = nil, seen: String?, again: Bool = false, trusted: Bool = false, asking: Bool = false, asked: SetupRequest? = nil) async throws -> (answer: Answer, parts: [SetupChange.Part], same: [SetupChange.Part]) {
        if let seen, try await hub.setupStore.history(limit: 1).first?.id ?? "none" != seen { throw Failure(.notMet, "The settings changed since you read them. Nothing was changed.", fix: "Read them again: MacAgentHelper setup --json", retry: "safe") }
        let old = try await setupPicture()
        if let u = undoing {
            guard try await hub.setupStore.change(u.id)?.undone == false else { throw Failure(.usage, "\(u.id) was already undone. Nothing was changed.", fix: "MacAgentHelper setup history") }
            for f in u.fields { let s = SetupFields.byID[f.field], now = s.flatMap(old.value)
                guard let s, Self.part(now, of: s, like: f.after) == f.after,
                      s.config?.storage(old.config) == f.storedAfter else { throw Failure(.failed, "\(f.field) was changed again later. Nothing was changed.", fix: "Undo the later change first: MacAgentHelper setup history") } }
        }
        // A yes counts only for what was on the screen.
        if let asked, raw.keys.contains(where: { k in asked.fields.contains { $0.field == k && Self.now($0, old) != $0.before } }) || (asked.same ?? []).contains(where: { Self.now($0, old) != $0.after }) { throw Self.stale }
        var want: [String: JSONValue?] = [:], maps: [String: [String: JSONValue]] = [:], wrong: [Failure] = []
        // 1. Read every value.
        for (name, v) in raw.sorted(by: { $0.key < $1.key }) {
            do {
                guard let (s, key) = SetupFields.resolve(name) else { throw Failure(.usage, "There is no field called \(Say.quote(name, max: 40)). Nothing was changed.", fix: "MacAgentHelper setup --json lists them.") }
                if asking { try Self.mayAsk(s, old, v) } else if !who.owner, !trusted { try Self.mayChange(s, old, v, who, said: said, undoing: undoing != nil) }
                let input = key.map { JSONValue.object([$0: v]) } ?? v
                if s.id == "accounts.names", case .object(let edits) = input {
                    let shared = Accounts.nameIDs(old.accounts).shared
                    if edits.keys.contains(where: { shared.contains($0.trimmingCharacters(in: .whitespaces)) }) {
                        throw Failure(.ambiguous, "More than one account uses that ID. Nothing was changed.", fix: "MacAgentHelper setup accounts.names")
                    }
                }
                if undoing != nil { want[s.id] = .some(v == .null ? nil : v); continue }
                let read: JSONValue? = if s.id == "awake.mode", let t = v.string, t.hasPrefix("until ") { .string(t) } else { try SetupFields.tidy(input, for: s, found: old.choices(s)) }
                let tidy = s.id == "macs.others" ? read.map(old.whole) : read
                if s.kind == .map, case .object(let o)? = tidy { for (k, n) in o { guard maps[s.id]?[k] == nil else { throw Failure(.usage, "\(s.id) names one of them twice. Nothing was changed.") }; maps[s.id, default: [:]][k] = n } } else { want[s.id] = .some(tidy) }
            } catch let f as Failure { wrong.append(f) }
        }
        for (k, o) in maps { want[k] = .some(.object(o)) }
        // 2. Check them against each other and against this Mac.
        if wrong.isEmpty { do { try await check(&want, old, who, undoing: undoing != nil, asking: asking) } catch let f as Failure { wrong.append(f) } }
        guard wrong.isEmpty else {
            guard wrong.count > 1 else { throw wrong[0] }
            throw Failure(wrong[0].code, "\(wrong.count) fields are wrong, so nothing was changed. " + wrong.prefix(6).map { $0.message.replacingOccurrences(of: " Nothing was changed.", with: "") }.joined(separator: " "), fix: wrong[0].fix)
        }
        // The same value again still counts as a choice, once.
        var todo = want.filter { k, v in let s = SetupFields.byID[k]!; return Self.part(old.value(s), of: s, like: v ?? nil) != v || old.marks[k] == nil || k == "history.on" && old.kept[k] == nil }
        // Another kind of VPN starts empty, so a server or file named with it counts even when it is the same as before.
        if todo["vpn.kind"] != nil { for k in ["vpn.server", "vpn.file"] { if let v = want[k] { todo[k] = .some(v) } } }
        // Another way of choosing rebuilds the lists it covers, so lists named with it count even when they are the same as before (found in review).
        if todo["vpn.by"] != nil { for k in ["vpn.through", "vpn.sites", "vpn.browsers_off"] { if let v = want[k] { todo[k] = .some(v) } } }
        // What to keep holds for the readable folders only when it was chosen with the level or after it, so choosing the same again then is a choice too.
        if undoing == nil, let level = todo["history.level"] != nil ? Date.distantFuture : old.marks["history.level"]?.at { for k in HistoryPlan.narrowing { if let v = want[k], (old.marks[k]?.at ?? .distantPast) < level { todo[k] = .some(v) } } }
        // A stored choice may differ even when the switch looks the same.
        for part in undoing?.fields ?? [] where part.storedBefore != part.storedAfter {
            todo[part.field] = want[part.field]
        }
        if old.config.awake?.settings.screen == .work, want["awake.display"] != nil {
            todo["awake.display"] = want["awake.display"]
        }
        if undoing != nil, todo.isEmpty { todo = want }       // only a choice was made then, of what it was already. It is still undone, or the next undo would stop here again
        func parts(_ d: [String: JSONValue?]) -> [SetupChange.Part] { SetupFields.all.compactMap { s in d[s.id].map { v in .init(s.id, before: Self.part(old.value(s), of: s, like: v), after: v) } } }
        guard !todo.isEmpty else { return (Answer(req: "", text: "Nothing was different, so nothing was changed."), [], []) }
        if dry { return (Answer(req: "", text: (["These values are fine. Nothing was changed. This would set:"] + parts(todo).map { "  " + Self.line($0, was: ", now ") } + (await keepNote(todo["history.keep_days"]))).joined(separator: "\n")), parts(todo), parts(want.filter { todo[$0.key] == nil })) }

        if let v = todo["accounts.folders"] { try await foldersMayGo(to: Self.macs(v).compactMap(\.string), ctx.config.value) }
        // 3. Change them, slowest and most likely to fail first.
        var back = WayBack(), notes: [String] = []; let turn = UUID().uuidString
        let change: SetupChange
        do {
            try await hub.setupStore.begin(turn, Set(todo.keys), old.config)
            try await carryOut(&todo, old, who, undoing: undoing, turn, &back, &notes)
            let new = try await setupPicture(); var ids = Set(todo.keys)
            for s in SetupFields.all where s.group == "vpn" && s.inUse && ids.contains(where: { $0.hasPrefix("vpn.") }) && old.value(s) != new.value(s) { ids.insert(s.id) }   // a new kind clears the old server
            let parts = SetupFields.all.filter { ids.contains($0.id) }.map { s -> SetupChange.Part in
                let kept = SetupPicture.isKept(s) || s.id == "access.level", after = kept ? todo[s.id] ?? nil : new.value(s)
                var part = SetupChange.Part(s.id, before: Self.part(s.group == "history" ? old.kept[s.id] : kept && old.kept[s.id] == nil && s.id != "access.level" ? s.fallback : old.value(s), of: s, like: todo[s.id] ?? nil), after: Self.part(after, of: s, like: todo[s.id] ?? nil))
                part.storedBefore = s.config?.storage(old.config)
                part.storedAfter = s.config?.storage(new.config)
                return part
            }
            var c = SetupChange(by: who.author, person: who.owner, run: who.run, what: "setup", fields: parts, undoes: undoing?.id); c.undo = "MacAgentHelper setup undo \(c.id)"; c.askedBy = asked?.by
            try await hub.setupStore.save(c, keep: Set(SetupFields.all.filter(SetupPicture.isKept).map(\.id)), ends: turn); change = c; if back.holdsSync { await s.sync.settling(turn, false) }
        } catch {
            let bad = await back.all(); if back.holdsSync { await s.sync.settling(turn, false) }; try? await hub.setupStore.drop(turn); await hub.refreshConfig(); await refreshSetup(); let why = Self.failed("", error)
            let f = why.error!, text = f.message.replacingOccurrences(of: " Nothing was changed.", with: "").replacingOccurrences(of: " Nothing was added.", with: "")
            // A service that changed nothing cannot always be put back. What counts is that everything reads as it did.
            let now = bad.isEmpty ? nil : try? await setupPicture(), same = now.map { n in n.config.roots.map(\.id) == old.config.roots.map(\.id) && todo.keys.allSatisfy { k in SetupFields.byID[k].map { n.value($0) == old.value($0) } ?? false } } ?? false
            guard bad.isEmpty || same else { throw Failure(.failed, "\(text) These could not be put back: \(bad.joined(separator: ", ")).", fix: "MacAgentHelper setup", retry: "look_up_first") }
            throw Failure(f.code, "\(text) Nothing was changed.", fix: f.fix, retry: f.retry, said: f.said)        // a service's own code, such as LinkKit's, goes with it
        }
        // 4. Say so, everywhere it is read.
        let ids = change.fields.map(\.field); await hub.desk.made(Set(raw.keys).union(ids))
        if ids.contains("macs.others") {
            for p in old.config.peers where await !ctx.config.value.peers.contains(where: { $0.id == p.id }) { await hub.forgetPeer(p.id) }
            do { try await s.sync.forgetRemoved() } catch { notes.append("The last reading of a Mac that was taken off could not be cleared.") }
        }
        if !again, !who.owner, !old.config.setupDone || old.progress != nil { await hub.desk.note(agent: who.author, run: who.run, done: undoing == nil ? ids : [], undone: undoing == nil ? [] : ids) }
        if let said, !who.owner { await hub.log("owner", "Set-up change relayed by \(Say.tool(who.author)). Owner's words: \(Say.quote(said, max: 100))") }
        await hub.log("setting", "\(who.owner ? "The owner" : Say.tool(who.author))\(who.viaPeer.map { " on \($0)" } ?? "") \(undoing == nil ? "changed" : "undid a change to") \(ids.joined(separator: ", "))\(asked.map { ", asked for by \(Say.tool($0.by))" } ?? ""). Change \(change.id).", said: Said("event.setting.changed", Say.doer(who.owner ? "owner" : who.author)))
        await afterSetup(ids)
        let now = try await setupPicture(), left = now.left.filter { n in ids.contains(n.field) || ids.contains { $0.prefix { $0 != "." } == n.field.prefix { $0 != "." } } }
        let idle = change.fields.filter { SetupFields.byID[$0.field]?.inUse == false }.map(\.field)
        var lines = ["\(undoing == nil ? "Changed" : "Undid") \(Say.n(ids.count, "field")). Change \(change.id)."] + change.fields.map { "  " + ($0.before == $0.after ? "\($0.field) = \(Self.show($0.field, $0.after)) (as before)" : Self.line($0, was: ", was ")) }
        if !idle.isEmpty { lines.append("Kept, but not in use yet: \(idle.joined(separator: ", ")).") }
        if undoing == nil, ids.contains("notify.on") || ids.contains("notify.target"), await hub.needDesk().receives { lines.append("Saved. Check notification access on this Mac.") }
        if undoing == nil { lines += await keepNote(todo["history.keep_days"]) }
        lines += notes + left.map { ($0.who == "person" ? "Left for the owner: " : "Still needed: ") + $0.what }
        let next = undoing == nil && !who.owner && !now.config.setupDone ? now.next : nil
        return (Answer(req: "", outcome: notes.isEmpty ? .complete : .partial, text: lines.joined(separator: "\n"), data: Wire.value(change), next: [next].compactMap { $0 }), change.fields, [])
    }

    // MARK: Who may
    /// Choices an agent cannot make at any level, and cannot ask for: they are made in the app.
    static func onlyAPerson(_ s: SetupSpec, _ p: SetupPicture, _ v: JSONValue) throws {
        if !s.personOnly.isEmpty, let choice = try? SetupFields.tidy(v, for: s, found: p.choices(s)), s.personOnly.contains(choice) { throw Failure(.ownerOnly, "\(s.id): only the owner can choose \(show(choice)). Nothing was changed.", fix: "Ask the owner to choose it in the app.") }
        if s.agentOnlyClears, v != .null, v.string?.lowercased() != "none", p.kept[s.id] != v { throw Failure(.ownerOnly, "\(s.id): only the owner can choose this, because it deletes for good. Nothing was changed.", fix: "Ask the owner to choose it in the app.") }
    }
    /// An agent can suggest these. The refusal says where a person makes the change.
    static func onlyInTheApp(_ what: String, _ ask: String) -> Failure { Failure(.ownerOnly, "\(what): only the owner changes notifications, in Mac Agent Helper: Settings, General. Nothing was changed.", fix: "To suggest it: \(ask)") }
    /// The same rules as the commands these fields stand for: see AccessTable.
    private static func mayChange(_ s: SetupSpec, _ p: SetupPicture, _ v: JSONValue, _ who: Who, said: String?, undoing: Bool) throws {
        try onlyAPerson(s, p, v)
        if s.askOnly { throw onlyInTheApp(s.id, "MacAgentHelper setup set \(s.id)=VALUE --ask") }
        if p.startsSharing(s, v) { throw Failure(.ownerOnly, "\(s.id): only the owner can turn on chat sharing between Macs. Nothing was changed.", fix: "To suggest it, use --ask instead of --owner-said. The owner can approve it in the app.") }
        if p.isOpenNow(s), who.isHere, said != nil || undoing { return }
        if s.words, p.access >= Self.wordsFrom(s), !(undoing && p.access >= s.level) {
            guard who.isHere else { throw Failure(.ownerOnly, "\(s.id) can only be changed on that Mac itself, not over SSH. Nothing was changed.") }
            guard said != nil else { throw Failure(.ownerOnly, "\(s.id) needs the owner's words. Nothing was changed.", fix: "If the owner asked for this, add --owner-said with their words.") }
            return
        }
        guard s.level <= p.access || !p.isOpenNow(s) || !who.isHere else { throw Failure(.ownerOnly, "\(s.id) needs the owner's words during the first set-up. Nothing was changed.", fix: "If the owner asked you to set this Mac up, add --owner-said with their words.") }
        guard s.level <= p.access else { throw Failure(.ownerOnly, "\(s.id): \(s.level.title.lowercased()) access required. Agents on this Mac have \(p.access.title.lowercased()). Nothing was changed.", fix: raise) }
    }

    /// The owner's words are enough from Existing permissions, as for peer-add, unless the field asks for its own level too.
    static func wordsFrom(_ s: SetupSpec) -> AgentAccess { s.id == "macs.icloud" ? s.level : .today }
    /// An agent has the lower of both Macs' levels. The other Mac checks its own.
    func checkFarSetup(_ args: Args) async throws {
        let now = try await hub.setupStore.access(), action = args["action"]?.string ?? "set"; var need: AgentAccess = .manage
        if action == "set", case .object(let v)? = args["values"] { need = v.keys.compactMap { SetupFields.resolve($0)?.spec.level }.max() ?? .read } else if ["ask", "decline", "step", "done", "history"].contains(action), case .agent(let l)? = AccessTable.need("setup-set", args) { need = l }
        guard need <= now else { throw Failure(.ownerOnly, "\((need == .today ? .manage : need).title) access required on this Mac too. Agents here have \(now.title.lowercased()). Nothing was changed.", fix: Self.raise) }
    }

    // MARK: Checks
    private func check(_ want: inout [String: JSONValue?], _ p: SetupPicture, _ who: Who, undoing: Bool, asking: Bool) async throws {
        func new(_ k: String) -> JSONValue? { want[k] ?? p.value(SetupFields.byID[k]!) }
        func bad(_ m: String, _ fix: String? = nil) -> Failure { Failure(.usage, m + " Nothing was changed.", fix: fix) }
        if let v = want["access.level"], let to = v?.string.flatMap(AgentAccess.init), to > p.access, !who.app { throw Failure(.ownerOnly, "Only a person can raise what agents may do, in the app. Nothing was changed.", fix: "Settings, Agents.") }
        if let v = want["notify.target"], !undoing, let t = v?.string, t != "local", t != p.config.notifyTarget || new("notify.on") == true, p.choices(SetupFields.byID["notify.target"]!).first(where: { $0.value.string == t })?.note != nil { throw Failure(.notMet, "notify.target: that Mac does not read this one, or does not notify there. Nothing was changed.", fix: "On that Mac: MacAgentHelper setup set notify.on=true notify.target=local") }
        if let v = want["access.level"], v?.string.flatMap(AgentAccess.init) == nil { throw bad("access.level is not a level this version knows.") }
        if case .object(let o)?? = want["accounts.names"] {
            let keys = p.accountKeys
            var all = p.accountNames
            for (k, n) in o {
                guard keys[k] != nil else { throw bad("Choose an account by its current ID.", "MacAgentHelper setup accounts.names") }
                all[k] = n.string
            }
            guard all.values.allSatisfy({ $0.count <= 40 }) else { throw bad("An account's name can have 40 characters at most.") }
            guard Set(all.values.map { $0.lowercased() }).count == all.count else { throw Failure(.ambiguous, "Two accounts would have the same name. Nothing was changed.", fix: "Choose a different name.") }
        }
        if let v = want["macs.others"], !who.owner, !asking, p.access < .manage {   // with the owner's words an agent may add a Mac, never take one away
            let ids = Self.macs(v ?? nil).map { $0["id"]?.string ?? $0.string ?? "" }; guard p.config.peers.allSatisfy({ ids.contains($0.id) }) else { throw Failure(.ownerOnly, "Manage access required to take a Mac off the list. Nothing was changed.") }
        }
        if let v = want["macs.others"], new("vpn.kind")?.string == "ssh", let s = new("vpn.server")?.string, p.config.peers.contains(where: { $0.id == s }), !Self.macs(v ?? nil).contains(where: { ($0["id"]?.string ?? $0.string) == s }) {
            throw Failure(.notMet, "The VPN uses \(s), so it cannot be taken off the list. Nothing was changed.", fix: "Choose another connection first: MacAgentHelper setup vpn")
        }
        if let colours = want["menubar.colours"] ?? nil { _ = try p.panel.changed(by: .object(["colours": colours])) }
        if case .array(let a)?? = want["menubar.sections"] { if !a.contains("needs") { want["menubar.sections"] = .some(.array(["needs"] + a)) } }
        if let v = want["history.place"], let to = v?.string, !to.hasPrefix("/"), !p.config.roots.contains(where: { $0.id == to }) { throw Failure(.notFound, "history.place: that folder is no longer on the list. Nothing was changed.") }
        try await checkCloud(want, new("history.place")?.string, new("history.level")?.string, p, who, undoing: undoing)
        if let v = want["awake.mode"], let t = v?.string, t.hasPrefix("until ") { guard let d = try? Date(String(t.dropFirst(6)), strategy: .iso8601), d > Date() else { throw bad("awake.mode: that time has passed.") } }
        if want.keys.contains(where: { $0.hasPrefix("vpn.") && SetupFields.byID[$0]?.inUse == true }) {
            // Choosing providers or apps means routing by them, and clears the other. With a yes or no for each app, providers are the destinations that go through, and nothing else changes.
            let staysChosen = (want["vpn.by"] ?? nil)?.string.map { $0 == "chosen" } ?? (p.value(SetupFields.byID["vpn.by"]!) == "chosen"), onlyProviders = staysChosen && want["vpn.apps"] == nil
            if !undoing, !onlyProviders, (want["vpn.vendors"] == nil) != (want["vpn.apps"] == nil) {
                let by = want["vpn.apps"] == nil ? "vendors" : "apps", other = by == "apps" ? "vpn.vendors" : "vpn.apps", mine = new("vpn." + by)
                if want["vpn.by"] == nil, p.value(SetupFields.byID["vpn.by"]!) != .string(by) { want["vpn.by"] = .some(.string(by)) }
                if new("vpn.by") == .string(by), !Self.macs(mine).isEmpty, !Self.macs(p.value(SetupFields.byID[other]!)).isEmpty { want[other] = .some(.array([])) }
            } else if !undoing, !onlyProviders, want["vpn.vendors"] != nil, !Self.macs(new("vpn.vendors")).isEmpty, !Self.macs(new("vpn.apps")).isEmpty { throw bad("Choose providers or apps for the VPN, not both.", "MacAgentHelper setup vpn") }
            // A yes or no for each app and website replaces the older ways, and the older ways replace it.
            let single = ["vpn.through", "vpn.sites", "vpn.browsers_off"].contains { want.keys.contains($0) }
            if !undoing, single, want["vpn.by"] == nil, new("vpn.by") != "chosen" { want["vpn.by"] = .some("chosen") }
            if !undoing, single, new("vpn.by") != "chosen" { throw bad("Those go with vpn.by chosen.", "MacAgentHelper setup vpn") }
            if let v = want["vpn.sites"] ?? nil { for s in Self.macs(v).compactMap(\.string) where !s.contains(".") || s.count > 253 { throw bad("vpn.sites takes names such as claude.ai.", "MacAgentHelper setup vpn.sites") } }
            var kind = new("vpn.kind")?.string ?? "none"
            if want["vpn.kind"] == .some(.some("none")), new("vpn.on") == true { if want["vpn.on"] == nil { want["vpn.on"] = .some(false) } else { kind = "none" } }
            let fresh = kind != p.config.proxy.kind, server = fresh ? (want["vpn.server"] ?? nil)?.string : new("vpn.server")?.string, file = fresh ? (want["vpn.file"] ?? nil)?.string : new("vpn.file")?.string
            if let f = file, f.contains("/") || f.hasPrefix(".") { throw bad("vpn.file is the name of a file already added, not a path.") }
            if let s = server, s.contains("@") || s.contains("://") { throw bad("vpn.server is host:port with no login in it.") }
            // Said now, also by a preview: the VPN would drop the one and refuse the other when it is saved.
            if !undoing, let s = (want["vpn.server"] ?? nil)?.string {
                guard kind != "none", kind != "wireguard" else { throw bad("vpn.server goes with vpn.kind socks5, http or ssh. Choose them together.", "MacAgentHelper setup set vpn.kind=socks5 vpn.server=HOST:PORT") }
                if kind != "ssh" { let at = s.lastIndex(of: ":"); guard let at, at != s.startIndex, let port = Int(s[s.index(after: at)...]), (1...65535).contains(port), !s.contains(where: { $0.isWhitespace || $0 == "/" }) else { throw bad("vpn.server is host:port, for example proxy.example.com:1080.") } }
            }
            if !undoing, (want["vpn.file"] ?? nil) != nil, kind != "wireguard" { throw bad("vpn.file goes with vpn.kind wireguard. Choose them together.", "MacAgentHelper setup vpn.kind") }
            if new("vpn.on") == true {
                guard kind != "none" else { throw bad("Choose vpn.kind before turning the VPN on.", "MacAgentHelper setup vpn.kind") }
                if kind == "wireguard" { if let why = VPNFileKind.why { throw Failure(.notMet, "The VPN was not turned on. " + why, fix: "Use another kind until then: MacAgentHelper setup vpn.kind") }
                    guard file != nil else { throw Failure(.notMet, "The VPN file has not been added yet, and only a person can add it. Nothing was changed.", fix: "Ask the owner to add it in the app: the main window → VPN.") } }
                else { guard server != nil else { throw bad("Name the VPN server first.", "MacAgentHelper setup vpn.server") } }
            }
            if kind == "ssh", let s = server, want["macs.others"] == nil { _ = try await peerID(s) }
            if new("vpn.by") == "chosen" { if new("vpn.on") == true, Self.macs(new("vpn.through")).isEmpty, Self.macs(new("vpn.sites")).isEmpty { throw bad("Choose at least one app or website with vpn.through or vpn.sites.", "MacAgentHelper setup vpn") } }
            else if new("vpn.on") == true, case .array(let a)? = new(new("vpn.by") == "vendors" ? "vpn.vendors" : "vpn.apps"), a.isEmpty { throw bad(new("vpn.by") == "vendors" ? "Choose at least one provider with vpn.vendors." : "Choose at least one app with vpn.apps.", "MacAgentHelper setup vpn") }
        }
    }
    static func macs(_ v: JSONValue?) -> [JSONValue] { if case .array(let a)? = v { a } else { [] } }

    // MARK: Doing it
    private func carryOut(_ todo: inout [String: JSONValue?], _ old: SetupPicture, _ who: Who, undoing: SetupChange?, _ turn: String, _ back: inout WayBack, _ notes: inout [String]) async throws {
        let trusted = undoing != nil
        let prior = Dictionary(uniqueKeysWithValues: (undoing?.fields ?? []).compactMap { part in
            part.storedBefore.map { (part.field, $0) }
        })
        let store = ctx.config, svc = s, was = old.config, author = who.author
        func has(_ k: String) -> Bool { todo.keys.contains(k) }
        func text(_ k: String) -> String? { (todo[k] ?? nil)?.string }

        var macs: [PeerSpec]?
        if has("macs.others") {
            let list = Self.macs(todo["macs.others"] ?? nil); var now: [PeerSpec] = []
            func add(_ p: PeerSpec) { if let i = now.firstIndex(where: { $0.id == p.id }) { now[i] = p } else { now.append(p) } }
            for m in list {
                let id = m["id"]?.string ?? m.string, title = m["title"]?.string, hosts = Self.macs(m["hosts"]).compactMap(\.string)
                // Undo: as it was on the list then, not as it is found now. Which Mac answers is checked before it is used.
                if trusted, let id, let title { add(PeerSpec(id: id, title: title, hosts: hosts, syncChats: m["shareChats"]?.bool ?? false)); continue }
                if var p = was.peers.first(where: { $0.id == id }) ?? was.peers.first(where: { !hosts.isEmpty && Set($0.hosts) == Set(hosts) }) {
                    if let title { p.title = title }; if let b = m["shareChats"]?.bool { p.syncChats = b }
                    // A new way there is tried first, and has to lead to the same Mac.
                    if !hosts.isEmpty, Set(hosts) != Set(p.hosts) { p.hosts = hosts; p = try await svc.sync.addPeer(p, PeerAdd(replacing: p.id, chats: p.syncChats, saves: false)).peer } else if !hosts.isEmpty { p.hosts = hosts }
                    add(p); continue
                }
                // A Mac added here does not share chats until somebody says so. One that is on the list already keeps what was chosen for it.
                guard let title, !hosts.isEmpty else { throw Failure(.notFound, "That Mac was not found. Nothing was changed.", fix: "MacAgentHelper peer-discover") }
                add(try await svc.sync.addPeer(PeerSpec(id: Text.slug(id ?? title), title: title, hosts: hosts), PeerAdd(chats: m["shareChats"]?.bool, saves: false)).peer)
            }
            // The yes is for one Mac, by its hardware id. An entry from before those were kept is asked first.
            if !trusted { for i in now.indices where now[i].syncChats && now[i].uuid == nil {
                now[i] = try await svc.sync.addPeer(now[i], PeerAdd(replacing: now[i].id, chats: true, saves: false)).peer
                guard now[i].uuid != nil else { throw Failure(.failed, "\(Say.quote(now[i].title, max: 40)) did not say which Mac it is. Nothing was changed.", retry: "safe") }
            } }
            macs = now
        }
        let consent = ChatConsent(ctx.db)
        // Everything about them is known. The list itself is saved with the last things, so no chat is copied on a choice that is then taken back.
        func saveMacs() async throws {
            guard let now = macs else { return }; macs = nil
            func ids(_ l: [PeerSpec]) -> Set<String> { Set(l.filter(\.syncChats).compactMap { p in (p.uuid ?? was.peers.first { $0.id == p.id }?.uuid)?.uppercased() }) }
            // The same list can still be a new yes, where an older version had saved it without one.
            guard await store.value.peers != now || ids(now) != old.sharing.with else { return }
            back.add("the list of Macs") { try await svc.sync.replacePeers(was.peers); try await consent.keep(old.sharing.with) }; back.holdsSync = true; await svc.sync.settling(turn, true)
            // A no first and a yes last, so a helper that stops in between shares less, never more.
            try await consent.keep(old.sharing.with.intersection(ids(now)))
            try await svc.sync.replacePeers(now)
            try await consent.keep(Set(await store.value.peers.filter(\.syncChats).compactMap(\.uuid))); try await consent.settle(store)
        }
        if (text("vpn.kind") ?? was.proxy.kind) == "ssh" { try await saveMacs() }       // it may go through a Mac that is new here
        if let path = text("history.place"), path.hasPrefix("/") {
            guard !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }), path.utf8.count <= 1000 else { throw Failure(.usage, "history.place is not a usable path. Nothing was changed.") }
            let d = old.drives.filter { d in d.kind != "internal" && d.path.map { path == $0 || path.hasPrefix($0 + "/") } == true }.max { ($0.path?.count ?? 0) < ($1.path?.count ?? 0) }
            let title = Text.safe(d.map { $0.label ?? $0.name } ?? (path as NSString).lastPathComponent, max: 40), taken = Set(was.roots.map(\.id) + ["original"])
            var rid = Text.slug(title); if rid.isEmpty || taken.contains(rid) { rid = "place-" + Text.shortHash(path) }
            let kind = d.flatMap { StorageRoot.Kind(rawValue: $0.kind) } ?? .local
            rid = try await freeRootID(rid, path); let r = try await svc.storage.addRoot(StorageRoot(id: rid, title: title, kind: kind, driveID: d?.id, path: path)); try await usedRootID(r)
            if !was.roots.contains(where: { $0.id == r.id }) { back.add("the new folder's place on the list") { try await store.update { c in c.roots.removeAll { $0.id == r.id } } } }
            todo["history.place"] = .some(.string(r.id))
        }
        // Tested before it is chosen: the right drive, outside every working folder, and a file written there reads back.
        if let to = text("history.place"), !trusted, case let unsure = await svc.copies?.status().waitingFor?.what == "drive_unknown", unsure || to != old.kept["history.place"]?.string, let r = await store.value.roots.first(where: { $0.id == to }) { try await checkFolder(r) }
        if ["vpn.on", "vpn.kind", "vpn.server", "vpn.file", "vpn.by", "vpn.through", "vpn.sites", "vpn.browsers_off", "vpn.apps", "vpn.vendors", "vpn.if_down"].contains(where: has) {
            var c = was.proxy
            if let k = text("vpn.kind"), k != c.kind { c.kind = k; c.endpoint = nil; c.secretFile = nil }
            if has("vpn.server") { c.endpoint = text("vpn.server") }; if has("vpn.file") { c.secretFile = text("vpn.file") }
            if c.kind == "ssh", let e = c.endpoint { c.endpoint = try await peerID(e) }
            if has("vpn.vendors") { let v = Self.macs(todo["vpn.vendors"] ?? nil).compactMap { $0.string.flatMap(VPNVendor.init) }; if (text("vpn.by") ?? c.by) == "chosen" { c.providers = VPNVendor.allCases.filter(v.contains).map(\.id) } else { c.domains = Self.domains(c.domains, vendors: v) } }
            if has("vpn.apps") { let a = Self.macs(todo["vpn.apps"] ?? nil).compactMap(\.string); c.apps = a.isEmpty ? nil : a }; if let b = text("vpn.by") { c.by = b }
            func names(_ k: String) -> [String] { Self.macs(todo[k] ?? nil).compactMap(\.string) }
            if has("vpn.through"), was.proxy.isChosen, c.providers == nil { c.providers = was.proxy.chosenProviders.map(\.id) }       // settings from 1.0.0 keep their providers when the apps change
            // Back to a yes or no for each app after another way of choosing: the providers start from what that way covered, as with `vpn choose`, not from a list left over from before it
            if !was.proxy.isChosen, c.isChosen {
                if !has("vpn.vendors") { c.providers = was.proxy.routesByApp ? VPNVendor.allCases.map(\.id) : VPNVendor.chosen(in: c.domains).map(\.id) }
                if !has("vpn.sites") { c.web = was.proxy.routesByApp ? [] : c.domains }
                // Found in review: `vpn.by` chosen by itself kept an older list of apps, so an app the vendors covered went direct
                if !has("vpn.through") { c.through = was.proxy.routesByApp ? c.apps ?? [] : VPNApp.allCases.filter { a in a.vendors.contains { VPNVendor.chosen(in: c.domains).contains($0) } }.map(\.id) }
                if !has("vpn.browsers_off") { c.without = nil }
            }
            if has("vpn.through") { c.through = names("vpn.through") }; if has("vpn.sites") { c.web = names("vpn.sites") }; if has("vpn.browsers_off") { let a = names("vpn.browsers_off"); c.without = a.isEmpty ? nil : a }
            if let d = text("vpn.if_down") { c.blockIfDown = d == "stop" }
            let on = (todo["vpn.on"] ?? nil)?.bool ?? (was.proxy.enabled && c.kind != "none")
            if c != was.proxy { back.add("the VPN") { _ = try await svc.proxy.configure { $0 = was.proxy }; _ = try await svc.proxy.set(on: was.proxy.enabled) } } else if on != was.proxy.enabled { back.add("the VPN") { _ = try await svc.proxy.set(on: was.proxy.enabled) } }
            if !on, was.proxy.enabled { _ = try await svc.proxy.set(on: false) }        // off first, so nothing is half changed while it runs
            if c != was.proxy { let new = c; _ = try await svc.proxy.configure { $0 = new } }
            if on { let st = try await svc.proxy.set(on: true); if st.state != .on { notes.append("The VPN is on but not proven yet: " + Text.safe(st.message, max: 200)) } }
        }
        if let m = text("awake.mode") {
            let wrote = m.hasPrefix("until ") ? AwakeMode.timed : AwakeMode(rawValue: m)
            back.add("keep awake") { if await store.value.awakeMode == wrote { try await svc.power.setMode(was.awakeMode, until: was.awakeUntil) } }        // or something else has chosen since
            if m.hasPrefix("until "), let d = try? Date(String(m.dropFirst(6)), strategy: .iso8601) { try await svc.power.setMode(.timed, until: d) } else if let mode = AwakeMode(rawValue: m) { try await svc.power.setMode(mode, until: nil) }
        }
        let limits = todo.filter { SetupFields.byID[$0.key]?.writeStep == .awake }
        if !limits.isEmpty {
            let names = Array(limits.keys)
            back.add("the Keep awake settings") {
                try await store.update { c in
                    for k in names { try SetupStore.putBack(k, &c, was) }
                }
            }
            try await store.update { c in
                for (id, value) in limits {
                    try SetupFields.binding(id).apply(value, to: &c, restoring: prior[id])
                }
            }
        }
        // Linking through iCloud: LinkKit takes this Mac's card and its lines away first, or puts them back. Then the choice is kept.
        if let on = (todo["macs.icloud"] ?? nil)?.bool, on != was.linkOn {
            let link = svc.link
            back.add("linking through iCloud") { try await link?.setOn(was.linkOn); try await store.update { $0.linkOn = was.linkOn } }
            try await link?.setOn(on); try await store.update { $0.linkOn = on }
            if on { Task(executorPreference: Lanes.work) { await self.linkRound() } }
        }
        let plain = todo.filter { SetupFields.byID[$0.key]?.writeStep == .plain }       // macs.icloud and macs.extra_names among them, by their binding
        try await saveMacs()
        if !plain.isEmpty {
            let share = (todo["macs.share_chats"] ?? nil)?.bool; var untold: Error?
            if let share {
                back.holdsSync = true; await svc.sync.settling(turn, true)
                back.add("chat sharing") { try await svc.sync.setCopiesChats(old.sharing.on) }
                if !share { do { try await svc.sync.setCopiesChats(false) } catch { untold = error } } else { try await consent.settle(store) }
            }
            let keys = has("accounts.names") ? old.accountKeys : [:]
            let names = Array(plain.keys)
            back.add("the settings") {        // only what this changed: the rest may be somebody else's since
                try await store.update { c in
                    for k in names { try SetupStore.putBack(k, &c, was) }
                }
            }
            try await store.update { c in
                for (k, v) in plain {
                    switch k {
                    case "accounts.names": if case .object(let o)? = v {
                        for (id, name) in o { for key in keys[id] ?? [] { c.accountNames[key] = name.string } }
                    }
                    case "accounts.folders": let dirs = Self.macs(v).compactMap(\.string); try Self.noneMoved(from: c, to: dirs); c.extraClaudeConfigDirs = dirs
                    case "drives.names": if case .object(let o)? = v { for (id, n) in o {        // without a name it is still a drive with a purpose and room to keep free
                        let l = c.driveLabels[id]; c.driveLabels[id] = n.string != nil || l?.purpose != nil || l?.keepFreeGB != nil ? .init(label: n.string ?? "", purpose: l?.purpose, keepFreeGB: l?.keepFreeGB, by: author) : nil } }
                    default: try SetupFields.binding(k).apply(v, to: &c, restoring: prior[k])
                } }
            }
            if share == true { try await svc.sync.setCopiesChats(true) }
            // It is off here, and every Mac is refused when it asks. Only the saved word for the others is late.
            if let untold { if await svc.sync.copiesChats() { throw untold }; notes.append("Chat sharing is off. The other Macs could not be notified yet.") }
        }
        let menu = [("menubar.sections", "sections"), ("menubar.group", "group"), ("menubar.size", "size"), ("menubar.icon", "icon"), ("menubar.only_when_needed", "onlyWhenNeeded"), ("menubar.colours", "colours")]
        let chart = [("menubar.chart", "kind"), ("menubar.chart_period", "period"), ("menubar.chart_by", "by"), ("menubar.chart_macs", "macs")]
        if (menu + chart).contains(where: { has($0.0) }) {
            // Only what was chosen, by name. The catalogue puts it on top of the layout as it is by then, so an order, hidden parts, rows or a change somebody made meanwhile all stay.
            var edit: [String: JSONValue] = [:]; for (id, k) in menu { if let v = todo[id] ?? nil { edit[k] = v } }
            var top: [String: JSONValue] = [:]; for (id, k) in chart { if let v = todo[id] ?? nil { top[k] = v } }; if !top.isEmpty { edit["chart"] = .object(top) }
            let cat = ctx.catalogue, owner = who.owner, mine = edit
            if !mine.isEmpty, let r = try await cat.set(.object(["panel": .object(mine)]), source: nil, by: author, owner: owner) {
                let was = Wire.value((r.changes.first { $0.key == "panel" }?.before?.panel) ?? Catalogue.builtIn.panel)
                back.add("the menu") {
                    if (try? await cat.undo(r.id, by: author, owner: owner)) != nil { return }
                    // Somebody changed the menu after this. Theirs stays, and ours goes back.
                    let now = Wire.value(await cat.value.panel)
                    var restore: [String: JSONValue] = [:]
                    for (key, value) in mine {
                        if case .object(let changes) = value {
                            var prior: [String: JSONValue] = [:]
                            for (k, v) in changes where (now[key]?[k] ?? .null) == v { prior[k] = was[key]?[k] ?? .null }
                            if !prior.isEmpty { restore[key] = .object(prior) }
                        } else if now[key] == value { restore[key] = was[key] ?? .null }
                    }
                    if !restore.isEmpty { _ = try await cat.set(.object(["panel": .object(restore)]), source: nil, by: author, owner: owner) }
                }
            }
        }
        if let b = (todo["prices.auto"] ?? nil)?.bool, b != old.autoPrices { let cat = ctx.catalogue; back.add("automatic prices") { try await cat.setAuto(!b) }; try await cat.setAuto(b) }
    }
    private func afterSetup(_ ids: [String]) async {
        if ids.contains("accounts.status"), await ctx.config.value.statusPages == false { await statusPages.stop() }
        await hub.refreshConfig(); await refreshSetup(); if ids.contains(where: { $0.hasPrefix("history.") }) { await historyChanged() }; let groups = Set(ids.map { String($0.prefix { $0 != "." }) }), h = hub
        if groups.contains("awake") { await h.refreshAwake() }; if groups.contains("vpn") { await h.refreshProxy() }; if groups.contains("accounts") { await h.refreshAccounts() }
        Task(executorPreference: Lanes.work) { if groups.contains("drives") { await h.refreshDrives() }; if groups.contains("history") { await h.refreshStorage() }; if groups.contains("macs") { await h.refreshPeers() } }
    }
}
