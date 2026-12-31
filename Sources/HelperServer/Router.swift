import Foundation
import HelperCore

/// Turns one request into one answer. Reads come from the hub's cache; acts are logged by request id first.
final class Router: Sendable {
    let statusPages: ProviderPages, pastWeb: StatusFetching
    let hub: Hub, ctx: HelperContext, s: Services, moves: MoveQueue, catalogue: CatalogueStore, models: ModelsInUse, prices: PriceLists, waits = WaitPlaces(), factPlace = FactPlace(), windowCache = WindowCache(), same = SameQuestion(), looks = LookKept(), updates: Updates, carryPath: @Sendable () -> CarryPath, github: GitHubDesk, work = WorkDesk(), sentBefore = SentBefore(), snapshots = SnapshotCache(), linking = LinkState()
    init(hub: Hub, ctx: HelperContext, services: Services, web: PriceFetching = PriceWeb(), updates: Updates? = nil, statusWeb: StatusFetching = StatusWeb(), pastWeb: StatusFetching = StatusWeb(cap: Outages.cap), carryPath: @escaping @Sendable () -> CarryPath = { CarryPath.now() }) { statusPages = ProviderPages(web: statusWeb); self.pastWeb = pastWeb; self.carryPath = carryPath; self.hub = hub; self.ctx = ctx; s = services; github = GitHubDesk(db: ctx.db, reader: services.mac as? any GitHubReading, places: services.history as? any WorkFolderListing); moves = MoveQueue(hub: hub, storage: services.storage, ctx: ctx); catalogue = ctx.catalogue; models = ModelsInUse(services.history, macs: { Dictionary(await ctx.config.value.peers.map { ($0.id, $0.title) }) { a, _ in a } }, prices: { CataloguePrices(await ctx.catalogue.value) }, names: { await ModelsInUse.names(in: ctx.db, since: $0) }); prices = PriceLists(folder: ctx.folder, web: web); self.updates = updates ?? Updates(base: ctx.folder) }

    /// These read what was recorded from the database, so what still waits in memory is written first. `series` joins the two itself.
    static let looksBack: Set = Verbs.looksBack
    static let reads: Set = Verbs.reads
    /// These say nothing of what is in chats, so nothing is counted for them.
    static let chatless: Set = Verbs.chatless
    static let acts = AccessTable.verbs, ownerActs = AccessTable.ownerVerbs     // who may do each one: HelperCore/SetupAccess.swift
    static let everywhere: Set = Verbs.onEveryMac
    static let slow: Set = Verbs.slow

    func handle(line: Data, peer: PeerInfo) async -> Data {
        let r: Request
        do { if JSONDepth.isTooDeep(line, limit: JSONDepth.value) { throw JSONDepth.TooDeep() }; r = try Wire.decoder().decode(Request.self, from: line) } catch { return SocketServer.refusal(Failure(.usage, "That was not a request this helper can read. Nothing was done.")) }
        return SocketServer.line(await answer(r, peer: peer))
    }

