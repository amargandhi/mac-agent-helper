import Foundation
import HelperCore

extension Who {
    /// Which run is asking, for matching its own requests. Kept apart from `key`, which two unnamed callers can share.
    var asker: NeedStore.Asker {
        // A run named by a program we do not know is only that program's word, so it counts within that one process.
        let run = rawRun.flatMap { (1...200).contains($0.count) ? "run:" + $0 : nil }.flatMap { r in viaPeer != nil || proof == "process" ? r : life.map { "\(r)@\($0)" } }
        let named = run ?? life.map { "life:" + $0 }, certain = !owner && named != nil
        let parts = [certain ? "own" : "shared", rawVia ?? "", owner ? "owner" : agent, certain ? named! : ""]
        return .init(key: String(decoding: Wire.bytes(parts), as: UTF8.self), isCertain: certain, isRun: certain && run != nil, by: agent, via: viaPeer, claimed: proof != "process")
    }
    /// An agent we know, seen by this helper itself or passed on by one of the owner's Macs.
    var mayNotify: Bool { Provider(rawValue: agent) != nil && !owner && (proof == "process" || viaPeer != nil) }
    /// For the history. A name another Mac passed on is that Mac's word.
    var said: String { Say.tool(agent) + (viaPeer.map { ", as \(Say.quote($0, max: 30)) says" } ?? (proof == "claimed" ? ", by its own word" : "")) }
}

extension Router {
    static let needLimits = ["needs-owner": 80, "done": 160, "failed": 160]
    /// Checked as it was sent, before anything is passed on or stored. The words are never repeated back.
    static func checkReport(_ args: Args) throws {
        guard args["owner_said"] == nil else { throw Failure(.usage, "Report only how the work ended. Leave out --owner-said.") }
        for (k, most) in [("text", needLimits[args["kind"]?.string ?? ""] ?? 160), ("ref", 120)] {
            guard let v = args[k], v != .null else { continue }
            guard let s = v.string else { throw Failure(.usage, "\(k) must be text. Nothing was saved.") }
            guard s.count <= most else { throw Failure(.usage, "\(k) is over \(most) characters. Nothing was saved.", fix: "Say it in fewer words.") }
            guard !SecretText.found(in: s) else { throw Failure(.usage, "Remove private details and try again. Nothing was saved.") }
        }
    }

