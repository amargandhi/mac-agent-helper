import HelperOperations
import Foundation
import HelperCore
import Network

/// Carrying saved chats home: what was chosen, when it goes, and who may hand something in. The sending is in BackupKit/Carry*.
extension Router {
    static let carryAsked = "carry.asked", carrySlice: TimeInterval = 600
    private static let noCarry = Failure(.appDown, "This helper cannot carry saved chats. Nothing was done.", fix: "Update Mac Agent Helper.")
    private func name(_ id: String?, _ c: Config) -> String { id.map { i in Text.safe(i == hub.macID ? c.macTitle : c.peers.first { $0.id == i }?.title ?? i, max: 40) } ?? "" }

    // MARK: Reading
    func carryReport() async throws -> CarryReport {
        guard let k = s.carry else { throw Self.noCarry }
        let plan = await CarryPlan.read(ctx.db), c = await ctx.config.value, kept = try await historyPlan(), st = await k.status(), through = name(plan.through, c), copies = await s.copies?.status(), (known, spool) = await k.guests()
        let isGoing = await hub.running("carry"), asked = await carryIsAsked(), here = await carryWait(asked: asked), left = st.left?.files ?? 0; var wait: CarryWait?
        let state: CarryState
        if !plan.on { state = .off } else if !kept.on || kept.place == nil { state = .notSaving } else if isGoing { state = .sending } else if (kept.backup == nil ? copies?.place : copies?.backup?.place)?.connected == true { state = .home }
        else if kept.backup != nil { state = .left }          // kept on this Mac, and its back-up goes to the drive when that is back. That is not carried yet
        else if st.left != nil, left == 0 { state = st.held.files > 0 ? .held : .done }
        else if let w = here ?? st.wait.flatMap({ $0.isMoment ? nil : $0 }) { wait = w; state = .waiting } else { state = .left }
        var guests = plan.takes.map { CarryGuest(id: $0, title: name($0, c), on: true) }
        for (i, g) in known { if let n = guests.firstIndex(where: { $0.id == i }) { guests[n].lastAt = g.lastAt; guests[n].placed = g.placed; guests[n].waiting = g.waiting } else { guests.append(CarryGuest(id: i, title: name(i, c), on: false, lastAt: g.lastAt, placed: g.placed, waiting: g.waiting)) } }
        let text = wait.map { CarryWords.wait($0, through) } ?? CarryWords.say("state." + state.rawValue, through)
        return CarryReport(mac: hub.macID, plan: plan, state: state, text: text, through: plan.through.map { CarryMac(id: $0, title: name($0, c)) }, choices: c.peers.map { CarryMac(id: $0.id, title: name($0.id, c)) }, level: kept.level, waitingFor: wait.map { HistoryWait($0.rawValue, CarryWords.wait($0, through)) }, status: st, guests: guests.sorted { $0.title < $1.title }, spool: spool)
    }
    func carry(_ args: Args) async throws -> Answer {
        if let k = args.keys.sorted().first(where: { $0 != "on" }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with carry.", fix: "MacAgentHelper carry --help") }
        let r = try await carryReport(); return Answer(req: "", text: Self.words(r).joined(separator: "\n"), data: Wire.value(r))
    }
    static func words(_ r: CarryReport) -> [String] {
        func n(_ c: CarryCount) -> String { "\(Say.n(c.files, "file")), \(Text.bytes(c.bytes))" }; var o = [r.text]
        if r.plan.on || r.placed.files > 0 {
            if let t = r.through { o.append("Through: \(Say.quote(t.title, max: 40)), \(r.plan.limitMBps.map { "up to \($0.formatted(.number.locale(Locale(identifier: "en_GB")))) MB/s" } ?? "no speed limit")") }
            if let p = r.progress { o.append("Sending: \(p.files) of \(p.ofFiles) files, \(Text.bytes(p.bytes)) of \(Text.bytes(p.ofBytes))") } else if let l = r.left { o.append("Left to send: \(n(l))") }
            if r.held.files > 0 { o.append("Held on the other Mac: \(n(r.held))") }; if r.placed.files > 0 { o.append("Placed: \(n(r.placed))\(r.lastPlaced.map { ", last \(Say.clock($0))" } ?? "")") }
            if r.isSame == false, let p = r.place { o.append(CarryWords.say("other_place", Say.quote(r.through?.title ?? p, max: 40))) }
        }
        for g in r.guests { o.append("Carrying for \(Say.quote(g.title, max: 40))\(g.on ? "" : " (off)"): \(n(g.placed)) placed\(g.waiting.files > 0 ? ", \(n(g.waiting)) waiting here" : "")") }; return o
    }

    // MARK: When
    /// Why nothing may go now. What was asked for goes on a phone's network and on battery as well.
    func carryWait(asked: Bool) async -> CarryWait? {
        if await historyPaused() { return .paused }; let net = await hub.network.value?.connection?.kind, path = carryPath()
        if net == Connection.Kind.none { return .offline }; if asked { return nil }
        if net == .hotspot || path.expensive { return .hotspot }; if path.low { return .lowData }
        let cell = await hub.host; if cell.at.map({ Date().timeIntervalSince($0) < 120 }) == true, cell.why == nil, cell.value?.knownOnBattery == true { return .battery }
        return nil
    }
    /// Asked for by somebody, and not finished. It holds for a day, over a restart too.
    func carryIsAsked() async -> Bool { ((try? await ctx.db.get(Self.carryAsked)) ?? nil).flatMap(Double.init).map { let t = Date().timeIntervalSince1970 - $0; return t >= 0 && t < 86400 } ?? false }
    private func asked(_ on: Bool) async { try? await ctx.db.set(Self.carryAsked, on ? "\(Date().timeIntervalSince1970)" : "0") }

    /// Once a minute. First what waits here for other Macs, then this Mac's own.
    func carryIfDue(lastTry: Date?, lastLook: Date?) async -> (tried: Bool, looked: Bool) {
        guard let k = s.carry else { return (false, false) }; let plan = await CarryPlan.read(ctx.db); if !plan.takes.isEmpty || plan.through != nil { _ = await k.deliver() }
        guard plan.on, let to = plan.through, let kept = try? await historyPlan(), kept.on, kept.place != nil, await !moves.busy, await !hub.running("backup"), await !hub.running("carry"), let c = s.copies else { return (false, false) }
        let saved = await c.status()
        guard saved.place?.connected == false, let started = saved.lastStarted else { return (false, false) }
        let asked = await carryIsAsked(), before = await k.status()
        let look = BackupSchedule.checkCarry(before, saved: started, lastLook: lastLook)
        let st = look ? await k.look() : before
        guard BackupSchedule.carryDue(st, asked: asked, lastTry: lastTry) else {
            if asked, st.left?.files == 0 { await self.asked(false) }
            return (false, look)
        }
        guard await carryWait(asked: asked) == nil, await hub.begin("backup") else { return (false, look) }
        await hub.note("carry", "Starting."); Task(executorPreference: Lanes.work) { await self.runCarry(to, plan) }; return (true, look)
    }
    /// The place of a save is taken already: the two never run together. It goes in turns, so that saving comes in between.
    private func runCarry(_ to: String, _ plan: CarryPlan) async {
        guard let k = s.carry else { return }; let h = hub, before = await k.status(), sync = s.sync, me = Caller(agent: "agent-helper", pid: getpid(), proof: "process")
        let st = await k.send(to: to, limitMBps: plan.limitMBps, slice: Self.carrySlice, mayGo: { [self] in
            let p = await CarryPlan.read(ctx.db); guard p.on, p.through == to, (try? await historyPlan())?.on == true else { return .stopped }; return await carryWait(asked: await carryIsAsked())
        }, progress: { p in Task { await h.progress("carry", "\(p.files) of \(p.ofFiles)") } }) { args in
            let a: Answer; do { a = try await sync.call(peer: to, verb: "carry-in", args: args.merging(["timeout_s": 160]) { $1 }, caller: me, timeout: 165) } catch let f as Failure where f.code == .appDown || f.code == .usage { throw CarryHalt(.oldVersion) }
            if let w = a.data?["why"]?.string.flatMap(CarryWait.init(rawValue:)) { throw CarryHalt(w) }
            if let e = a.error { throw e.code == .usage ? CarryHalt(.oldVersion) : e as Error }; guard let d = a.data else { throw CarryHalt(.failed) }; return d
        }
        if st.left?.files == 0 || st.wait == .stopped { await asked(false) }; await hub.note("carry", nil); await hub.note("backup", nil)          // in this order, so that what is asked for next is not taken for this one
        let n = st.placed.files + st.held.files - before.placed.files - before.held.files, them = name(to, await ctx.config.value)
        if n > 0 { await hub.log("backup", "\(Say.n(n, "saved file")) carried to \(Say.quote(them, max: 40)).") }; if let w = st.wait, w != before.wait { await hub.log("backup", CarryWords.wait(w, them)) }
        // Somebody asked for a save meanwhile.
        if await s.copies?.status().job?.state == "accepted", await !historyPaused(), await hub.begin("backup") { await runCopies("asked", reserved: true) }
    }

    // MARK: Changing
    func carrySet(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        guard let k = s.carry else { throw Self.noCarry }; let action = try args.text("action", max: 20) ?? "set", allowed: Set<String> = switch action { case "set": ["action", "on_carry", "through", "limit_mbps", "spool_gb"]; case "take": ["action", "mac", "value"]; case "send": ["action", "hotspot"]; default: ["action"] }
        if let x = args.keys.sorted().first(where: { !allowed.contains($0) }) { throw Failure(.usage, "\(Say.quote(x, max: 30)) does not go with carry \(Say.quote(action, max: 20)). Nothing was changed.", fix: "MacAgentHelper carry --help") }
        var plan = await CarryPlan.read(ctx.db), text = "", extra: [String] = []; let c = await ctx.config.value, was = plan
        switch action {
        case "set":
            if args["through"] != nil { let t = try args.text("through"); plan.through = t == nil || t == "none" ? nil : try await resolveMac(t!); guard plan.through != hub.macID else { throw Failure(.usage, "Choose another Mac. Nothing was changed.", fix: "MacAgentHelper show macs") }
                guard plan.through == nil || c.peers.contains(where: { $0.id == plan.through }) else { throw Failure(.notFound, "That Mac is no longer set up. Nothing was changed.") } }
            if let v = args["limit_mbps"] { plan.limitMBps = v == .null || v == "none" ? nil : try args.num("limit_mbps") { CarryPlan.speeds.contains($0) } }
            if args["spool_gb"] != nil, let g = try args.num("spool_gb", accepting: { CarryPlan.spools.contains($0) }) { plan.spoolGB = g }
            if let on = try args.flag("on_carry") { plan.on = on } else if args["through"] != nil, plan.through != nil, was.through == nil { plan.on = true }
            if plan.through == nil { if try args.flag("on_carry") == true { throw Failure(.notMet, CarryWords.say("answer.need_mac"), fix: "MacAgentHelper carry --through MAC") }; plan.on = false }
            if plan.on, !was.on { let h = try await historyPlan(); guard h.on, h.place != nil else { throw Failure(.notMet, CarryWords.say("answer.need_saving"), fix: "MacAgentHelper setup history") } }
            guard plan != was else { let r = try await carryReport(); return Answer(req: id, text: r.text, data: Wire.value(r)) }
            // The other Mac is told first. One that could not be told is chosen all the same, and says so as long as it says no.
            if plan.on, let to = plan.through, !was.on || was.through != to { extra += try await tell(to, true, who) }
            if let old = was.through, was.on, !plan.on || plan.through != old { _ = try? await tell(old, false, who); await k.stop() }
            try await plan.save(ctx.db); text = plan.on != was.on || plan.through != was.through ? CarryWords.say(plan.on ? "answer.on" : "answer.off", name(plan.through ?? was.through, c)) : CarryWords.say("answer.saved")
            await hub.log("setup", "\(Say.tool(who.author)): \(text)")
        case "take":
            let mac = try await resolveMac(try args.need("mac", max: 120)), on = try args.flag("value") ?? true; guard mac != hub.macID, !on || c.peers.contains(where: { $0.id == mac }) else { throw Failure(.usage, "Choose another Mac. Nothing was changed.", fix: "MacAgentHelper show macs") }
            plan.takes.removeAll { $0 == mac }; if on { plan.takes.append(mac) }; try await plan.save(ctx.db); text = CarryWords.say(on ? "answer.take_on" : "answer.take_off", name(mac, c)); if plan != was { await hub.log("setup", "\(Say.tool(who.author)): \(text)") }
            if on, try await historyPlan().drive == nil { extra.append(CarryWords.wait(.notReady, name(hub.macID, c))) }
        case "send":
            guard plan.on, plan.through != nil else { throw Failure(.notMet, CarryWords.say("answer.need_mac"), fix: "MacAgentHelper carry --through MAC") }; let h = try await historyPlan(); guard h.on, h.place != nil else { throw Failure(.notMet, CarryWords.say("answer.need_saving"), fix: "MacAgentHelper setup history") }
            if await hub.running("carry") { await asked(true); return Answer(req: id, text: CarryWords.say("answer.running"), next: ["MacAgentHelper carry"]) }
            let w = await carryWait(asked: false); if let w, [.hotspot, .lowData].contains(w), !who.owner, try args.flag("hotspot") != true { throw Failure(.notMet, CarryWords.say("answer.mobile"), fix: "MacAgentHelper carry now --hotspot") }
            if let w = await carryWait(asked: true) { throw Failure(.notMet, CarryWords.wait(w, name(plan.through, c)), fix: "MacAgentHelper carry") }
            let st = await k.look(), r = try await carryReport(); if r.state == .home || st.left?.files == 0 && st.held.files == 0 { return Answer(req: id, text: r.state == .home ? r.text : CarryWords.say("answer.nothing"), data: Wire.value(r)) }
            await asked(true); if await hub.begin("backup") { await hub.note("carry", "Starting."); let to = plan.through!, p = plan; Task(executorPreference: Lanes.work) { await self.runCarry(to, p) } }       // while a save runs, it follows within a minute
            await hub.log("backup", "\(Say.tool(who.author)) started carrying saved chats."); return Answer(req: id, text: CarryWords.say("answer.started"), next: ["MacAgentHelper carry"])
        case "stop": await asked(false); await k.stop(); text = CarryWords.say("answer.stopped")
        default: throw Failure(.usage, "Use set, take, send or stop. Nothing was changed.", fix: "MacAgentHelper carry --help")
        }
        return Answer(req: id, text: ([text] + extra).joined(separator: " "), data: Wire.value(try await carryReport()), next: ["MacAgentHelper carry"])
    }
    /// Asks the Mac that carries to do so for this one. An act of its own there, so its own levels count, and the owner's yes is checked back here.
    private func tell(_ to: String, _ on: Bool, _ who: Who) async throws -> [String] {
        let them = name(to, await ctx.config.value); guard who.viaPeer == nil else { return [] }        // the Mac that asked tells it: `carryAlso`
        do { let a = try await forward("r_" + UUID().uuidString.lowercased(), "carry-set", ["action": "take", "mac": .string(hub.macID), "value": .bool(on)], who, to: to); if let e = a.error { return on ? [e.code == .usage ? CarryWords.wait(.oldVersion, them) : CarryWords.wait(.refused, them)] : [] }; return [] }
        catch { return on ? [CarryWords.wait(.macAway, them)] : [] }
    }
    /// After `set` on another Mac: this one tells the Mac that carries, because nothing is passed on twice.
    func carryAlso(_ args: Args, _ who: Who, on mac: String, _ a: Answer) async -> Answer {
        guard who.viaPeer == nil, a.error == nil, (args["action"]?.string ?? "set") == "set", let p = a.data?["plan"], p["on"]?.bool == true, let to = p["through"]?.string else { return a }
        let sent: Args = ["action": "take", "mac": .string(mac), "value": true], id = "r_" + UUID().uuidString.lowercased(), c = await ctx.config.value
        // The two Macs may have another word for each other than this one has, and only a Mac that is known here is told.
        guard to == hub.macID || c.peers.contains(where: { $0.id == to }) else { return a }; var a = a
        let r = to == hub.macID ? try? await carrySet(id, sent, who) : try? await forward(id, "carry-set", sent, who, to: to); if r == nil || r?.error != nil { a.text += " " + CarryWords.wait(r == nil ? .macAway : .refused, name(to, c)) }; return a
    }

    // MARK: From another Mac
    /// Only over SSH, only from a Mac this one agreed to carry for, and never written into the list of requests: it holds the pieces themselves.
    func carryIn(_ args: Args, _ who: Who, _ peer: PeerInfo) async throws -> Answer {
        guard let k = s.carry, let via = who.viaPeer, peer.overSSH else { throw Self.unknownCommand("carry-in") }
        let plan = await CarryPlan.read(ctx.db); func no(_ w: CarryWait) -> Answer { Answer(req: "", data: .object(["why": .string(w.rawValue)])) }
        guard plan.takes.contains(via), await ctx.config.value.peers.contains(where: { $0.id == via }) else { return no(.refused) }; guard await !moves.busy else { return no(.busy) }
        return Answer(req: "", data: try await k.take(args, from: via, spool: Int64(plan.spoolGB * 1e9)))
    }
}

/// What macOS says about the way out: a phone's network, and Low Data Mode.
struct CarryPath: Sendable, Equatable { var expensive = false, low = false
    private static let watch: NWPathMonitor = { let m = NWPathMonitor(); m.start(queue: DispatchQueue(label: "agenthelper.carry", qos: .utility)); return m }()
    static func now() -> Self { let p = watch.currentPath; return Self(expensive: p.isExpensive, low: p.isConstrained) } }