    func answer(_ r: Request, peer: PeerInfo) async -> Answer {
        // A forwarded request keeps the id its owner knows, so repeating it from there still acts once.
        // The reply always carries the id the asker sent, or its client takes it for somebody else's.
        var a = await handled(r, peer: peer); a.req = r.id
        // Another Mac's helper: what its version cannot read is left out (OlderMacs.swift). The same test as `Who` makes.
        if let via = r.caller.viaPeer, peer.agent == nil, !peer.isApp { a = await forMac(Text.safe(via, max: 128), a) }
        return a
    }
    /// What one helper tells another about a request. It is no part of what was asked, so it never makes the same request look different.
    static let between = ["owner", "request_id", "timeout_s", "require_live", "attempt", "holder"]
    private func handled(_ r: Request, peer: PeerInfo) async -> Answer {
        let id = (r.caller.viaPeer != nil && peer.agent == nil ? r.args["request_id"]?.string : nil) ?? r.id
        do {
            guard r.schema == Wire.schema else { throw Failure(.usage, "Versions don’t match. Nothing was done.", fix: "Install the same version on both Macs.") }
            guard Request.isID(id) else { throw RequestLog.badID }       // never cut to fit: that could be somebody else's
            var who = Who(r, peer: peer)
            if r.args["owner"]?.bool == true, !who.owner, !Self.reads.contains(r.verb) { throw Failure(.ownerOnly, "--owner only works for the owner at a Terminal window on this Mac. Nothing was done.", fix: "Use Mac Agent Helper, or a window of Terminal, iTerm or Ghostty with no agent in it.") }
            var args = r.args; for k in Self.between { args[k] = nil }
            if case .array? = args["on"], !Self.everywhere.contains(r.verb) { throw Failure(.usage, "\(Say.quote(r.verb, max: 30)) is for one Mac at a time. Nothing was done.", fix: "Name one Mac with --on.") }
            let background = peer.isApp && r.verb == "snapshot" && args["background"] == true
            // Another Mac's round comes by every minute while agents work, also when nobody looks at either Mac.
            let someone = !background && r.verb != "live" && (who.viaPeer == nil || Verbs.countsPeerInterest.contains(r.verb))
            if someone { await hub.asked(r.verb, byApp: peer.isApp) }
            if Self.looksBack.contains(r.verb) || args["at"] != nil { await hub.saveForReading() }
            // Whoever asks gets the lines that wait. Only a window or panel of the app goes on showing them, so only for that are new ones read every few seconds.
            // A picture for nobody in particular, taken in the background or for another Mac's round, holds none of these lines: they wait on, and many are saved at once.
            if !background, r.verb != "snapshot" || who.viaPeer == nil, Self.reads.contains(r.verb), !Self.chatless.contains(r.verb), let w = s.history as? ChatWatching { _ = try? await within(1) { await w.readWaiting(isOnShow: someone && peer.isApp) } }
            // Listing the notes is a read: an act's answer is stored, and the notes are kept in one place.
            if r.verb == "notices" { return try await notices(args, who) }
            if r.verb == "peer-word" { return try await peerWord(args, who, peer) }
            if r.verb == "mailbox-word" { return try await mailboxWord(args, who, peer) }
            // Chat folders belong only in the live reply, never in an act's recorded answer.
            if r.verb == "sync-permission" {
                guard peer.overSSH, let via = who.viaPeer, !via.isEmpty else { throw Self.unknownCommand(r.verb) }
                return Answer(req: id, data: try await s.sync.chatPermission(args))
            }
            // Only the gate itself: started by sshd here, for no other Mac's helper and no agent. Its folders are never recorded either.
            if r.verb == PeerScripts.gateVerb {
                guard peer.overSSH, peer.agent == nil, who.viaPeer == nil else { throw Self.unknownCommand(r.verb) }
                return Answer(req: id, data: try await s.sync.gateShares(args))
            }
            if r.verb == "update", ["check", "status"].contains(args["action"]?.string ?? "check") { var a = try await updateLook(args, who); a.req = id; return a }
            if r.verb == "carry-in" { var a = try await carryIn(args, who, peer); a.req = id; return a }
            // Titles hold words of a chat. Another Mac gets them only when its own app asked, which it is asked about, as for an act.
            if r.verb == "run-facts", let via = who.viaPeer, who.agent == "owner", try args.flag("titles") == true, (try? await ownerAsked(id, r.verb, args, on: via)) != nil { who.owner = true; who.proof = "owner" }
            if Self.reads.contains(r.verb) || r.verb == "blocked" && (r.args["action"] ?? "list") == "list" || r.verb == "mailbox" && (r.args["action"] ?? "show") == "show" { if r.args["require_live"]?.bool == true { try await askLive(r.verb, args, who) }; var a = try await read(r.verb, args, who, peer); a.req = id; return a }
            if r.verb == "limit-import-old", !who.isHere || args["on"] != nil { throw Failure(.usage, OldReadingText.local) }
            guard Self.acts.contains(r.verb) else { throw Self.unknownCommand(r.verb) }
            var unasked: Failure?
            if let via = who.viaPeer, who.agent == "owner", Who.isVouchable(r.verb, args) {
                do { try await ownerAsked(id, r.verb, args, on: via); who.owner = true; who.proof = "owner" }
                catch { guard r.verb == "vpn" else { throw error }; unasked = error as? Failure }       // without the proof it is an agent's, and goes by what agents may do here, as before
            }
            do { try await checkAccess(r.verb, args, who) } catch { throw unasked ?? error }
            try refuseSecrets(args); if r.verb == "report" { try Self.checkReport(args) }; try await refuseSecretWords(r.verb, args); if r.verb == "blocked" { try BlockedStore.check(args) }
            return try await act(id, r.verb, args, who, sender: who.viaPeer == nil ? nil : r.args["attempt"]?.string, deadline: deadline(r, peer))
        } catch { return Self.failed(id, error) }
    }