    // MARK: Reports
    func report(_ args: Args, _ who: Who) async throws -> Answer {
        let kind = try args.need("kind"); guard let most = Self.needLimits[kind] else { throw Failure(.usage, "Report done, failed or needs-owner. Nothing was saved.") }
        let text = try args.need("text", max: most), ref = try args.text("ref", max: 120), asker = who.asker
        if kind == "needs-owner" {
            let (id, cond) = try await condition(ref), cfg = await ctx.config.value, desk = await hub.needDesk()
            let isOpen = if let cond { await hub.isUnmet(cond) } else { false }
            let to = who.mayNotify && cfg.notify ? desk.sendsTo : nil
            let (n, isNew) = try await hub.needs.raise(.init(text: text, asker: asker, ref: id, condition: isOpen ? cond : nil, kind: who.mayNotify ? NeedItem.asked : nil, to: to, cause: isOpen ? await hub.cause(cond!) : nil, agentRun: await hub.session(who.agentPid), agent: who.agent, runID: who.run))
            await hub.reloadNeeds(); await hub.log("need", "Pending item \(isNew ? "added" : "updated") · \(who.said) · \(n.id)", said: isNew ? Said("event.need.new", Say.doer(who.agent)) : nil)
            let kept = try await hub.needs.get(n.id)?.condition
            return Answer(req: "", text: "Pending item \(isNew ? "added" : "updated") · \(n.id)\n\(Self.rule(kept))", data: Self.shown(n, ["completion_clears": .bool(asker.isRun || asker.isCertain && id != nil), "clears": .string(Self.rule(kept))]), next: ["MacAgentHelper wait need \(n.id) --up-to 90s"])
        }
        let about = asker.isRun || ref == nil ? nil : ((try? await condition(ref))?.ref ?? ref)
        let (cleared, left) = try await hub.needs.finish(agent: who.agent, run: who.run, kind: kind, text: text, ref: ref, asker: asker, about: about)
        await hub.reloadNeeds(); await hub.log("report", "Agent reported \(kind == "done" ? "completion" : "failure") · \(who.said)" + (cleared.isEmpty ? "" : " · \(Say.n(cleared.count, "item")) cleared"), said: Said(kind == "done" ? "event.report.done" : "event.report.failed", Say.doer(who.agent)))
        var lines = [who.run.map { "Agent report saved · \($0)" } ?? "Report saved without a chat link"]
        if let run = who.run {
            do { try await s.history.claim(run: run, outcome: kind, text: text) } catch { lines = ["Report saved without a chat link"] }
        }
        if !cleared.isEmpty { lines.append("Item cleared · \(cleared.joined(separator: ", "))") }
        if kind == "done", left > 0 { lines.append("\(Say.n(left, "pending item")) left. Clear in the menu.") }
        return Answer(req: "", text: lines.joined(separator: "\n"))
    }
    /// The item, and beside it what a caller has to know about it.
    static func shown(_ n: NeedItem, _ more: Args = [:]) -> JSONValue {
        guard case .object(var o) = Wire.value(n) else { return .null }
        o["origin"] = n.source.map(JSONValue.string) ?? .null; o["state"] = .string(n.clearedAt != nil ? "cleared" : n.isDue() ? "pending" : "snoozed")
        return .object(o.merging(more) { $1 })
    }
    static func met(_ k: NeedStore.Condition.Kind) -> String { switch k { case .drive: "Drive available"; case .mac: "Mac replied"; case .account: "Limits below 90%"; case .move: "Move complete" } }
    static func rule(_ c: NeedStore.Condition?) -> String {
        switch c?.kind { case .drive: "Clears when this Mac can use the drive."; case .mac: "Clears when the Mac replies."; case .account: "Clears when all current limits are below 90%."; default: "Clear it in the menu." }
    }
    /// What a reference names. Ids are certain and come before names. One that names nothing we can check is kept as the agent's own label.
    func condition(_ ref: String?) async throws -> (ref: String?, NeedStore.Condition?) {
        guard let ref else { return (nil, nil) }
        let f = await hub.fleet(), low = ref.lowercased(), drives = f.macs.flatMap(\.drives).map { ($0.id, $0.name, $0.label) } + (try await hub.seenDrives().map { ($0.id, $0.name, $0.label) })
        // A share can look connected after its server has gone, so only a person settles that one.
        func drive(_ id: String) -> (String?, NeedStore.Condition?) { (id, id.hasPrefix("net:") ? nil : .init(kind: .drive, id: id)) }
        if drives.contains(where: { $0.0 == ref }) { return drive(ref) }
        if let m = f.macs.dropFirst().first(where: { $0.id == ref }) { return (ref, await hub.source(of: m.id).map { .init(kind: .mac, id: $0) }) }
        if f.accounts.contains(where: { $0.id == ref }) { return (ref, .init(kind: .account, id: ref)) }
        let named = Set(drives.filter { $0.1.lowercased() == low || $0.2?.lowercased() == low }.map(\.0))
        if named.count > 1 { throw Failure(.ambiguous, "More than one drive matches. Use the drive ID. Nothing was saved.", fix: "MacAgentHelper show drives") }
        if let id = named.first { return drive(id) }
        let macs = f.macs.dropFirst().filter { $0.title.lowercased() == low }
        if macs.count == 1 { return (macs[0].id, await hub.source(of: macs[0].id).map { .init(kind: .mac, id: $0) }) }
        return (ref, nil)
    }

