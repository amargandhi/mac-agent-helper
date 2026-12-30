import Foundation
import HelperCore

public actor SyncEngine: SyncService, LiveFollowing {
    struct Route { var host: String; var at: Date, since = Date() }
    private struct Run { var id: UUID; var force: Bool; var task: Task<SyncStatus, Never> }
    let context: HelperContext, link: PeerTransport, ports: PortReading; private let base: URL, home: String, facts: FactStore
    var routes: [String: Route] = [:], book = WayBook()       // the way in use to each Mac, and what BestWay knows of the others
    private let tail: TailnetBook, lead: Double                // lead: seconds the way at home has before Tailscale is tried beside it
    var homeTried: [String: Date] = [:]; private var online: Set<String> = []      // when the home addresses were last tried, and whom Tailscale last had on
    var misses: [String: Int] = [:]
    var down: [String: (until: Date, why: String)] = [:]
    private var opening: [String: Task<String, Error>] = [:], openingEnds: [String: ContinuousClock.Instant] = [:]      // the second only where a short live question began it
    private var interested: [String: Set<UUID>] = [:]
    private func leave(_ id: String, _ job: Task<String, Error>, _ ticket: UUID) {
        guard opening[id] == job else { return }
        interested[id]?.remove(ticket)
        if interested[id]?.isEmpty == true {
            interested[id] = nil; opening[id] = nil; job.cancel()
        }
    }
    private func joined(_ id: String, _ job: Task<String, Error>) async throws -> String {
        let ticket = UUID()
        interested[id, default: []].insert(ticket)
        return try await withTaskCancellationHandler {
            let host = try await job.value
            try Task.checkCancellation()
            return host
        } onCancel: { Task { await self.leave(id, job, ticket) } }
    }
    private var olderBar: [String: ContinuousClock.Instant] = [:]          // peer id -> until when its MacAgentHelper is taken for one that does not know `--only-on`
    private var needsSearch: [String: ContinuousClock.Instant] = [:]       // the command was not in .local/bin
    private var pictures: [String: (mark: String, data: Data)] = [:]          // peer id -> the last picture it sent, so that it only sends what is different
    private var written: [String: Date] = [:], unwritten: [String: MacSnapshot] = [:]       // only for the current turn, cleared together by drop
    private var farIDs: [String: String] = [:]                 // peer id -> the name that Mac gives itself
    var gone: [String: Int] = [:]                      // goes up each time a Mac is removed, so a late reply from before is told apart
    private var copying: [String: Task<SyncStatus.PeerSync, Never>] = [:]
    private var running: Run?
    private var listeners: [@Sendable (String) -> Void] = []
    private var state = SyncStatus(running: false, lastStarted: nil, lastFinished: nil, lastForced: nil, perPeer: [], message: "Not synced yet.")
    private var ready = false
    private var left = Left()                                  // what this sync passed over on purpose
    private let asks: Asks, pace: Double, silence: Double, look: Double, quick: Double         // pace: seconds between two looks at a request. silence: how long without a sign of work before a Mac is woken again. look: how long the drive for chats has to answer. quick: how long an open connection has before that Mac is asked the whole way too
    private var answered: Set<String> = [], waitsForOthers = false, checked = 0
    private struct Word {
        let permission: ChatPermission?, why: String?, until: ContinuousClock.Instant; var isSilent = false
    }
    private let later = Later()
    private var copyingRoot: StorageRoot?
    private var copyingExtras: [String] = []
    private var renewing: [String: Task<Word, Never>] = [:]
    private var words: [String: Word] = [:]                    // peer id -> whether it and this Mac both share chats with each other, and when it last said so
    private var agreed: [(peer: PeerSpec, host: String)] = [], unheard = 0      // in this sync: the Macs that said yes, and how many have not been asked yet
    private var told: Set<String> = [], ownID: String?         // whom the last facts named, and this Mac's hardware id

    public init(_ context: HelperContext) { self.init(context, transport: SSHTransport()) }
    public init(_ context: HelperContext, transport: PeerTransport) { self.init(context, transport: transport, base: Paths.base, home: ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] ?? NSHomeDirectory(), tailscale: transport is SSHTransport ? TailscaleCommand() : NoTailscale(), ports: transport is SSHTransport ? SystemPorts() : NoPorts()) }
    init(_ context: HelperContext, transport: PeerTransport, base: URL, home: String, pace: Double = 3, silence: Double = 90, look: Double = 8, quick: Double = 7, lead: Double = 3, uuid: String? = nil, tailscale: TailnetReading = NoTailscale(), ports: PortReading = NoPorts()) {
        // ssh can end before it has read what is sent to it. Without this, that write would end the whole helper.
        signal(SIGPIPE, SIG_IGN); ownID = uuid
        self.context = context; link = transport; self.ports = ports; self.base = base; self.home = home; facts = .init(context: context, base: base); asks = .init(base: base); self.pace = pace; self.silence = silence; self.look = look; self.quick = quick; self.lead = lead; tail = .init(tailscale, db: context.db)
    }
    private func prepare() async throws {
        guard !ready else { return }
        try await SyncLedger.prepare(context.db)
        if let s = try await context.db.get("sync.status"), var old = try? Wire.decoder().decode(SyncStatus.self, from: Data(s.utf8)), !ready {
            if old.running { old.running = false; old.message = "The last sync was interrupted. The next one carries on from there." }
            if running == nil { state = old }
        }
        // What the last run of this helper told the others may no longer be true, and it is taken back at the next look (`tellChanges`).
        if !ready, told.isEmpty, let d = try? Data(contentsOf: base.appending(path: SharedFacts.file)), let f = try? Wire.decoder().decode(SharedFacts.self, from: d) { told = Set((f.with ?? []).map { $0.uppercased() }) }
        ready = true; hearPorts()
    }
    deinit { book.ear?.cancel(); for l in book.looking.values { l.task.cancel() } }

    public func status() async -> SyncStatus { try? await prepare(); await tellChanges(); return state }

    // MARK: whether chats are copied
    /// Off until the owner turns it on, on each Mac for itself. It covers this Mac's own chats going to the library, another Mac fetching them,
    /// and this Mac fetching another's. Anything but a clear yes is no, and the switch for sharing in the settings counts too, whoever asks for a sync.
    public func copiesChats() async -> Bool { guard await context.config.value.syncEnabled else { return false }; return ((try? await context.db.get("sync.chats.on")) ?? nil) == "1" }
    public func setCopiesChats(_ on: Bool) async throws {
        try await prepare(); try await context.db.set("sync.chats.on", on ? "1" : "0")
        // A no is told to the other Macs at once. A yes waits for the next sync, which knows where this Mac's chats go.
        if !on { words = [:]; for u in told { await disagree(u) }; dropParts(); try await facts.publish(library: nil, chats: "off", copied: await lastCopied()); told = [] }
    }
    /// The Macs that this one shares chats with now.
    private func recipients() async -> Set<String> { guard await copiesChats() else { return [] }; return Set(await context.config.value.peers.filter(\.syncChats).compactMap { $0.uuid?.uppercased() }) }
    /// A Mac that is no longer shared with must be able to read that at once, not after the next sync. Cheap enough to ask at every status.
    public func tellChanges() async {
        guard unsettled.isEmpty else { return }; let now = await recipients(); guard !told.isSubset(of: now) else { return }; for u in told.subtracting(now) { await disagree(u) }
        do { try await facts.publish(library: nil, chats: now.isEmpty ? "off" : "away", with: now.sorted(), copied: await lastCopied()); told = now; dropParts() } catch {}      // still in `told`, so it is tried again
    }
    /// What broken fetches left on the library drive goes too. Nobody waits for the drive.
    private func dropParts() {
        let context = context, base = base, look = look
        Task { await Library.dropParts(await context.config.value, base: base, keep: Self.partNames(await self.recipients()), limit: look) }
    }
    private static func partNames(_ ids: Set<String>) -> Set<String> { Set(ids.map { FileCopy.short($0.uppercased()) }) }
    /// Answer sync-permission over SSH from the current settings. Saved facts cannot give consent.
    public func chatPermission(_ args: [String: JSONValue]) async throws -> JSONValue {
        let no = Failure(.notYours, "This Mac has not agreed to share chats with that Mac.")
        if ownID == nil { ownID = await MacProbe.thisMac() }
        guard let source = ownID?.uppercased(), args["source"]?.string == source,
              let recipient = args["recipient"]?.string, UUID(uuidString: recipient) != nil, recipient != source else { throw no }
        func allows(_ c: Config) -> Bool {
            c.syncEnabled && c.peers.contains { $0.syncChats && $0.uuid?.uppercased() == recipient }
        }
        let c = await settled()
        guard allows(c), await copiesChats() else { throw no }
        let library = try await Library.currentID(c, limit: look)
        guard await copiesChats() else { throw no }
        let now = await settled()
        guard !Task.isCancelled, allows(now), c.libraryRootID == now.libraryRootID, c.roots == now.roots else { throw no }
        return Wire.value(ChatPermission(source: source, recipient: recipient, macID: now.macID, library: library, stores: ChatStore.all(now)))
    }

    /// What `agentbar peer-gate` may pass on to the Mac with this hardware id, asked afresh for every command it lets in: this Mac's chat
    /// folders while the owner shares chats and has a yes here for that Mac, and nothing otherwise. The folders go only to the gate on this
    /// Mac, never into the facts other Macs read.
    public func gateShares(_ args: [String: JSONValue]) async throws -> JSONValue {
        let no = Failure(.notYours, "This Mac has not agreed to share chats with that Mac.")
        guard let mac = args["mac"]?.string?.uppercased(), UUID(uuidString: mac) != nil else { throw no }
        let c = await settled()
        guard c.syncEnabled, c.peers.contains(where: { $0.syncChats && $0.uuid?.uppercased() == mac }), await copiesChats(),
              try await ChatConsent(context.db).macs().contains(mac) else { throw no }
        return Wire.value(GateShares(stores: ChatStore.all(c)))
    }

    /// Only the short-lived answer to our own request can authorise copying. A changed library or
    /// folder list needs a new round, since this one may already be using the previous locations.
    private func refusal(_ p: PeerSpec, _ host: String) async -> String? {
        if let why = await whyStop(p) { return why }
        guard let w = words[p.id] else { return "The chat sharing agreement has changed. Try syncing again." }
        if w.why != nil || .now < w.until { return w.why }
        guard let previous = w.permission else { return "Chat sharing could not be confirmed." }
        // The local writer and the relay can both reach the same deadline.
        if let renewal = renewing[p.id] { return await renewal.value.why }
        let job = Task { await self.confirm(p, host, macID: previous.macID, library: previous.library, previous: previous) }
        renewing[p.id] = job
        defer { renewing[p.id] = nil }
        return await job.value.why
    }
    /// Asked while bytes are on their way. A no ends them at once. Silence does not, as a busy connection can hold up an answer: `refusal` asks again before anything is put in place.
    private func peek(_ p: PeerSpec, _ host: String) async -> String? {
        if let why = await whyStop(p) { return why }
        guard let w = words[p.id] else { return "The chat sharing agreement has changed. Try syncing again." }
        if w.why != nil || .now < w.until { return w.why }
        guard let previous = w.permission, renewing[p.id] == nil else { return nil }
        let job = Task { await self.confirm(p, host, macID: previous.macID, library: previous.library, previous: previous, isPeek: true) }
        renewing[p.id] = job
        defer { renewing[p.id] = nil }
        let now = await job.value
        return now.isSilent ? nil : now.why
    }
    private func peek(_ to: [(peer: PeerSpec, host: String)]) async -> String? {
        var last: String?
        for a in to { guard let why = await peek(a.peer, a.host) else { return nil }; last = why }
        return last
    }
    private func confirm(_ p: PeerSpec, _ host: String, macID: String, library: String?, previous: ChatPermission? = nil, isPeek: Bool = false) async -> Word {
        let t = Text.safe(p.title, max: 40), none = previous == nil ? "none were copied" : "the rest was not copied"
        let silent = "\(t) did not answer when it was asked whether its chats may be copied, so \(none). The next sync carries on from here."
        let turn = gone[p.id], deadline = ContinuousClock.now + .seconds(12)
        func refused(_ why: String) -> Word { Word(permission: nil, why: why, until: .now, isSilent: why == silent) }
        if ownID == nil { ownID = await MacProbe.thisMac() }
        guard let recipient = ownID?.uppercased(), let source = p.uuid?.uppercased(), source != recipient,
              UUID(uuidString: source) != nil, UUID(uuidString: recipient) != nil,
              let transport = link as? any ChatPermissionLink else { return refused(silent) }
        let me = await context.config.value.macID
        let q = Self.request("sync-permission", ["source": .string(source), "recipient": .string(recipient)],
                             Caller(agent: "agent-helper", pid: getpid(), proof: "process"), me)
        let reply = await steady(p, host) { h in await transport.confirmChats(h, q, timeout: Shell.remaining(12)) }
        let w: Word
        if let why = await whyStop(p) { w = refused(why) }
        else if gone[p.id] != turn || reply.timedOut || reply.status == 255 || reply.out.isEmpty || ContinuousClock.now >= deadline { w = refused(silent) }
        else if reply.ok, let a = Self.answer(reply, to: q), a.req == q.id, a.error == nil, a.outcome == .complete,
                let data = a.data, let yes = try? Wire.decode(ChatPermission.self, from: data),
                yes.source == source, yes.recipient == recipient, yes.macID == macID, yes.library == library,
                previous == nil || previous == yes, yes.stores.allSatisfy(Self.isPlainStore),
                yes.stores.contains(where: { ProviderSpec.storePrefixes.contains($0.kind) }) {
            w = Word(permission: yes, why: nil, until: .now + .seconds(pace * 5))
        } else { w = refused("\(t) does not share chats with this Mac or its choices have changed, so \(none). Check sharing on both Macs.") }
        if isPeek, w.isSilent { return w }          // the last yes has run out by now, so nothing goes on without a new one
        words[p.id] = w
        if w.permission != nil { try? await context.db.set("sync.agreed." + source, String(Date().timeIntervalSince1970)) }
        else { await disagree(source, isNo: !w.isSilent) }
        return w
    }
    private func hear(_ p: PeerSpec, _ host: String, _ said: FarFacts) async -> Word {
        let t = Text.safe(p.title, max: 40), why: String
        if let stop = await whyStop(p) { why = stop }
        else if case .got(let f) = said, f.chats == "ask" || f.chats == "on", f.unread.isEmpty {
            if ownID == nil { ownID = await MacProbe.thisMac() }
            if let me = ownID?.uppercased(), f.with?.contains(where: { $0.uppercased() == me }) == true {
                return await confirm(p, host, macID: f.macID, library: f.library)
            }
            why = "\(t) does not share chats with this Mac, so none were copied. Check sharing on both Macs."
        } else if case .silent = said { why = "\(t) did not answer, so no chats were copied." }
        else { why = "\(t) has not said that its chats may be copied, so none were copied. Check sharing there." }
        if let u = p.uuid { var isNo = true; if case .silent = said { isNo = false }; await disagree(u.uppercased(), isNo: isNo) }
        return Word(permission: nil, why: why, until: .now)
    }
    /// `isNo`: somebody said no, so its copies here may not be searched either. Silence is not a no.
    private func disagree(_ uuid: String, isNo: Bool = true) async { _ = try? await context.db.run("DELETE FROM kv WHERE k=?", [.text("sync.agreed." + uuid)]); if isNo { try? await SharedChats(context.db).forget(uuid) } }
    /// For this Mac's own chats, which go to a place that others read: at least one of the Macs that agreed must still do so.
    private func noRecipient(_ to: [(peer: PeerSpec, host: String)]) async -> String? {
        if to.isEmpty, let why = await whyStop(nil) { return why }
        var last: String?
        for a in to { guard let why = await refusal(a.peer, a.host) else { return nil }; last = why }
        return last ?? "No other Mac shares chats with this one now, so none were copied."
    }
    /// Asked again and again during a copy. nil: go on.
    private func whyStop(_ peer: PeerSpec?) async -> String? {
        guard !Task.isCancelled, await copiesChats() else { return "Copying chats was turned off, so the rest was not copied." }
        let c = await settled()
        guard c.syncEnabled, c.extraClaudeConfigDirs == copyingExtras, let root = copyingRoot, c.libraryRootID == root.id, c.roots.contains(root) else { return "The place for chats changed. The rest was not copied." }
        guard let peer else { return nil }
        let id = peer.id
        guard let p = c.peers.first(where: { $0.id == id }) else { return "\(Text.safe(id, max: 40)) was removed from the list, so its copy was stopped." }
        return p.syncChats && p.uuid != nil && p.uuid == peer.uuid && p.hosts == peer.hosts ? nil : "Copying chats from \(Text.safe(p.title, max: 40)) was turned off, so the rest was not copied."
    }
    private func lastCopied() async -> SharedFacts.Copied? {
        guard let s = (try? await context.db.get("sync.copied")) ?? nil else { return nil }; return try? Wire.decoder().decode(SharedFacts.Copied.self, from: Data(s.utf8))
    }

    // MARK: peers
    /// Asks every SSH name which Mac it leads to, then changes the list in one step. Another Mac's entry is never replaced.
    public func addPeer(_ p: PeerSpec, _ how: PeerAdd) async throws -> PeerCheck {
        try await prepare(); let none = how.replacing == nil ? "Nothing was added." : "Nothing was changed."
        var n = p; n.modelCode = nil; n.title = Text.safe(p.title, max: 40); n.hosts = p.hosts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !n.hosts.isEmpty, n.hosts.allSatisfy(Quote.isPlainHost) else { throw Failure(.usage, "Give at least one plain ssh name. \(none)") }
        var was: PeerSpec?
        if let old = how.replacing { was = await context.config.value.peers.first { $0.id == old }; guard was != nil else { throw Failure(.notFound, "That Mac is no longer on the list. \(none)") } }
        guard let own = await MacProbe.thisMac() else { throw Failure(.failed, "This Mac could not read its own hardware id, so it cannot tell Macs apart. \(none)", retry: "safe") }
        var whys: [String] = [], silent: [String] = [], found: MacProbe?, order: [String] = []
        for h in n.hosts {
            // Longer than usual, so there is time to allow the key in 1Password.
            let o = await link.open(h, timeout: 45); guard o.ok else { whys.append(Why.notReached(o, host: h)); silent.append(h); continue }
            guard let m = await MacProbe.ask(h, link) else { throw Failure(.usage, "\(h) is not a Mac, or did not say which one it is. \(none)") }
            if let f = found, f.uuid != m.uuid { throw Failure(.ambiguous, "\(order[0]) and \(h) are different Macs. Add them one at a time. \(none)") }
            found = m; order.append(h)
        }
        guard let found else { throw Failure(.peerDown, whys.joined(separator: " ") + " \(none)", fix: "Turn on Remote Login on that Mac and check ssh works in Terminal.", retry: "safe") }
        guard found.uuid != own else { throw Failure(.usage, "That is this Mac. \(none)") }
        let far = await readFacts(order[0])?.macID, c = await context.config.value
        if let w = was {
            let same = w.uuid.map { $0 == found.uuid } ?? (isKnown(w, by: order, far: far) || order.contains(where: w.hosts.contains) && !c.peers.contains { $0.id == far })
            guard same else { throw Failure(.ambiguous, "\(Text.safe(order[0], max: 40)) leads to \(quoted(found.name)), which is not the Mac on the list as \(quoted(w.title)). \(none)", fix: "Add it as another Mac.") }
        } else if let same = c.peers.first(where: { $0.uuid == found.uuid }) { was = same }        // the same Mac again, whatever it is called now
        if let w = was { n.id = w.id } else {
            // The id that Mac gives itself, or will once the app is there, so its chats always land in one folder.
            n.id = far ?? Text.slug(found.name); if n.id.isEmpty { n.id = "mac-" + Text.shortHash(found.uuid) }; if ["all", "me", "original"].contains(n.id) { n.id += "-" + Text.shortHash(found.uuid) }
            guard n.id != c.macID else { throw Failure(.ambiguous, "That Mac uses the same name as this one (\(n.id)). \(none)", fix: "Rename one of them first.") }
            if let e = c.peers.first(where: { $0.id == n.id }) {
                guard e.uuid == nil, isKnown(e, by: order, far: nil) else { throw Failure(.ambiguous, "Another Mac is on the list as \(n.id). \(none)", fix: "Give one of them another name in System Settings, General, Sharing, then add it.") }
                was = e
            }
        }
        guard how.accepts(uuid: found.uuid, isNew: was == nil) else {
            throw Failure(.ambiguous, "The Mac or the list changed during setup. Nothing was added.", fix: "Find the Mac again.")
        }
        if n.title.isEmpty { n.title = was?.title ?? found.name }; n.uuid = found.uuid; n.syncChats = how.chats ?? was?.syncChats ?? false
        if how.saves {
            let new = n, before = was, title = quoted(n.title)
            // Looked at again as it is saved: asking took a while, and the list may have changed.
            try await context.config.update { c in
                if let before { guard let i = c.peers.firstIndex(of: before) else { throw Failure(.failed, "\(title) was changed at the same moment. \(none)", retry: "safe") }; c.peers[i] = new }
                else { guard !c.peers.contains(where: { $0.id == new.id || $0.uuid == new.uuid }) else { throw Failure(.ambiguous, "Another Mac was added as \(new.id) at the same moment. \(none)") }; c.peers.append(new) }
            }
            routes[n.id] = .init(host: order[0], at: Date()); down[n.id] = nil; misses[n.id] = nil; homeTried[n.id] = Date(); if let far { farIDs[n.id] = far }
        }
        return PeerCheck(peer: n, isNew: was == nil, silent: silent)
    }
    /// For an entry from before hardware ids were kept: is this the Mac it has meant until now?
    private func isKnown(_ p: PeerSpec, by hosts: [String], far: String?) -> Bool {
        if let far, far == p.id || far == farIDs[p.id] { return true }
        if p.hosts.count == 1 { return hosts.contains(p.hosts[0]) }
        guard let used = state.perPeer.first(where: { $0.id == p.id })?.route else { return false }
        return p.hosts.contains(used) && hosts.contains(used)
    }
    /// Done once the list is saved. Nothing about it is kept but its chats in the library, and nothing that was still on its way is let in.
    public func removePeer(_ id: String) async throws {
        try await prepare()
        guard let p = await context.config.value.peers.first(where: { $0.id == id }) else { throw Failure(.notFound, "No Mac called \(Text.safe(id, max: 40)). Nothing was removed.") }
        try await remember([p]); try await context.config.update { c in c.peers.removeAll { $0.id == p.id } }
        drop(p.id); state.perPeer.removeAll { $0.id == p.id }; if let u = p.uuid { await disagree(u.uppercased()); await tail.forget(u) }
        do {
            try await context.db.run("DELETE FROM sync_snapshot WHERE peer=?", [.text(p.id)]); try await context.db.set("sync.status", String(decoding: try Wire.encoder().encode(state), as: UTF8.self))
        } catch { throw Failure(.failed, "\(quoted(p.title)) was removed. Its last reading could not be cleared.") }
    }
    /// Stops what is on its way to or from a Mac, and forgets the way there.
    private func drop(_ id: String) {
        gone[id, default: 0] += 1; words[id] = nil; renewing[id]?.cancel(); copying.removeValue(forKey: id)?.cancel(); opening.removeValue(forKey: id)?.cancel(); interested[id] = nil
        routes[id] = nil; down[id] = nil; misses[id] = nil; farIDs[id] = nil; homeTried[id] = nil; book.forget(id); online.remove(id); asleep.remove(id); pictures[id] = nil; olderBar[id] = nil
        needsSearch[id] = nil; written[id] = nil; unwritten[id] = nil
    }
    /// Which Mac it was, for when it is put back on the list. The list of changes shows no hardware ids.
    private func remember(_ gone: [PeerSpec]) async throws { for p in gone { if let u = p.uuid { try await context.db.set("sync.uuid." + p.id, u) } } }
    public func replacePeers(_ list: [PeerSpec]) async throws {
        try await prepare(); var ids: [String: String] = [:]
        guard Set(list.map(\.id)).count == list.count else { throw Failure(.usage, "One Mac is on the list twice. Nothing was changed.") }
        for p in list where p.uuid == nil { ids[p.id] = try await context.db.get("sync.uuid." + p.id) }
        let kept = ids, was = await context.config.value.peers; try await remember(was)
        await settle()          // the list may be taken back, and then the last reading must be there
        // An id is never taken for another Mac: with one that does not match, the Mac that answers is refused.
        let now = try await context.config.edit { c in let old = c.peers; c.peers = list.map { p in var p = p; p.uuid = p.uuid ?? old.first { $0.id == p.id }?.uuid ?? kept[p.id]; return p }; return c.peers }
        for p in was where now.first(where: { $0.id == p.id }).map({ $0.hosts != p.hosts || $0.uuid != p.uuid }) ?? true { drop(p.id) }
    }
    /// Between a change and the moment it is kept or taken back, nothing here acts on it.
    private var unsettled: Set<String> = []
    public func settling(_ change: String, _ on: Bool) { if on { unsettled.insert(change) } else { unsettled.remove(change); if unsettled.isEmpty { Task { await self.tellChanges() } } } }
    private func settled() async -> Config {
        while true {
            while !unsettled.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            let c = await context.config.value; if unsettled.isEmpty || Task.isCancelled { return c }
        }
    }
    public func forgetRemoved() async throws {
        try await prepare(); let ids = Set(await context.config.value.peers.map(\.id))
        for r in try await context.db.run("SELECT peer FROM sync_snapshot") { if let p = r["peer"]?.string, !ids.contains(p) { try await context.db.run("DELETE FROM sync_snapshot WHERE peer=?", [.text(p)]) } }
        state.perPeer.removeAll { !ids.contains($0.id) }; try await context.db.set("sync.status", String(decoding: try Wire.encoder().encode(state), as: UTF8.self))
    }
    func peer(_ id: String) async throws -> PeerSpec {
        let all = await context.config.value.peers
        // An id is certain, then the name that Mac gives itself. A title or an SSH name only counts when it is one Mac's.
        if let p = all.first(where: { $0.id == id }) ?? all.first(where: { farIDs[$0.id] == id }) { return p }
        let named = all.filter { $0.title.lowercased() == id.lowercased() || $0.hosts.contains(id) }; if named.count == 1 { return named[0] }
        if named.count > 1 { throw Failure(.ambiguous, "More than one Mac is called \(Text.safe(id, max: 40)). Nothing was sent.", fix: "Use its id: \(named.map(\.id).joined(separator: ", ")).") }
        throw Failure(.notFound, "No Mac called \(Text.safe(id, max: 40)). Nothing was sent.", fix: all.isEmpty ? "Add a Mac in the main window → Macs → Mac Group Settings." : "Use one of: \(all.map(\.id).joined(separator: ", ")).")
    }

    /// A way this Mac's entry still has: one of its SSH names, or Tailscale or a cable over one of them.
    func isWay(_ host: String, _ p: PeerSpec) -> Bool { p.hosts.contains(OtherWay.over(host) ?? host) }
    func went(_ id: String, _ host: String) { routes[id] = .init(host: host, at: Date(), since: routes[id].flatMap { $0.host == host ? $0.since : nil } ?? Date()); lookFurther(id) }
    /// Over Tailscale the way at home is tried again after ten minutes, or after two when Tailscale itself speaks to that Mac at a home address.
    private func isHomeDue(_ p: PeerSpec) async -> Bool {
        guard let r = routes[p.id], TailWay(r.host) != nil else { return false }
        let tried = homeTried[p.id].map { Date().timeIntervalSince($0) } ?? .infinity; if tried >= 600 { return true }; guard tried >= 120 else { return false }
        return await tail.node(p)?.direct.map { a in !TailWay.isTailnet(a) && Discovery.interfacePrefixes().contains(a.split(separator: ".").prefix(3).joined(separator: ".")) } ?? false
    }
    func way(_ id: String) -> MacWay? { routes[id].map { .init(TailWay($0.host) == nil ? .home : .tailscale, since: $0.since) } }

    private struct Found: Sendable { var host: String?, whys: [String] = [], wait = 0.0 }
    /// One after another, never two at once.
    private func first(of hosts: [String], _ p: PeerSpec, timeout: TimeInterval) async -> Found {
        var f = Found()
        for h in hosts {
            let left = Shell.remaining(timeout)
            guard !Task.isCancelled, left > 0 else { return f }
            let r = await link.open(h, timeout: left), way = TailWay(h)
            guard !Task.isCancelled, Shell.remaining(timeout) > 0 else { return f }
            if r.ok { if let why = await wrong(p, h) { if let way { await tail.refuse(p, address: way.address) } else { f.whys.append(why) }; continue }; if let way { await tail.accept(p, address: way.address) }; f.host = h; return f }
            // Tailscale is only the second way. What a person can do something about is said, not that both are silent.
            if let way { await tail.refuse(p, address: way.address); let e = r.err.lowercased(), refused = e.contains("permission denied"); if refused { f.wait = 900 }; if refused || e.contains("identification has changed") { f.whys.append(Why.notReached(r, host: h)) } } else if CableWay(h) == nil { f.whys.append(Why.notReached(r, host: h)) }
            if Why.needsApproval(r) { f.wait = 900; if way != nil { f.whys.append(Why.notReached(r, host: h)) } }
            if way != nil, f.wait > 0 { return f }          // the right Mac by its known identity, and it wants the key: another address would only ask again
        }
        return f
    }
    private func isAnswering(_ p: PeerSpec) async -> Bool { for h in p.hosts { if await link.isAnswering(h) { return true } }; return false }
    private func alternatives(_ p: PeerSpec, except last: String?) async -> [String] {
        guard let host = p.hosts.first, Quote.isPlainHost(host) else { return [] }
        return await tail.ways(p).compactMap { TailWay(address: $0.address, over: host)?.host }.filter { $0 != last }
    }
    /// Tailscale once home has given up after all. nil: home got through, or its key was not approved.
    private func after(_ home: Task<Found, Never>, _ p: PeerSpec, _ last: String?, _ timeout: TimeInterval) async -> Found? {
        let h = await home.value; guard h.host == nil, h.wait == 0, !Task.isCancelled else { return nil }
        return await first(of: await alternatives(p, except: last), p, timeout: timeout)
    }
    /// Home first. When it has not answered after a moment, or does not, Tailscale is tried too, and the first that leads to the right Mac counts.
    private func find(_ p: PeerSpec, last: String?, timeout: TimeInterval) async throws -> String {
        var whys: [String] = [], wait = 0.0, isHomeDone = false, isOverDone = false
        // A home name that worked last goes first among the others, so the clock runs for it too.
        let isHome = last.map { TailWay($0) == nil } ?? false
        if let last, !isHome { let f = await first(of: [last], p, timeout: timeout); try Task.checkCancellation(); if let h = f.host { return h }; whys = f.whys; wait = f.wait }
        let known = isHome ? knownOrder(p) : await order(p).map(\.host), homes = (isHome ? [last!] : []) + known.filter { $0 != last }; homeTried[p.id] = Date()
        let (said, tell) = AsyncStream<(isHome: Bool, found: Found)?>.makeStream()
        let home = Task { let f = await self.first(of: homes, p, timeout: timeout); tell.yield((true, f)); return f }
        let clock = Task { [lead] in
            do {
                try await Task.sleep(for: .seconds(Shell.remaining(lead)))
                if Shell.remaining(1) > 0 { tell.yield(nil) }
                if let end = Shell.deadline {
                    try await Task.sleep(until: end, clock: .continuous)
                    tell.finish()
                }
            } catch { return }
        }
        var over: Task<Void, Never>?; defer { home.cancel(); clock.cancel(); over?.cancel(); tell.finish() }
        return try await withTaskCancellationHandler {
            for await s in said {
                try Task.checkCancellation()
                guard Shell.remaining(timeout) > 0 else { break }
                if let s { if let h = s.found.host { return h }; whys += s.found.whys; wait = max(wait, s.found.wait); if s.isHome { isHomeDone = true } else { isOverDone = true } }
                if over == nil {
                    let wait = wait, isHomeDone = isHomeDone
                    over = Task {
                        var ways: [String] = []; if wait == 0 { ways = await self.alternatives(p, except: last) }
                        // A home that answers but has not let us in yet waits for its key to be approved. It would only be asked for twice.
                        if !ways.isEmpty, !isHomeDone, await self.isAnswering(p) { ways = []; if let f = await self.after(home, p, last, timeout) { tell.yield((false, f)); return } }
                        let f = ways.isEmpty || Task.isCancelled ? Found() : await self.first(of: ways, p, timeout: timeout); tell.yield((false, f))
                    }
                }
                if isHomeDone, isOverDone { break }
            }
            try Task.checkCancellation(); throw Unreached(why: whys.joined(separator: " "), wait: wait)
        } onCancel: { tell.finish(); home.cancel() }
    }
    /// The first host that answers and is the right Mac, starting with the last good one. Only one attempt per Mac at a time.
    func reach(_ p: PeerSpec, timeout: TimeInterval, evenIfDown: Bool, forWord: Bool = false) async throws -> String {
        let turn = gone[p.id]
        // A Mac that is asleep, or a key waiting for approval, is not asked again on every tick.
        if !evenIfDown, let d = down[p.id], d.until > Date() { throw Failure(.peerDown, d.why, retry: "safe") }
        if let r = routes[p.id], isWay(r.host, p), Date().timeIntervalSince(r.at) < 20 { return r.host }
        let isDue = await isHomeDue(p); try stillListed(p, turn); try Task.checkCancellation()
        guard Shell.remaining(timeout) > 0 else { throw CancellationError() }
        if let t = opening[p.id] {
            let end = openingEnds[p.id]
            do { return try await joined(p.id, t) } catch {
                // Cut short by the few seconds of a live question. Whoever has longer looks again, and is not told that nothing answered.
                if let end, end <= .now + .milliseconds(50), !Task.isCancelled, Shell.remaining(timeout) > 0 {
                    try stillListed(p, turn); if opening[p.id] == t { opening[p.id] = nil; interested[p.id] = nil }
                    return try await reach(p, timeout: timeout, evenIfDown: evenIfDown, forWord: forWord)
                }
                if let u = error as? Unreached { throw Failure(.peerDown, u.why, retry: "safe") }; throw error
            }
        }
        let last = isDue ? nil : routes[p.id].flatMap { isWay($0.host, p) && Date().timeIntervalSince($0.at) < 600 ? $0.host : nil }      // after that, try LAN first again
        let began = Date(), t = Task { () throws -> String in try await self.find(p, last: last, timeout: timeout) }
        opening[p.id] = t; openingEnds[p.id] = Shell.deadline; interested[p.id] = []
        defer { if opening[p.id] == t { opening[p.id] = nil; interested[p.id] = nil } }
        do {
            let h = try await joined(p.id, t)
            try stillListed(p, turn); guard opening[p.id] == t, !t.isCancelled else { throw CancellationError() }
            went(p.id, h); down[p.id] = nil; misses[p.id] = nil; return h
        } catch let u as Unreached {
            try stillListed(p, turn)
            if forWord || opening[p.id] != t || t.isCancelled { throw Failure(.peerDown, u.why, retry: "safe") }
            // Whoever looks live has short pauses of its own. A key awaiting approval still gets the full pause.
            if Shell.deadline != nil, u.wait == 0 { throw Failure(.peerDown, "No live connection to that Mac.", retry: "safe") }
            if let r = routes[p.id], r.at > began { return r.host }          // it answered meanwhile, over the connection that was open
            // A short break must not hide a Mac, or a question on it, for long: a few quick tries, then every 5 minutes. Asking by hand always tries at once.
            let n = (misses[p.id] ?? 0) + 1; misses[p.id] = n; let wait = max(u.wait, asleep.contains(p.id) ? Self.restFor : Self.pauses[min(n, Self.pauses.count) - 1])
            down[p.id] = (Date().addingTimeInterval(wait), u.why); routes[p.id] = nil; throw Failure(.peerDown, u.why, retry: "safe")
        } catch { try stillListed(p, turn); throw error }
    }
    /// For a speed test: the host that answers now and is the right Mac.
    func way(to id: String) async throws -> (title: String, host: String, link: PeerTransport) { try await prepare(); let p = try await peer(id); return (p.title, try await reach(p, timeout: 8, evenIfDown: true), link) }
    private func stillListed(_ p: PeerSpec, _ turn: Int?) throws { guard gone[p.id] == turn else { throw Failure(.notFound, "\(quoted(p.title)) was removed from the list.") } }
    /// An address can lead to another Mac after a network change or a typing mistake. nil: it is the right one. Nothing is sent before this is known.
    func wrong(_ p: PeerSpec, _ host: String) async -> String? {
        let h = TailWay.label(host)
        guard let m = await MacProbe.ask(host, link) else { return "\(h) answered, but did not say which Mac it is." }
        if let u = p.uuid { return u == m.uuid ? nil : "\(h) leads to \(quoted(m.name)), not \(quoted(p.title)). It was not used." }
        guard isKnown(p, by: [host], far: await readFacts(host)?.macID) else { return "\(h) leads to \(quoted(m.name)). Edit \(quoted(p.title)) in the main window → Macs → Mac Group Settings, and save it once, to confirm it is that Mac." }
        _ = try? await context.config.update { c in if let i = c.peers.firstIndex(where: { $0.id == p.id && $0.uuid == nil }), !c.peers.contains(where: { $0.uuid == m.uuid }) { c.peers[i].uuid = m.uuid } }
        return nil
    }
    private nonisolated func quoted(_ s: String) -> String { "“\(Text.safe(s, max: 30))”" }
    /// Forget which routes work, for example after the network changed.
    func dropRoutes() { routes = [:]; down = [:]; misses = [:]; homeTried = [:] }
    /// Seconds until it is tried again by itself.
    func noAnswer(_ id: String) -> String? { down[id].flatMap { $0.until > Date() && !$0.why.isEmpty ? $0.why : nil } }
    func pause(_ id: String) -> TimeInterval? { down[id].map { $0.until.timeIntervalSinceNow } }
    static let pauses: [TimeInterval] = [15, 15, 30, 30, 60, 120, 300]
    private(set) var asleep: Set<String> = []; static let restFor: TimeInterval = 900      // Macs that said they sleep. One of these is tried once in a while, in case its word of the wake was lost
    public func moved() async {
        dropRoutes(); book.forgetOrder()
        for t in opening.values { t.cancel() }
        opening = [:]; interested = [:]
        await tail.forget(); await link.forget()
    }
    /// A Mac that comes back on the tailnet is asked again at once, not when its pause is over.
    public func tailnet(fresh: Bool) async -> Tailnet? {
        // Asking Tailscale starts its command, on a Mac with its app 50 ms of processor time. While every Mac is reached at home or asleep, its list of who is on helps nobody.
        let peers = await context.config.value.peers, still = peers.allSatisfy { p in asleep.contains(p.id) || down[p.id] == nil && routes[p.id].map { TailWay($0.host) == nil } == true }
        let r = await tail.reading(fresh: fresh, still: still); var on: Set<String> = []
        for p in peers { if await tail.node(p)?.online == true { on.insert(p.id) } }
        for id in on.subtracting(online) where !asleep.contains(id) && down[id].map({ $0.until.timeIntervalSinceNow <= Self.pauses.last! }) == true { down[id] = nil; misses[id] = nil }
        online = on; return r.tailnet
    }
    public func rest(_ id: String, _ resting: Bool) async {
        routes[id] = nil
        if resting { asleep.insert(id); down[id] = (Date().addingTimeInterval(Self.restFor), "") }
        else { asleep.remove(id); down[id] = nil; misses[id] = nil }
    }

    public func tell(_ w: LifeWord, within seconds: Double) async -> Set<String> {
        guard seconds > 0, !Task.isCancelled else { return [] }
        if w.state != .here { Task { await self.settle() } }          // this Mac leaves. A save that takes longer goes on until it sleeps
        // Leave time to hand the answers back before macOS stops waiting.
        let end = ContinuousClock.now + .seconds(seconds - min(0.02, seconds / 10))
        let (answers, got) = AsyncStream<String>.makeStream()
        let limit = Task { try? await ContinuousClock().sleep(until: end, tolerance: .zero); got.finish() }
        let work = Task {
            defer { got.finish() }
            if ownID == nil { ownID = await MacProbe.thisMac() }
            guard let ownID, !Task.isCancelled else { return }
            var word = w; word.uuid = ownID
            let c = await context.config.value, args = word.args
            let me = c.macID, peers = c.peers.filter { p in p.uuid != nil && down[p.id].map { $0.until <= Date() } ?? true }
            await withTaskGroup(of: Void.self) { group in
                for p in peers { group.addTask {
                    if await self.tell(p, args, me, until: end) { got.yield(p.id) }
                } }
            }
        }
        // A stuck connection can keep the group alive past the last word.
        defer { limit.cancel(); work.cancel() }
        var took: Set<String> = []
        for await id in answers { took.insert(id) }
        return took
    }
    private func tell(_ p: PeerSpec, _ args: [String: JSONValue], _ me: String, until end: ContinuousClock.Instant) async -> Bool {
        func left() -> Double { ContinuousClock.now.duration(to: end) / .seconds(1) }
        guard let uuid = p.uuid, !Task.isCancelled, left() > 0 else { return false }
        let q = Self.request("peer-word", args, .init(agent: "agent-helper", pid: getpid(), proof: "process"), me)
        guard let d = try? Wire.encoder().encode(q) else { return false }
        let body = String(decoding: d, as: UTF8.self) + "\n"
        func took(_ r: LinkReply) -> Bool { guard let a = Self.answer(r, to: q) else { return false }; return a.error == nil }
        if let route = routes[p.id], isWay(route.host, p) {
            let r = await ask(only: uuid, p.id, me, input: body, timeout: left()) { await self.link.runIfOpen(route.host, $0, input: $1, timeout: $2) }
            guard r.status == 255, !r.timedOut else { return took(r) }
            if routes[p.id]?.at == route.at { routes[p.id] = nil }
        }
        guard !Task.isCancelled, left() > 0, let host = try? await reach(p, timeout: left(), evenIfDown: false, forWord: true),
              !Task.isCancelled, left() > 0 else { return false }
        let r = await ask(only: uuid, p.id, me, input: body, timeout: left()) { await self.link.runIfOpen(host, $0, input: $1, timeout: $2) }
        guard r.status == 255, !r.timedOut, !Task.isCancelled, left() > 0 else { return took(r) }
        return took(await ask(only: uuid, p.id, me, input: body, timeout: left()) { await self.link.run(host, $0, input: $1, timeout: $2) })
    }
    private struct Unreached: Error { var why: String; var wait: TimeInterval }

    // MARK: call
    /// Where the command nearly always is. This goes over every minute, so it is short; only when it finds nothing is the longer one below sent.
    static let nearScript = PeerScripts.near
    /// ssh gives no login PATH, so MacAgentHelper is started by its full path. 97 is our own "it is not there".
    /// Macs are updated one at a time, so the earlier names of the command and of the app are tried after the present ones.
    static let agentbarScript = PeerScripts.agentbar
    /// Which Mac it is, is asked of its MacAgentHelper: that takes nothing, and the shell needs two programs and most of the time of the whole round for it (`onlyOn`).
    /// Macs are updated one at a time. An older MacAgentHelper does not know the question and refuses it before it reads or does anything, so it is asked the earlier way, and
    /// tried again after an hour. 96, or no answer: another Mac, or none.
    private func ask(only uuid: String, _ id: String, _ me: String, input: String, timeout: TimeInterval, _ send: ([String], String, TimeInterval) async -> LinkReply) async -> LinkReply {
        let end = ContinuousClock.now + .seconds(timeout)
        func left() -> Double { ContinuousClock.now.duration(to: end) / .seconds(1) }
        if olderBar[id].map({ $0 <= .now }) ?? true {
            let near = needsSearch[id].map({ $0 <= .now }) ?? true, turn = gone[id]
            func ask(_ isNear: Bool, _ seconds: Double) async -> LinkReply { await send(PeerScripts.call(only: uuid, me: me, near: isNear), input, seconds) }
            var r = await ask(near, timeout)
            if near, r.status == 97, !r.timedOut, gone[id] == turn {
                needsSearch[id] = .now + .seconds(3600)
                let rest = left(); guard rest > 0 else { return r }; r = await ask(false, rest)
            }
            guard Self.isUnknownOption(r), left() > 0 else { if r.ok { olderBar[id] = nil }; return r }
            olderBar[id] = .now + .seconds(3600)
        }
        return await send(PeerScripts.call(on: uuid, me: me), input, left())
    }
    private static func isUnknownOption(_ r: LinkReply) -> Bool {
        guard !r.timedOut, r.status == ErrorCode.usage.exit, let s = r.out.firstIndex(of: "{"), let a = try? Wire.decoder().decode(Answer.self, from: Data(r.out[s...].utf8)) else { return false }
        return a.req == "local" && a.error?.code == .usage
    }
    static let reads: Set<String> = Verbs.syncReads

    public func call(peer id: String, verb: String, args: [String: JSONValue], caller: Caller, timeout: TimeInterval) async throws -> Answer {
        try await prepare()
        // What the helper fetches by itself waits like any other round, and so does a question to all Macs at once: one that is asleep must not hold up
        // every answer for four seconds. A question somebody asked about one Mac always tries.
        let byItself = Verbs.byItself.contains(verb) && caller.agent == "agent-helper" && caller.pid == getpid() && args["now"]?.bool != true
        return try await call(try await peer(id), verb, args, caller, timeout: timeout, evenIfDown: !byItself)
    }
    private func call(_ p: PeerSpec, _ verb: String, _ args: [String: JSONValue], _ caller: Caller, timeout: TimeInterval, evenIfDown: Bool, until end: ContinuousClock.Instant? = nil) async throws -> Answer {
        let me = await context.config.value.macID
        guard end != nil, !evenIfDown else { return try await callAnew(p, verb, args, caller, me, timeout: timeout, evenIfDown: evenIfDown, until: end) }
        let open = Task<Answer?, Error> { await self.again(p, verb, args, caller, me, timeout: timeout) }, began = Date()
        if let said = try await Self.first(open, or: min(quick, timeout / 2)) {
            if let said { return said }; return try await callAnew(p, verb, args, caller, me, timeout: timeout, evenIfDown: evenIfDown, until: end)
        }
        // Nothing yet. The connection may be dead, or that Mac is only very busy. So it is asked the whole way too, and the first real answer counts.
        let (answers, got) = AsyncStream<Result<Answer, Error>?>.makeStream(), left = max(2, timeout - Date().timeIntervalSince(began))
        let anew = Task { do { got.yield(.success(try await self.callAnew(p, verb, args, caller, me, timeout: left, evenIfDown: evenIfDown, until: end))) } catch { got.yield(.failure(error)) } }; defer { anew.cancel() }
        Task { got.yield(try? await open.value.map { .success($0) }) }
        var ended = 0, why: Error = CancellationError()
        for await a in answers { ended += 1; switch a { case .success(let a): return a; case .failure(let e): why = e; case nil: break }; if ended == 2 { break } }
        throw why
    }
    private func callAnew(_ p: PeerSpec, _ verb: String, _ args: [String: JSONValue], _ caller: Caller, _ me: String, timeout: TimeInterval, evenIfDown: Bool, until end: ContinuousClock.Instant?, isSecond: Bool = false) async throws -> Answer {
        let started = Date(), hop = book.hops[p.id]
        try Task.checkCancellation()
        let host = try await reach(p, timeout: Shell.remaining(max(5, min(timeout, 10))), evenIfDown: evenIfDown)
        // Getting through took so long that whoever asked has had their reply. That Mac is not started on something nobody waits for.
        if let end, Task.isCancelled || ContinuousClock.now >= end { throw Failure(.peerDown, "\(p.title) did not answer in time.", retry: "safe") }
        let request = Self.request(verb, args, caller, me), body = String(decoding: try Wire.encoder().encode(request), as: UTF8.self) + "\n"
        let left = Shell.remaining(max(2, timeout - Date().timeIntervalSince(started))), read = Self.reads.contains(verb)
        guard left > 0 else { throw CancellationError() }
        // A question can wait for hours. It ends with whoever asked it.
        let command = PeerScripts.call(me: me), link = link
        let r = read ? await cuttable(p.id) { await link.run(host, command, input: body, timeout: left) } : await link.run(host, command, input: body, timeout: left)
        if let answer = Self.answer(r, to: request) { return answer }
        if read, Task.isCancelled, Shell.deadline.map({ ContinuousClock.now < $0 }) ?? true { throw CancellationError() }       // the caller went, which says nothing about that Mac
        // The cable it went over was taken out. A question is asked again over the next way, and only once. An act may have happened, so that is for whoever asked.
        if read, !isSecond, book.hops[p.id] != hop, case let rest = Shell.remaining(timeout - Date().timeIntervalSince(started)), rest > 1 { return try await callAnew(p, verb, args, caller, me, timeout: rest, evenIfDown: true, until: end, isSecond: true) }
        if r.status == 97, !r.timedOut { throw Failure(.appDown, "Mac Agent Helper is not installed on \(p.title). Nothing was done there.", fix: "Install Mac Agent Helper on \(p.title).") }
        if r.timedOut || r.status == 255, routes[p.id]?.host == host { routes[p.id] = nil }
        if read { throw Failure(.peerDown, "\(p.title) gave no usable answer.", fix: "Check that Mac Agent Helper is running there and is the same version, then ask again.", retry: "safe") }
        throw Failure(.unconfirmed, "\(p.title) was asked to do this but did not confirm it. It may or may not have happened.", fix: args["request_id"]?.string.map { "MacAgentHelper show request \($0)" } ?? "MacAgentHelper show macs --on \(p.id)", retry: "look_up_first")
    }

    /// One program on that Mac that writes a line for each reading, over one connection, until this is cancelled. It says first that it is the right Mac.
    public func follow(peer id: String, after: Double?, take: @escaping @Sendable (LiveWindow) async -> Void) async throws { try await follow(peer: id, after: after, look: { [] }, take: take) }
    public func follow(peer id: String, after: Double?, look: @escaping @Sendable () async -> LiveLook, take: @escaping @Sendable (LiveWindow) async -> Void) async throws {
        try await prepare()
        let p = try await peer(id), me = await context.config.value.macID, turn = gone[p.id]
        // Somebody looks now, so an ordinary pause is not waited for. One that sleeps, or waits for its key to be approved, is left alone.
        if let d = down[p.id], d.until > Date(), asleep.contains(p.id) || d.until.timeIntervalSinceNow > Self.pauses.last! { throw Failure(.peerDown, d.why, retry: "safe") }
        // Long enough to give up on an old connection that died, and for a person to allow the use of a key.
        let end = min(Shell.deadline ?? .now + .seconds(30), .now + .seconds(30)), host: String
        do { host = try await Shell.$deadline.withValue(end) { try await reach(p, timeout: 30, evenIfDown: true) } }
        catch var f as Failure where f.code == .peerDown && end <= .now {
            // It is there, but did not let us in for all that time. Most likely it waits for its key to be allowed, and each new try would ask the person again.
            if await isAnswering(p) { f.retryAfter = 60 }
            throw f
        }
        let command = PeerScripts.following(on: p.uuid, me: me, after: after)
        try Task.checkCancellation(); try stillListed(p, turn)
        guard let s = await link.long(host, command) else { throw Failure(.peerDown, "No live connection to that Mac.", retry: "safe") }
        let line = LiveLink(silence: 6)
        try await withTaskCancellationHandler {
            try line.start(s)
            // What somebody here looks at goes over the same line. An older version there reads the word and does nothing with it.
            var asked = await look(); if !asked.isEmpty { line.say(LiveWord.line(asked)) }
            for await d in line.lines {
                try Task.checkCancellation(); try stillListed(p, turn)
                guard d.count <= LiveWindow.maxBytes + 1024, let w = try? Wire.decoder().decode(LiveWindow.self, from: d), w.isSound else {
                    let said = try? Wire.decoder().decode(Answer.self, from: d)
                    line.stop(); throw said?.error.map { var f = Failure(.peerDown, "That Mac could not give live readings.", fix: "Check both Macs have the latest helper.", retry: "safe"); f.retryAfter = $0.code == .usage ? 60 : $0.retryAfter; return f } ?? Failure(.failed, "Unexpected live readings.")
                }
                line.expect(within: Double(w.every * 2 + 3)); await take(w)
                let wants = await look(); if !wants.isEmpty || !asked.isEmpty { line.say(LiveWord.line(wants)); asked = wants }
            }
        } onCancel: { line.stop() }
        try Task.checkCancellation()
        let code = line.status; if code == nil || code == 255 || code == 96 { routes[p.id] = nil }          // no connection, or another Mac now
        if code == 97 { var f = Failure(.appDown, "Mac Agent Helper is not installed on \(p.title).", fix: "Install Mac Agent Helper on \(p.title).", retry: "safe"); f.retryAfter = 60; throw f }
        throw Failure(.peerDown, "No live connection to that Mac.", retry: "safe")
    }

    private static func request(_ verb: String, _ args: [String: JSONValue], _ caller: Caller, _ me: String) -> Request {
        var who = caller; who.viaPeer = me; var a = args; a["on"] = nil          // forwarded once, never again
        return Request(id: "r_" + UUID().uuidString.lowercased(), verb: verb, args: a, caller: who)          // the full length, so that two requests never share an id
    }
    private static func answer(_ r: LinkReply, to q: Request) -> Answer? {
        guard let s = r.out.firstIndex(of: "{"), case let d = Data(r.out[s...].utf8), !JSONDepth.isTooDeep(d, limit: JSONDepth.value), let a = try? Wire.decoder().decode(Answer.self, from: d), isReply(a, to: q) else { return nil }; return a.bounded
    }
    /// The round of every minute, to a Mac that answered lately: one command over the open connection in place of four. It makes sure of the Mac before it runs anything.
    /// nil: go the whole way. Only for reading, because it may then be asked twice.
    private func again(_ p: PeerSpec, _ verb: String, _ args: [String: JSONValue], _ caller: Caller, _ me: String, timeout: TimeInterval) async -> Answer? {
        guard Self.reads.contains(verb), let uuid = p.uuid, opening[p.id] == nil, let r = routes[p.id], isWay(r.host, p), (20..<600).contains(Date().timeIntervalSince(r.at)), await !isHomeDue(p) else { return nil }
        let q = Self.request(verb, args, caller, me), turn = gone[p.id]; guard let d = try? Wire.encoder().encode(q) else { return nil }
        let x = await ask(only: uuid, p.id, me, input: String(decoding: d, as: UTF8.self) + "\n", timeout: timeout) { await self.link.runIfOpen(r.host, $0, input: $1, timeout: $2) }
        guard let a = Self.answer(x, to: q), gone[p.id] == turn else { return nil }
        // It may have been given up meanwhile, because it was slow.
        if routes[p.id].map({ $0.host == r.host }) ?? true { went(p.id, r.host); down[p.id] = nil; misses[p.id] = nil }; return a
    }
    // For tests: as if the last answer were this old.
    func age(_ id: String, by s: Double) { routes[id]?.at -= s; written[id]? -= s }

    /// An act keeps the id it started with. "local" is the far command refusing before it asked its helper.
    static func isReply(_ a: Answer, to r: Request) -> Bool {
        a.schema == Wire.schema && (a.req == r.id || a.req == r.args["request_id"]?.string || a.req == "local" && a.error != nil)
    }

    // MARK: snapshots
    public func snapshots(live: Bool, deadline: TimeInterval) async -> [MacSnapshot] {
        await collect(live: live, excluding: [], deadline: deadline, early: nil).map(\.mac)
    }
    public func round(excluding: Set<PeerSpec>, deadline: TimeInterval, early: @escaping @Sendable (PeerArrival) async -> Void) async -> [PeerArrival] {
        await collect(live: true, excluding: excluding, deadline: deadline, early: early)
    }
    private func collect(live: Bool, excluding: Set<PeerSpec>, deadline: TimeInterval, early: (@Sendable (PeerArrival) async -> Void)?) async -> [PeerArrival] {
        do { try await prepare() } catch { return [] }
        let peers = await context.config.value.peers.filter { !excluding.contains($0) }
        let all = await withTaskGroup(of: (Int, PeerArrival).self) { g in
            for (i, p) in peers.enumerated() { g.addTask {
                guard live else { return (i, PeerArrival(await self.kept(p, why: "Not asked just now."))) }
                do { return (i, PeerArrival(try await self.freshSnapshot(p, timeout: deadline, evenIfDown: false))) }
                catch { return (i, PeerArrival(await self.kept(p, why: (error as? Failure)?.message ?? "\(p.title) did not answer."))) }
            } }
            var o: [(Int, PeerArrival)] = []
            for await x in g {
                o.append(x)
                if o.count < peers.count, x.1.mac.state == .live, let early,
                   await context.config.value.peers.contains(peers[x.0]) { await early(x.1) }
            }
            return o.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let listed = Set(await context.config.value.peers.map(\.id))
        return all.filter { listed.contains($0.mac.id) }
    }
    public func snapshot(of id: String, deadline: TimeInterval) async -> MacSnapshot? {
        do { try await prepare() } catch { return nil }
        guard let p = await context.config.value.peers.first(where: { $0.id == id }) else { return nil }
        do { return try await freshSnapshot(p, timeout: deadline, evenIfDown: true) } catch { return await kept(p, why: (error as? Failure)?.message ?? "\(p.title) did not answer.") }
    }
    private struct Picture: Sendable { var answer: Answer, snapshot: MacSnapshot? = nil, isCalm = false }
    private func freshSnapshot(_ p: PeerSpec, timeout: TimeInterval, evenIfDown: Bool) async throws -> MacSnapshot {
        let turn = gone[p.id]
        let caller = Caller(agent: "agent-helper", pid: getpid(), proof: "process")
        let had = pictures[p.id]; var args: [String: JSONValue] = ["scope": "me", "small": true, "moved": true]; if let had { args["have"] = .string(had.mark) }
        let asks = args, end = ContinuousClock.now + .seconds(timeout), work = Task { () throws -> Picture in
            let a = try await self.call(p, "snapshot", asks, caller, timeout: timeout, evenIfDown: evenIfDown, until: end)
            guard let d = a.data, SameReply.isMoved(d) || SmallReply.isPacked(d) else { return Picture(answer: a) }
            // What was packed is held to the same limits as any answer: how deep it goes, and how large a figure may be.
            if let whole = SameReply.unpack(d, before: had), !JSONDepth.isTooDeep(whole.data, limit: JSONDepth.value) {
                let s: MacSnapshot?
                if SameReply.isOrdinary(whole.data) { s = try? Wire.decoder().decode(MacSnapshot.self, from: whole.data) }
                else {
                    var b = a; b.data = try? Wire.decoder().decode(JSONValue.self, from: whole.data)
                    s = b.bounded.data.flatMap { try? Wire.decode(MacSnapshot.self, from: $0) }
                }
                if let s { await self.keep((whole.mark, whole.data), of: p.id, turn); return Picture(answer: a, snapshot: s, isCalm: whole.isCalm) }
            }
            // What came cannot be put together again, so it is asked for whole.
            await self.keep(nil, of: p.id, turn)
            return Picture(answer: try await self.call(p, "snapshot", ["scope": "me"], caller, timeout: max(1, ContinuousClock.now.duration(to: end) / .seconds(1)), evenIfDown: evenIfDown, until: end))
        }
        defer { work.cancel() }
        // Opening a connection may go on past the deadline (a key being approved). The caller still gets its reply in time.
        guard let got = try await Self.first(work, or: timeout) else { throw Failure(.peerDown, "\(p.title) did not answer in time.", retry: "safe") }
        if let e = got.answer.error { throw e }
        guard var s = got.snapshot ?? got.answer.data.flatMap({ try? Wire.decode(MacSnapshot.self, from: $0) }) else { throw Failure(.failed, "\(p.title) runs a version of Mac Agent Helper this Mac cannot read.") }
        // With its helper down, MacAgentHelper answers from the last recording and says so. That is no reply. One old account reading is not a reason to refuse the rest.
        guard s.state == .live else { throw Failure(.peerDown, "The helper on \(p.title) is not answering.", retry: "safe") }
        try stillListed(p, turn); let far = s.id; farIDs[p.id] = far
        if let u = p.uuid { await tail.learn(u, s.tailnet?.node); try stillListed(p, turn) }
        let now = Date(); s.takenAt = min(s.takenAt, now)          // with a clock that is ahead over there it would stand as the newest for good
        s.way = way(p.id); s.id = p.id; s.title = p.title; s.state = .live; s.why = nil          // one id per Mac here, the one the owner's list uses
        for i in s.accounts.indices { s.accounts[i].signedInOn = s.accounts[i].signedInOn.map { $0 == far ? p.id : $0 } }
        for i in s.needs.indices where s.needs[i].mac == far { s.needs[i].mac = p.id }
        var stored = s; stored.way = nil; stored.blocked = nil          // the notes agents leave are kept only on the Mac they were left on
        // A late answer must not displace a newer one, just as in the table.
        if let last = unwritten[p.id], last.takenAt > stored.takenAt, last.takenAt <= now { stored = last }
        if got.isCalm, let at = written[p.id], (0..<300).contains(now.timeIntervalSince(at)) { unwritten[p.id] = stored }
        else { try await write(stored, for: p, turn, now) }
        return s
    }
    private func write(_ s: MacSnapshot, for p: PeerSpec, _ turn: Int?, _ now: Date) async throws {
        try await save(s, p.id, turn, now)
        if gone[p.id] != turn {        // taken off, or another Mac now. If that was itself taken back, the reading is still right
            if await settled().peers.first(where: { $0.id == p.id }).map({ $0.uuid != p.uuid }) ?? true { try await context.db.run("DELETE FROM sync_snapshot WHERE peer=?", [.text(p.id)]) }; try stillListed(p, turn)
        }
    }
    private func save(_ s: MacSnapshot, _ id: String, _ turn: Int?, _ now: Date) async throws {
        let json = String(decoding: try Wire.encoder().encode(s), as: UTF8.self)
        let waiting = unwritten.removeValue(forKey: id), changed: Int
        do { changed = try await context.db.changes("INSERT INTO sync_snapshot VALUES(?,?,?) ON CONFLICT(peer) DO UPDATE SET at=excluded.at, json=excluded.json WHERE excluded.at>=sync_snapshot.at OR sync_snapshot.at>?", [.text(id), .real(s.takenAt.timeIntervalSince1970), .text(json), .real(now.timeIntervalSince1970)]) }
        catch { if gone[id] == turn, unwritten[id] == nil { unwritten[id] = waiting }; throw error }
        if changed > 0, gone[id] == turn { written[id] = now }
    }
    /// What waits in memory goes into the database: before this Mac sleeps, before the helper stops and before the list of Macs changes. Only a helper that is killed
    /// loses the last quiet minutes, five at most. What it finds then says how old it is.
    public func settle() async {
        for id in unwritten.keys { if let s = unwritten[id] { try? await save(s, id, gone[id], Date()) } }          // read again each time: a newer one may have come meanwhile
    }
    private func keep(_ whole: (mark: String, data: Data)?, of id: String, _ turn: Int?) { if gone[id] == turn { pictures[id] = whole } }
    private static func first<T: Sendable>(_ t: Task<T, Error>, or seconds: TimeInterval) async throws -> T? {
        let (s, c) = AsyncThrowingStream<T?, Error>.makeStream()
        Task { do { c.yield(try await t.value); c.finish() } catch { c.finish(throwing: error) } }
        let limit = Task { try? await Task.sleep(for: .seconds(seconds)); c.yield(nil); c.finish() }; defer { limit.cancel() }
        for try await x in s { return x }; return nil
    }
    private func kept(_ p: PeerSpec, why: String) async -> MacSnapshot {
        // When a Mac stops answering even its last quiet minute must be there.
        if var last = unwritten[p.id] {
            let turn = gone[p.id]
            do { try await write(last, for: p, turn, Date()) }
            catch { if gone[p.id] == turn { last.state = .lastKnown; last.title = p.title; last.why = why + " Its last report could not be saved."; return last } }
        }
        if let j = try? await context.db.run("SELECT json FROM sync_snapshot WHERE peer=?", [.text(p.id)]).first?["json"]?.string, var s = try? Wire.decoder().decode(MacSnapshot.self, from: Data(j.utf8)) {
            s.state = .lastKnown; s.why = why; s.blocked = nil; s.way = nil; s.title = p.title; return s
        }
        return MacSnapshot(id: p.id, title: p.title, takenAt: Date(timeIntervalSince1970: 0), state: .unknown, why: why)
    }

    // MARK: sync
    public func sync(force: Bool, progress: @escaping @Sendable (String) -> Void) async throws -> SyncStatus {
        try await prepare()
        while let r = running {
            listeners.append(progress); let s = await r.task.value
            if running?.id == r.id { running = nil }
            if force ? r.force : asks.waiting(besides: answered).isEmpty { return s }
        }
        let c = await settled(), asked = !asks.waiting(besides: answered).isEmpty
        if !force, !asked, !c.syncEnabled { var s = state; s.message = "Sync is turned off."; return s }
        if running != nil { return try await sync(force: force, progress: progress) }
        listeners = [progress]
        state.running = true; state.lastStarted = Date(); if force { state.lastForced = Date() }; state.message = "Syncing now."
        let id = UUID(); let t = Task { await self.perform(id, c, force: force, ownOnly: !force && !c.syncEnabled) }
        running = .init(id: id, force: force, task: t)
        return await t.value
    }
    public func isAskedToSync() async -> Bool { !asks.waiting(besides: answered).isEmpty }
    private func say(_ s: String) { state.message = s; for l in listeners { l(s) } }
    private nonisolated var tell: @Sendable (String) -> Void { { s in Task { await self.say(s) } } }

    /// `ownOnly`: sharing is off here and another Mac asked for a full sync. It is told so, and nothing else happens.
    private func perform(_ id: UUID, _ c: Config, force: Bool, ownOnly: Bool) async -> SyncStatus {
        if let d = try? Wire.encoder().encode(state) { try? await context.db.set("sync.status", String(decoding: d, as: UTF8.self)) }
        // Counts are of this run alone. Only the dates are carried over.
        for i in state.perPeer.indices { state.perPeer[i].filesMoved = 0; state.perPeer[i].bytesMoved = 0; state.perPeer[i].conflicts = 0 }
        var library: Library?, notes: [String] = [], trouble: String?; let on = await copiesChats()
        let beat = Task { [asks, pace] in while !Task.isCancelled { asks.beat(); try? await Task.sleep(for: .seconds(pace * 4)) } }; defer { beat.cancel() }
        if !on { notes.append("Copying chats is off, so only names and readings were shared.") } else { do {
            library = try await Library.open(c, base: base, limit: look); if library == nil, c.peers.contains(where: \.syncChats) { throw SyncProblem("Choose a folder to share chats. None were copied.") }
            if let l = library, try await blocking(limit: 60, { [home] in l.isInside(c, home: home) }) { library = nil; throw SyncProblem("The place for chats is inside a chat folder. No chats were copied. Choose another folder.") }
        } catch {
            let why = String(describing: error); notes.append(why); trouble = why
            put(.init(id: c.macID, reachable: true, route: "this Mac", lastSynced: state.perPeer.first { $0.id == c.macID }?.lastSynced, filesMoved: 0, bytesMoved: 0, conflicts: 0, error: why))
        } }
        let sharers = Self.partNames(await recipients())
        left = Left(); if let l = library, await within(60, { l.tidy(); l.tidyParts(keep: sharers) }) == nil {
            // What still hangs there keeps the lock, so nothing else starts before it is done.
            library = nil; trouble = "The place for chats stopped responding. No chats were copied. Check the drive."; notes.append(trouble!)
            put(.init(id: c.macID, reachable: true, route: "this Mac", lastSynced: state.perPeer.first { $0.id == c.macID }?.lastSynced, filesMoved: 0, bytesMoved: 0, conflicts: 0, error: trouble))
        }
        let choice = !on ? "off" : trouble == nil ? "on" : "away"
        let to = await recipients()
        for uuid in told.subtracting(to) { await disagree(uuid) }
        do { try await facts.publish(library: library?.id, chats: choice, with: to.sorted(), copied: await lastCopied()); told = to } catch { notes.append("Could not save this Mac's facts for the others.") }
        let lib = library, me = c.macID
        copyingRoot = c.roots.first { $0.id == c.libraryRootID }
        copyingExtras = c.extraClaudeConfigDirs
        defer { copyingRoot = nil; copyingExtras = []; words = [:]; agreed = [] }
        let peers = ownOnly ? [] : c.peers, why = trouble ?? (on ? "No place is chosen for chats there." : "Copying chats is off there."); waitsForOthers = !peers.isEmpty; agreed = []; words = [:]; unheard = peers.count
        async let own: (Tally, String?, Date?) = ownPart(c, lib, why, force: force)
        await withTaskGroup(of: SyncStatus.PeerSync?.self) { g in
            for p in peers { g.addTask { await self.syncListed(p, lib, me: me, force: force, copies: on, trouble: trouble) } }
            for await r in g { if let r { put(r) } }
        }
        waitsForOthers = false; let (mine, nobody, verified) = await own
        if lib != nil {
            let before = state.perPeer.first { $0.id == me }?.lastSynced
            put(.init(id: me, reachable: true, route: "this Mac", lastSynced: verified ?? before, filesMoved: mine.files, bytesMoved: mine.bytes, conflicts: mine.conflicts, error: mine.incomplete ?? nobody))
        }
        let known = Set(await settled().peers.map(\.id) + [me]); state.perPeer.removeAll { !known.contains($0.id) }
        let done = state.perPeer.filter { r in peers.contains { $0.id == r.id } }, ok = done.filter { $0.reachable && $0.error == nil }.count
        let files = done.reduce(mine.files) { $0 + $1.filesMoved }, clash = done.reduce(mine.conflicts) { $0 + $1.conflicts }
        var m: [String] = []
        if lib != nil, mine.incomplete != nil || nobody != nil { m.append("Chat sync is incomplete.") }
        else if !peers.isEmpty { m.append(ok == peers.count ? "\(lib == nil ? "Shared names and readings" : "Synced") with \(ok == 1 ? "1 Mac" : "\(ok) Macs")." : "Synced fully with \(ok) of \(peers.count) Macs.") }
        if lib != nil { if files > 0 { m.append("\(files) chat \(files == 1 ? "file" : "files") copied.") } else if ok == peers.count, mine.incomplete == nil, nobody == nil { m.append("No new chat files.") } }
        if force, lib != nil { let n = mine.checked + checked; m.append("\(n) \(n == 1 ? "file was" : "files were") read on both sides and agree.") }; checked = 0
        if clash > 0 { m.append("\(clash) had two versions; both were kept.") }
        if mine.failed > 0 { m.append("This Mac's chats: \(mine.problems.first ?? "\(mine.failed) files were not copied.")") }
        if let nobody, mine.failed == 0 { m.append(nobody) }
        if let l = left.text { m.append(l) }
        state.message = (m + notes).joined(separator: " "); state.running = false; state.lastFinished = Date(); state.asked = peers.map(\.id)
        do { try await context.db.set("sync.status", String(decoding: try Wire.encoder().encode(state), as: UTF8.self)) } catch { state.message += " This result could not be saved." }
        let out = state; if running?.id == id { running = nil }
        for l in listeners { l(out.message) }; listeners = []
        return out
    }
    private func put(_ r: SyncStatus.PeerSync) { if let i = state.perPeer.firstIndex(where: { $0.id == r.id }) { state.perPeer[i] = r } else { state.perPeer.append(r) } }

    /// This Mac's own chats, and then an answer for each Mac that asked for them. While this sync waits for the others it goes on looking for such
    /// requests: two Macs that ask each other for a full sync at once would otherwise both wait for ever.
    private func ownPart(_ c: Config, _ lib: Library?, _ why: String, force: Bool) async -> (Tally, String?, Date?) {
        var first: Tally?, none: String?, verified: Date?
        while true {
            let last = !waitsForOthers, ids = asks.waiting(besides: answered)
            if first == nil || !ids.isEmpty {
                // Nothing of this Mac's is even opened before another Mac has said that it shares its chats with this one.
                while unheard > 0, agreed.isEmpty { try? await Task.sleep(for: .seconds(min(pace, 0.5))) }
                let to = agreed, t = to.isEmpty ? Tally() : await ownChats(c, lib, to, force: force || !ids.isEmpty), nobody = to.isEmpty ? await noRecipient(to) : nil
                if let lib, t.incomplete == nil, nobody == nil {
                    let done = SharedFacts.Copied(library: lib.id, at: Date(), folder: try? await blocking(limit: look) { try lib.claim(c.macID) }); verified = done.at
                    do { try await context.db.set("sync.copied", String(decoding: try Wire.encoder().encode(done), as: UTF8.self)); try await facts.publish(library: lib.id, chats: "on", with: await recipients().sorted(), copied: done) } catch { say("Could not save this Mac's facts for the others.") }
                }
                for id in ids {
                    answered.insert(id)
                    let p = Asks.Part(id: id, library: lib?.id, files: t.files, checked: t.checked, bytes: t.bytes, conflicts: t.conflicts, error: lib == nil ? why : (nobody ?? t.incomplete))
                    do { try asks.answer(p) } catch { say("Could not answer the Mac that asked for a full sync.") }
                }
                if first == nil { first = t; none = nobody } else { first!.add(t); if nobody == nil { none = nil } }
            }
            if last { return (first ?? Tally(), none, verified) }
            try? await Task.sleep(for: .seconds(pace))
        }
    }
    private func ownChats(_ c: Config, _ lib: Library?, _ to: [(peer: PeerSpec, host: String)], force: Bool) async -> Tally {
        guard let lib else { return Tally() }
        var t = Tally(); let me = c.macID, folder: String
        if let why = await noRecipient(to) { t.fail(SyncProblem(why)); return t }
        do { folder = try await blocking(limit: 60) { try lib.claim(me) } } catch { t.fail(error); return t }
        let recipients = to.map { ($0, Set(words[$0.peer.id]?.permission?.stores.map(\.kind) ?? [])) }
        for s in ChatStore.all(c) {
            let allowed = recipients.compactMap { $0.1.contains(s.kind) ? $0.0 : nil }
            guard !allowed.isEmpty else { continue }
            if let why = await noRecipient(allowed) { t.fail(SyncProblem(why)); break }
            let copier = Copier(library: lib, ledger: .init(db: context.db, library: lib.id), mac: me, folder: folder, force: force, stop: { await self.noRecipient(allowed) }, peek: { await self.peek(allowed) }, watch: min(1, pace))
            t.add(await copier.copyOwn(s, home: home, say: tell))
        }
        if t.incomplete == nil {
            do { try await blocking(limit: look) { try lib.verifyClaim(folder) } } catch { t.fail(error) }
            if let why = await noRecipient(to) { t.fail(SyncProblem(why)) }
        }
        left.add(t.left); return t
    }

    /// nil: it was removed meanwhile. What is being placed is finished, and nothing more is fetched.
    private func syncListed(_ p: PeerSpec, _ lib: Library?, me: String, force: Bool, copies: Bool, trouble: String?) async -> SyncStatus.PeerSync? {
        guard await settled().peers.contains(where: { $0.id == p.id }) else { unheard -= 1; return nil }
        let turn = gone[p.id], t = Task { await self.syncPeer(p, lib, me: me, force: force, copies: copies, trouble: trouble) }; copying[p.id] = t
        let r = await t.value; guard gone[p.id] == turn else { return nil }; copying[p.id] = nil; return r
    }
    private func syncPeer(_ p: PeerSpec, _ lib: Library?, me: String, force: Bool, copies: Bool, trouble: String?) async -> SyncStatus.PeerSync {
        var isHeard = false; func heard() { if !isHeard { isHeard = true; unheard -= 1 } }; defer { heard() }
        var r = SyncStatus.PeerSync(id: p.id, reachable: false, route: nil, lastSynced: state.perPeer.first { $0.id == p.id }?.lastSynced, filesMoved: 0, bytesMoved: 0, conflicts: 0, error: nil)
        let host: String
        do { host = try await reach(p, timeout: force ? 30 : 10, evenIfDown: force) } catch { r.error = (error as? Failure)?.message ?? "\(p.title) could not be reached."; return r }
        r.reachable = true; r.route = TailWay(host) != nil ? "tailscale" : CableWay(host) != nil ? "thunderbolt" : host; say("Reading \(p.title)")
        var problems: [String] = [], confirmed: Date?          // when its chats were surely all copied
        let found = await askFacts(host, p); var far: SharedFacts?; if case .got(let f) = found { far = f }
        let word = copies && p.syncChats && lib != nil ? await hear(p, host, found) : nil
        if word?.permission != nil { agreed.append((p, host)) }; heard()
        if Task.isCancelled { return r }
        if let far { farIDs[p.id] = far.macID; do { try await facts.merge(far) } catch { problems.append((error as? SyncProblem).map { "\(p.title): \($0)" } ?? "Names and labels from \(p.title) could not be saved.") } }
        if let bad = far?.unread, !bad.isEmpty { problems.append("This Mac could not read \(bad.joined(separator: " or ")) from \(p.title).") }
        if case .unreadable = found { problems.append("What \(p.title) shares could not be read.") }
        if case .silent = found, !copies || !p.syncChats { problems.append("\(p.title) did not answer when it was asked what it shares.") }
        do { _ = try await freshSnapshot(p, timeout: 12, evenIfDown: true) } catch { problems.append((error as? Failure)?.message ?? "\(p.title) did not send its state.") }

        if copies, p.syncChats, let trouble { problems.append(trouble) }
        if copies, p.syncChats, let lib {
            do {
                // A Mac's own word is needed before its chats are listed, and nothing about it is guessed.
                guard let permission = word?.permission, let far else { throw SyncProblem(word?.why ?? "Chat sharing could not be confirmed.") }
                if let why = await refusal(p, host) { throw SyncProblem(why) }
                let recent = { (d: Date?) in (0..<86400).contains(Date().timeIntervalSince(d ?? .distantPast)) }
                if far.library == lib.id {
                    // It uses the same place, so it writes its own chats, on its own schedule, or now if forced. Nobody does it for that Mac:
                    // it may start to at any moment.
                    if force {
                        guard far.asks == true else { throw SyncProblem("Full sync did not start on \(p.title). Update Mac Agent Helper there.") }
                        let t = try await askToSync(p, host, lib)
                        r.filesMoved = t.files; r.bytesMoved = t.bytes; r.conflicts = t.conflicts; checked += t.checked; if t.error == nil { confirmed = min(t.at, Date()) }; if let e = t.error { throw SyncProblem("\(p.title): \(Text.safe(e, max: 160))") }
                    } else if far.copied?.library != lib.id || !recent(far.copied?.at) { throw SyncProblem("\(p.title) has not finished copying its own chats in the last day. Check sync there.") } else { confirmed = far.copied?.at }
                    if let at = confirmed, far.copied?.library == lib.id, let folder = far.copied?.folder { await noteCopy(p, lib, folder, at) }
                } else {
                    // Never in the folder that Mac writes itself. The id on this Mac's list is used, as two Macs can give themselves one name.
                    let name = Text.slug(p.id) == p.id && !p.id.isEmpty ? p.id : FileCopy.short(p.id); var t = Tally()
                    let folder = try await blocking(limit: 60) { try lib.claim("\(name)-copied-by-\(me)") }
                    let copier = Copier(library: lib, ledger: .init(db: context.db, library: lib.id), mac: name, folder: folder, force: force, stop: { await self.refusal(p, host) }, peek: { await self.peek(p, host) }, watch: min(1, pace), pauses: [pace, pace * 4], parts: FileCopy.short((p.uuid ?? p.id).uppercased()), later: later)
                    let mine = Set(ChatStore.all(await context.config.value).map(\.kind)); var seen = Set<String>()
                    for s in permission.stores {
                        if Self.isPlainStore(s), !mine.contains(s.kind) { continue }          // not a kind this Mac shares
                        if Self.isPlainStore(s), seen.insert(s.id).inserted { t.add(await copier.relay(s, from: host, over: SteadyLink(engine: self, peer: p, link: link), say: tell)) } else { t.fail(SyncProblem("A chat folder on \(p.title) has a name this Mac cannot use. It was not copied.")) }
                    }
                    left.add(t.left); checked += t.checked
                    r.filesMoved = t.files; r.bytesMoved = t.bytes; r.conflicts = t.conflicts
                    if let why = t.incomplete { throw SyncProblem(why) }
                    try await blocking(limit: look) { try lib.verifyClaim(folder) }
                    if let why = await refusal(p, host) { throw SyncProblem(why) }
                    let at = Date(); confirmed = at; await noteCopy(p, lib, folder, at)
                }
            } catch { problems.append((error as? Failure)?.message ?? String(describing: error)) }
        }
        r.error = problems.isEmpty ? nil : problems.joined(separator: " "); if let confirmed, problems.isEmpty { r.lastSynced = confirmed }          // reading its names and state says nothing about its chats
        if !Task.isCancelled, down[p.id] == nil, routes[p.id]?.host == host { went(p.id, host) }      // not one that failed meanwhile
        return r
    }
    /// Where its chats lie now, for the search while it is away.
    private func noteCopy(_ p: PeerSpec, _ lib: Library, _ folder: String, _ at: Date) async {
        guard let mac = p.uuid, let root = await context.config.value.libraryRootID else { return }
        try? await SharedChats(context.db).keep(SharedChatFolder(mac: mac, root: root, library: lib.id, folder: folder, at: at))
    }
    /// Store ids become folder names in the library.
    static func isPlainStore(_ s: ChatStore) -> Bool { !s.id.isEmpty && Text.slug(s.id) == s.id && (s.path.hasPrefix("/") || s.path.hasPrefix("~/")) }

    /// Asks a Mac to copy its own chats now and waits for what came of that very request. Its reply to `sync` only says that it heard.
    private func askToSync(_ p: PeerSpec, _ host: String, _ lib: Library) async throws -> Asks.Part {
        let id = UUID().uuidString.lowercased(), unsure = "\(p.title) has not confirmed the copy."
        func there(_ script: String, _ limit: Double = 10) async -> LinkReply { await link.run(routes[p.id]?.host ?? host, PeerScripts.asking(script, id: id), input: nil, timeout: limit) }
        guard await there(Asks.ask, 30).ok else { throw Failure(.failed, "\(p.title) could not be asked for a full sync. It still syncs on its own schedule.") }
        func wake() async throws { let a = try await call(p, "sync", [:], .init(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 30, evenIfDown: true); if let e = a.error { throw e } }
        var last = Date(), beat = "", tries = 1, why: String?; let start = last
        do { try await wake() } catch let e as Failure where e.code == .appDown { _ = await there(Asks.withdraw); throw e } catch { why = (error as? Failure)?.message }
        while Date().timeIntervalSince(start) < silence * 40 {
            try? await Task.sleep(for: .seconds(pace))
            if let stop = await refusal(p, host) { _ = await there(Asks.withdraw); throw Failure(.failed, stop) }
            if let r = Asks.read(await there(Asks.look), id) {
                if let part = r.part {
                    if let stop = await refusal(p, host) { throw Failure(.failed, stop) }
                    guard part.error != nil || part.library == lib.id else { throw Failure(.failed, "\(p.title) copied its chats to another place. Check sync there.") }
                    return part
                }
                if r.beat != beat { beat = r.beat; last = Date() }
            }
            // No sign of work there. It may have finished one just before the request came, so it is woken again, but not for ever.
            if Date().timeIntervalSince(last) > silence { tries += 1; guard tries <= 3 else { break }; last = Date(); do { try await wake(); why = nil } catch { why = (error as? Failure)?.message } }
        }
        _ = await there(Asks.withdraw); throw Failure(.unconfirmed, [why, unsure].compactMap { $0 }.joined(separator: " "), fix: "Check sync on that Mac.", retry: "look_up_first")
    }
    private func readFacts(_ host: String) async -> SharedFacts? { if case .got(let f) = await askFacts(host) { f } else { nil } }
    /// `p`: during a sync, when the way there can change under it.
    private func askFacts(_ host: String, _ p: PeerSpec? = nil) async -> FarFacts {
        let left = Shell.remaining(20)
        guard left > 0 else { return .silent }
        let link = link, ask = { @Sendable (h: String) in await link.run(h, PeerScripts.readFacts, input: nil, timeout: left) }
        let r = if let p { await steady(p, host, ask) } else { await ask(host) }
        if r.status == 44, !r.timedOut { return .none }
        // The file is never empty, as it is put in place whole. So nothing at all is an answer that got lost.
        if r.timedOut || r.status == 255 || r.ok && r.out.isEmpty { return .silent }
        guard r.ok, let f = try? Wire.decoder().decode(SharedFacts.self, from: Data(r.out.utf8)), Text.slug(f.macID) == f.macID, !f.macID.isEmpty else { return .unreadable }
        return .got(f)
    }

    public func discover() async -> [PeerSpec] { await Discovery.find(link, already: await context.config.value.peers, home: home) }
}