    static func unknownCommand(_ verb: String) -> Failure { Failure(.usage, "There is no command called \(Say.quote(verb, max: 30)). Nothing was done.", fix: "MacAgentHelper --help") }
    func deadline(_ r: Request, _ peer: PeerInfo) -> Double {
        // Another Mac needs longer. Both figures stay under what the app (20 s) and MacAgentHelper (30 s) wait.
        let asked = r.args["timeout_s"]?.double ?? (peer.isApp && Self.slow.contains(r.verb) ? 170 : (r.args["on"] ?? .null) != .null ? (peer.isApp ? 18 : 27) : 8)
        return min(170, max(1, asked))
    }
    static func failed(_ id: String, _ e: Error) -> Answer {
        let f: Failure = (e as? Failure) ?? (e is DeadlinePassed ? Failure(.failed, "No answer in time.", retry: "safe") : e is CancellationError ? Failure(.failed, "The caller went away.", retry: "safe") : Failure(.failed, Text.safe((e as? LocalizedError)?.errorDescription ?? "\(e)", max: 240)))
        return Answer(req: id, outcome: f.code == .unconfirmed ? .unconfirmed : .notDone, text: f.message, error: f)
    }
    /// Refused before anything is stored or passed on. The value itself is never repeated.
    private func refuseSecrets(_ args: Args) throws {
        for k in args.keys { let l = k.lowercased(); if l != "secret_file", ["password", "passwd", "secret", "token", "private", "psk", "apikey", "api_key", "credential", "username"].contains(where: l.contains) || l == "key" { throw Failure(.usage, "Keys and passwords are never accepted here. Nothing was done or saved.", fix: "Import the VPN file in the Agent Helper app, then name it with --secret-file.") } }
        if let e = args["endpoint"]?.string, e.contains("@") || e.contains("://") { throw Failure(.usage, "Enter just the server and port, with no login. Nothing was done or saved.") }
    }

    /// The same for words that are kept or shown: a report, its reference, and what the owner said.
    private func refuseSecretWords(_ verb: String, _ args: Args) async throws {
        for k in ["owner_said"] + (verb == "report" ? ["text", "ref"] : verb == "organise" ? ["why", "name", "text"] : []) {
            guard let s = args[k]?.string, SecretText.found(in: s) else { continue }
            if k == "ref", await hub.knows(s) { continue }        // a drive or account id can look like a key
            throw Failure(.usage, "Nothing was saved. Remove any login, key or address.", fix: k == "owner_said" ? "Leave it out of the owner's words, or make the change in Mac Agent Helper." : "Say it again without it.")
        }
    }

    /// Runs an act once per id. If the caller's time runs out the act carries on and its answer is kept for `show request`.
    private func act(_ id: String, _ verb: String, _ args: Args, _ who: Who, sender: String?, deadline: Double) async throws -> Answer {
        let attempt: String
        switch try await hub.requests.start(id, verb: verb, args: args, who: who.key, peer: Self.macName(args, "on"), sender: sender) {
        case .finished(let a, let at, let peer): return Self.receipt(id, verb, at, a, on: peer.flatMap { $0 == hub.macID || $0 == "all" ? nil : $0 })
        case .different: throw Failure(.usage, "Request id \(id) was already used for something else. Nothing was done.", fix: "Use a new id.")
        case .running: return Self.unconfirmed(id, "That request is still running. It was not started again.")
        case .new(let a): attempt = a
        }
        let log = hub.requests
        do {
            return try await within(deadline) { [self] in
                var a: Answer
                do { a = try await noting(verb, args, who) { try await route(id, verb, args, who) } } catch { a = Self.failed(id, error) }
                // Whoever could not confirm it, the way to find out is this request, on the Mac it was asked on.
                if a.error?.code == .unconfirmed { let look = "MacAgentHelper show request \(id)"; a.error?.fix = look; a.error?.retry = "look_up_first"; a.next = [look] }
                a.req = id; return await log.finish(id, attempt: attempt, verb: verb, args: args, who: who.key, a)
            }
        } catch is DeadlinePassed { return Self.unconfirmed(id, "Still working on it. The result is not known yet.") }
    }
    static func unconfirmed(_ id: String, _ text: String) -> Answer {
        Answer(req: id, outcome: .unconfirmed, text: text, next: ["MacAgentHelper show request \(id)"], error: Failure(.unconfirmed, text, fix: "MacAgentHelper show request \(id)", retry: "look_up_first"))
    }