    // MARK: Clearing and snoozing
    func settleNeed(_ req: String, _ verb: String, _ args: Args, _ who: Who) async throws -> Answer {
        if verb == "undo-need" {
            let u = try await hub.needs.undo(try args.need("id", max: 128)); await hub.reloadNeeds()
            switch u {
            case .back(let id): await hub.log("need", "Item put back by \(who.owner ? "owner" : who.said) · \(id)"); return Answer(req: "", text: "Put back \(id).", data: .object(["id": .string(id), "source": .string(hub.source)]))
            case .changed: throw Failure(.notMet, "The item has changed since. Nothing was put back.", fix: "MacAgentHelper show needs")
            case .missing: throw Failure(.notFound, "No clear or snooze has that request id. Nothing was changed.", fix: "MacAgentHelper show needs")
            }
        }
        let id = try args.need("id", max: 40), missing = Failure(.notFound, "Item unavailable. Nothing was changed.", fix: "MacAgentHelper show needs")
        // Not this Mac's, and nobody named one: the one Mac that shows it, or none.
        if !who.stays, try await hub.needs.get(id) == nil, let m = try Self.onlyOne(await hub.fleet().macs.dropFirst().filter { $0.needs.contains { $0.id == id } }.map(\.id), "Item \(id)") { return try await forward(req, verb, args, who, to: m) }
        let read = args["text"]?.string, changed = Failure(.failed, "This request changed. Review it again.", fix: "MacAgentHelper show needs")      // the app sends the words it showed
        if verb == "clear-need" {
            let e = try await hub.needs.clear(id, why: "owner", reading: read, req: req); await hub.reloadNeeds()
            switch e {
            case .missing: throw missing
            case .changed: throw changed
            case .now(let at): await hub.log("need", "Item cleared · \(who.owner ? "Owner" : who.said) · \(id)", said: Said("event.need.cleared")); return Answer(req: "", text: "Item cleared · \(id)", data: cleared(id, at))
            case .before(let at): return Answer(req: "", text: "Item already cleared.", data: cleared(id, at, before: true))
            }
        }
        let mins = try args.num("minutes") ?? 60; guard mins >= 1, mins <= 43200, mins == mins.rounded() else { throw Failure(.usage, "Enter 1 to 43,200 minutes. Nothing was changed.") }
        let s = try await hub.needs.snooze(id, until: Date().addingTimeInterval(mins * 60), reading: read, req: req); await hub.reloadNeeds()
        switch s {
        case .missing: throw missing
        case .changed: throw changed
        case .cleared: throw Failure(.failed, "Item already cleared. Nothing was changed.", fix: "MacAgentHelper show needs")
        case .until(let t): await hub.log("need", "Item snoozed until \(Say.clock(t)) · \(id)", said: Said("event.need.later", .time(t))); return Answer(req: "", text: "Snoozed until \(Say.clock(t)).", data: .object(["id": .string(id), "source": .string(hub.source), "snoozedUntil": Wire.value(t)]))
        }
    }
    private func cleared(_ id: String, _ at: Date?, before: Bool = false) -> JSONValue { .object(["already": .bool(before), "id": .string(id), "source": .string(hub.source), "clearedAt": at.map { Wire.value($0) } ?? .null]) }

    // MARK: Waiting for one item on the one Mac it was raised on
    func waitNeed(_ args: Args, _ who: Who, up: Double) async throws -> Answer {
        let id = try args.need("id", max: 40), start = ContinuousClock.now
        func unknown(_ code: ErrorCode, on m: String? = nil) -> Failure { Failure(code, "Item status unknown.", fix: "MacAgentHelper show needs" + (m.map { " --on \($0)" } ?? ""), retry: "safe") }
        func met(_ at: Date) -> Answer { Answer(req: "", text: "Item cleared at \(Say.clock(at)) · \(id)", data: .object(["met": true, "waited_s": .number((ContinuousClock.now - start).seconds.rounded()), "id": .string(id), "source": .string(hub.source), "clearedAt": Wire.value(at)])) }
        func open() -> Answer { let t = "Item still open. Check MacAgentHelper show needs."; return Answer(req: "", outcome: .notDone, text: t, data: .object(["met": false, "waited_s": .number(up), "id": .string(id), "source": .string(hub.source)]), error: Failure(.notMet, t, fix: "MacAgentHelper show needs", retry: "safe")) }
        if let on = try Self.macName(args, "on"), case let m = try await resolveMac(on), m != hub.macID {
            guard who.viaPeer == nil else { throw Failure(.usage, "A question from another Mac cannot be passed on again.") }
            guard await !hub.isStranger(m) else { throw unknown(.peerDown, on: m) }
            let origin = await hub.source(of: m); var a = args; a["on"] = nil
            guard let r = try? await s.sync.call(peer: m, verb: "wait", args: a, caller: who.caller, timeout: up + 8) else { throw unknown(.peerDown, on: m) }
            // Only that helper's own dated word counts, and only while it is still one of the owner's Macs.
            guard await ctx.config.value.peers.contains(where: { $0.id == m }), r.data?["id"]?.string == id, let from = r.data?["source"]?.string, origin == nil || origin == from else { throw unknown(r.error?.code == .notFound ? .notFound : .peerDown, on: m) }
            if r.error == nil, r.data?["met"]?.bool == true, let at = try r.data?["clearedAt"].map({ try Args(dictionaryLiteral: ("at", $0)).date("at") }) ?? nil { var a = met(at); a.data = r.data; return a }
            if r.error?.code == .notMet, r.data?["met"]?.bool == false { return r }
            throw unknown(.peerDown, on: m)
        }
        while true {
            let stamp = hub.changes.stamp(.needs)
            guard let row = try? await hub.needs.get(id) else { throw unknown(.notFound) }
            if let at = row.item.clearedAt { return met(at) }
            let left = up - (ContinuousClock.now - start).seconds; guard left > 0 else { return open() }
            try await hub.changes.next(.needs, after: stamp, within: min(left, 60))
        }
    }

    // MARK: Showing them
    /// About one Mac: that helper's own database, read now. About all: what each last said, and never "none" for one that did not say.
    func showNeeds(_ args: Args, _ f: FleetSnapshot, on named: String?, past: Date?, _ who: Who) async throws -> Answer {
        let id = try args.text("id", max: 40)
        func title(_ m: String) -> String { Say.quote(f.macs.first { $0.id == m }?.title ?? m, max: 30) }
        func line(_ n: NeedItem, _ end: String = "") -> String { "\(Say.id(n.id)) on \(title(n.mac)) from \(Say.tool(n.by)), \(Say.age(n.createdAt)): \(n.text.isEmpty ? "no text" : Say.quote(n.text)).\(end)" }
        func answer(_ l: RequestList, _ facts: [Fact], _ more: Args = [:], item: NeedItem? = nil) -> Answer {
            var lines: [String] = []
            if !l.pending.isEmpty { lines += ["Pending"] + l.pending.map { line($0) } }
            if !l.snoozed.isEmpty { lines += ["Snoozed"] + l.snoozed.map { line($0, " Snoozed until \(Say.clock($0.snoozedUntil!)).") } }
            if !l.lastKnown.isEmpty { lines += ["Last known"] + l.lastKnown.map { n in line(n, f.macs.first { $0.id == n.mac }?.desk?.at.map { " Last known \(Say.clock($0))." } ?? "") } }
            if let item, let at = item.clearedAt { lines = [line(item, " Cleared \(Say.clock(at)).")] } else if id != nil, lines.isEmpty { lines = l.silent.isEmpty ? ["No matching item."] : ["Item status unknown."] }
            else if l.pending.isEmpty { lines.insert(l.nothing, at: 0) }
            let d: Args = ["pending": Wire.value(l.pending), "snoozed": Wire.value(l.snoozed), "lastKnown": Wire.value(l.lastKnown), "silent": Wire.value(l.silent)]
            return Answer(req: "", outcome: facts.contains { $0.state != .live } ? .partial : .complete, text: Say.fit(lines, tokens: 400, more: "Add --json for all of it."), facts: facts, data: .object(d.merging(more) { $1 }))
        }
        if let past {
            var l = RequestList(f, id: id); l.lastKnown = []; for n in f.needs where id == nil || n.id == id { if n.isDue(at: past) { l.pending.append(n) } else { l.snoozed.append(n) } }
            var a = answer(l, []); a.text = Past.words(past) + "\n" + a.text; return a
        }
        if named == nil, args["direct"]?.bool != true {
            let l = RequestList(f, id: id)
            return answer(l, f.macs.map { m in Fact(what: "needs", id: m.id, state: m.needsState, ageSeconds: (m.desk?.at ?? m.takenAt).timeIntervalSince1970 > 0 ? Say.secs(m.desk?.at ?? m.takenAt) : nil, src: m.id == f.me ? "helper" : "peer", why: m.needsState == .live ? nil : m.why ?? "The list was not read lately.", values: ["pending": m.needsState == .live ? .number(Double(l.pending.filter { $0.mac == m.id }.count)) : .null]) })
        }
        if let m = named, m != f.me {
            guard who.viaPeer == nil else { throw Failure(.usage, "A question from another Mac cannot be passed on again.") }
            let r = try await straight(m, id: id, who)
            return answer(r.list, [Fact(what: "needs", id: m, state: .live, ageSeconds: 0, src: "peer", values: ["pending": .number(Double(r.list.pending.count))])], ["direct": true, "desk": Wire.value(r.desk), "item": r.item.map { Self.shown($0) } ?? .null], item: r.item)
        }
        let rows = try await hub.needs.open().map(\.item), one = if let id { try await hub.needs.get(id)?.item } else { nil as NeedItem? }
        let asks = try await hub.setupStore.asked()?.ask       // choices an agent asks for are kept with the settings, and notify like a request
        await hub.reloadNeeds(); let desk = await hub.needDesk(); var mine = f.macs[0]; mine.desk = desk; mine.desk!.state = .live
        let l = RequestList(FleetSnapshot(me: f.me, macs: [mine], accounts: [], needs: rows, events: []), id: id)
        return answer(l, [Fact(what: "needs", id: f.me, state: .live, ageSeconds: 0, src: "helper", values: ["pending": .number(Double(l.pending.count))])], ["direct": true, "desk": Wire.value(mine.desk), "settings": asks.flatMap { a in a.isOpen ? a : nil }.map { .object(["id": .string($0.id), "at": Wire.value($0.at)]) } ?? .null, "item": one.map { Self.shown($0) } ?? .null], item: one)
    }
    /// Another Mac's list from its own helper, now. A recording, an old version or a different Mac on that route is no answer.
    private func straight(_ m: String, id: String?, _ who: Who) async throws -> (list: RequestList, desk: NeedDesk, item: NeedItem?) {
        let no = Failure(.peerDown, "Item status unknown.", fix: "MacAgentHelper show macs", retry: "safe")
        guard await !hub.isStranger(m) else { throw no }
        var a: Args = ["topic": "needs", "direct": true]; a["id"] = id.map(JSONValue.string)
        guard let r = try? await s.sync.call(peer: m, verb: "show", args: a, caller: who.caller, timeout: 16), r.error == nil, r.outcome == .complete, let d = r.data, d["direct"]?.bool == true,
              let desk = try? d["desk"].map({ try Wire.decode(NeedDesk.self, from: $0) }), desk.state == .live else { throw no }
        let known = await hub.source(of: m); guard known == nil || known == desk.source else { throw no }
        func list(_ k: String) throws -> [NeedItem] { try Wire.decode([NeedItem].self, from: d[k] ?? .null).map { var n = $0; n.mac = m; return n } }
        guard let p = try? list("pending"), let s = try? list("snoozed"), (p + s).allSatisfy({ $0.source == desk.source }) else { throw no }
        var l = RequestList(FleetSnapshot(me: m, macs: [], accounts: [], needs: [], events: [])); l.pending = p; l.snoozed = s; l.current = [m]
        var item = try? d["item"].flatMap { $0 == .null ? nil : try Wire.decode(NeedItem.self, from: $0) }; item?.mac = m
        return (l, desk, item)
    }