    private func route(_ id: String, _ verb: String, _ args: Args, _ who: Who) async throws -> Answer {
        let me = hub.macID; var args = args
        // Whole, and only on this Mac. Activity shows a short form, and neither is in the picture sandboxed programs read.
        // A dry run changes nothing, so it leaves none of them behind either.
        if !who.owner, verb != "report", (try? args.flag("dry_run")) != true, let said = args["owner_said"]?.string { try await hub.requests.said(id, verb: verb, who: who.key, said) }
        if !who.owner, verb != "storage-move", verb != "setup-set", OwnerWords.mayRelay(verb, args) {
            await hub.log("owner", "\(verb) relayed by \(Say.tool(who.agent)). Owner's words: \(Say.quote(args["owner_said"]?.string ?? "", max: 110))"); args["owner_said"] = nil
        }
        var who = who; who.stays = who.viaPeer != nil || args["on"] != nil
        if verb == "install" { who.stays = false; return try await install(id, args, who) }       // here `on` is what is being installed, and that Mac has no helper to ask yet
        if verb == "update" { return try await update(id, args, who) }       // here `on` is what is being updated: this helper sends the app there itself
        guard let on = try Self.macName(args, "on") else { return try await perform(id, verb, args, who) }
        var local = args; local["on"] = nil; local["on_exact"] = nil
        let cfg = await ctx.config.value, to = on == "all" ? "all" : args["on_exact"]?.bool == true ? on : try await resolveMac(on)
        // The app names the Mac that was on show. If it has gone, another one with that name is not meant.
        if to != "all", to != me, args["on_exact"]?.bool == true, !cfg.peers.contains(where: { $0.id == to }) { throw Failure(.notFound, "That Mac is no longer set up. Nothing was changed.") }
        if to == me, on != "all" { return try await perform(id, verb, local, who) }
        guard who.viaPeer == nil else { throw Failure(.usage, "Can’t forward twice. Nothing was done.", fix: "Send the request directly to the target Mac.") }
        if on == "all" {
            guard me != "all", !cfg.peers.contains(where: { $0.id == "all" }) else { throw Failure(.ambiguous, "A Mac here has the ID all, so it is not clear whether one or every Mac was meant. Nothing was done.", fix: "Remove that Mac and add it again under another name.") }
            guard Self.everywhere.contains(verb) else { throw Failure(.usage, "\(verb) cannot run on every Mac at once. Nothing was done.", fix: "Name one Mac with --on.") }
            try Self.checkEverywhere(verb, local)
            local = Self.sharedArguments(verb, local)
            guard let some = try await macList(args, cfg) else { return try await onAll(id, verb, local, who, cfg.peers) }
            return try await onAll(id, verb, local, who, cfg.peers.filter { some.contains($0.id) }, here: some.contains(me))
        }
        let a = try await forward(id, verb, local, who, to: to); return verb == "carry-set" ? await carryAlso(local, who, on: to, a) : a
    }
    /// Letters, digits and a few marks only, so another Mac's word can stand in a command.
    static func isPlain(_ s: String) -> Bool { (1...40).contains(s.count) && s.first != "-" && s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || "_-.".unicodeScalars.contains($0) } }
    func forward(_ id: String, _ verb: String, _ args: Args, _ who: Who, to peer: String) async throws -> Answer {
        guard who.viaPeer == nil else { throw Failure(.usage, "Can’t forward twice. Nothing was done.", fix: "Send the request directly to the target Mac.") }
        if Self.ownerActs.contains(verb), !Who.isVouchable(verb, args), who.owner || AccessTable.need(verb) == .person { throw Failure(.ownerOnly, "This can only be done on that Mac itself. Nothing was done.", fix: "Open Mac Agent Helper on that Mac to make this change.") }
        if verb == "setup-set", !who.owner { try await checkFarSetup(args) }
        if ["clear-need", "snooze-need", "undo-need"].contains(verb), await hub.isStranger(peer) { throw Failure(.peerDown, "A different Mac now answers there. Nothing was changed.", fix: "Remove that Mac in the main window → Macs → Mac Group Settings, then add it again.") }
        if who.owner, Who.isVouchable(verb, args) { await hub.vouch(id, mark: RequestLog.mark(verb, args)) }
        if who.holder == nil, verb == "hold" || verb == "awake-set" && args["action"]?.string == "start" { throw Self.unknownRun(await ctx.config.value.macTitle) }
        var a = args; a["request_id"] = .string(id); a["timeout_s"] = 40
        a["attempt"] = try await hub.requests.sent(id, to: peer).map(JSONValue.string); a["holder"] = who.holder.map(JSONValue.string)
        let isAwake = ["hold", "release", "awake-set"].contains(verb); var r: Answer
        do { r = try await s.sync.call(peer: peer, verb: verb, args: a, caller: who.caller, timeout: 45) } catch { if isAwake { await hub.changedAwake(on: peer) }; throw error }       // it may have happened all the same
        if isAwake { await hub.changedAwake(on: peer) }
        // Every version that knows the question asks this Mac back, and gets a yes. An older one refuses it before that.
        if r.error == nil { await learn(verb, r, from: peer) }
        if verb == "vpn", who.owner, let e = r.error { r = await vpnRefused(r, e, args, on: peer) }
        if verb == "report" { if let n = r.data?["id"]?.string, Self.isPlain(n), Self.isPlain(peer) { r.next = ["MacAgentHelper wait need \(n) --on \(peer) --up-to 90s"] } else { r.next = [] } }
        if let h = r.data?["id"]?.string, r.error == nil { if verb == "hold" { await hub.tookFarHold(h, on: peer, for: min(7 * 86400, max(1, (try? args.num("for_s")) ?? 7 * 86400))) } else if verb == "release" { await hub.endedFarHold(h, on: peer) } }
        Task(executorPreference: Lanes.work) { await self.hub.refreshPeers() }
        return try await fromFar(r, peer, who)
    }
    /// A Mac's word that its owner asked is not enough: any program with SSH access could say it. Ask that Mac's helper, which only remembers what its own app did.
    /// That it could not be asked is not the same as that it said no.
    private func ownerAsked(_ id: String, _ verb: String, _ args: Args, on via: String) async throws {
        let c = await ctx.config.value, me = Say.quote(c.macTitle, max: 30), them = Say.quote(c.peers.first { $0.id == via }?.title ?? via, max: 40), a: Answer
        do {
            a = try await s.sync.call(peer: via, verb: "show", args: ["topic": "request", "id": .string(id), "check": "owner"], caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 12)
            if let e = a.error, e.code != .notFound { throw e }
        } catch { throw Failure(.peerDown, "\(me) couldn’t check with \(them). Nothing was changed.", fix: "Open Mac Agent Helper on \(me).", retry: "safe") }
        guard a.error == nil, a.facts.contains(where: { $0.what == "owner-request" && $0.id == id && $0.values["mark"]?.string == RequestLog.mark(verb, args) }) else {
            throw Failure(.ownerOnly, "\(them) says \(Self.notAsked) Nothing was changed.", fix: "Open Mac Agent Helper on \(me).")
        }
    }
    private func onAll(_ id: String, _ verb: String, _ args: Args, _ who: Who, _ peers: [PeerSpec], here: Bool = true) async throws -> Answer {
        let title = await ctx.config.value.macTitle, about = FleetSettings.About.of(verb)
        let parts: [(Int, Part)] = await withTaskGroup(of: (Int, Part).self) { g in
            // This Mac's own change joins its list of changes by itself, also when another Mac does not confirm its own.
            if here { g.addTask { (0, await self.part(id, verb, args, self.hub.macID, title) { try await self.noting(verb, args, who) { try await self.perform(id, verb, args, who) } }) } }
            for (i, p) in peers.enumerated() { g.addTask { (i + 1, await self.part(id, verb, args, p.id, p.title) { try await self.forward(id, verb, args, who, to: p.id) }) } }
            var out: [(Int, Part)] = []; for await x in g { out.append(x) }; return out.sorted { $0.0 < $1.0 }
        }
        var a = Self.together(id, parts.map(\.1))
        if let about, case .object(var o)? = a.data { o["settings"] = Wire.value(await fleetSettings(about)); a.data = .object(o) }
        return a
    }
}