    // MARK: The app's own notes about its notification
    /// Only this Mac's app, and never from another Mac. Not an act: it is not in the log of requests, and it changes nothing an agent can see.
    func notices(_ args: Args, _ who: Who) async throws -> Answer {
        guard who.app, args["on"] == nil else { throw Failure(.ownerOnly, "Only the Mac Agent Helper app keeps this. Nothing was changed.") }
        if let a = args["action"]?.string, Self.noticeActs.contains(a) { return try await noticeAct(a, args) }
        let given = try args["ledger"].map { try Wire.decode(NoticeLedger.self, from: $0) }, action = try args.need("action")
        guard ["read", "keep", "try", "end"].contains(action), action == "read" || given != nil else { throw Failure(.usage, "There is no notices action called \(Say.quote(action, max: 20)). Nothing was changed.") }
        let (ledger, did) = try await ctx.db.atomically { d -> (NoticeLedger, Bool) in
            var l = try NeedStore.ledger(d); guard let g = given, action != "read" else { return (l, true) }
            switch action {
            case "try":                                            // looked at and written in one step, so two copies of the app cannot both go ahead
                guard let t = g.delivery, l.mayTry(at: t.at) else { return (l, false) }
                l.delivery = t; l.delivery!.outcome = "reserved"; l.considered = g.considered; l.causes = g.causes
            case "end": guard let t = g.delivery, l.delivery?.id == t.id else { return (l, false) }; l.delivery!.outcome = t.outcome
            default: l.considered = g.considered; l.causes = g.causes; l.isUpgraded = g.isUpgraded || l.isUpgraded
            }
            try NeedStore.keep(l, d); return (l, true)
        }
        return Answer(req: "", text: did ? "Kept." : "Not kept.", data: .object(["ledger": Wire.value(ledger), "did": .bool(did)]))
    }
}
