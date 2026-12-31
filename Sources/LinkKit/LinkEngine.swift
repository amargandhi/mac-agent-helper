import Foundation
import Darwin
import HelperCore

/// Linking Macs through iCloud cards. See HelperCore/Link.swift and the project’s own notes.
///
/// A round: make the app's key if there is none; write this Mac's card if it is missing, changed or older than an hour; read every other card,
/// verify it and trust its key on first sight; apply the newest decision about each Mac across all cards; then bring the app's block in
/// authorized_keys and its own known_hosts in line with the Macs it trusts.
///
/// What it remembers lives in the database, table kv: `link.on` ("0" when turned off), `link.key.<hardware ID>` (the first app key seen for that Mac)
/// and `link.state` (the last good card of each Mac, the decisions, and which events were already raised). So a deleted folder, or a card that
/// goes missing, never makes a Mac untrusted: only a person's decision does.
///
/// A Mac is `away` when its card was last written more than `Setup.awayAfter` ago, 3 hours by default: a helper that is running rewrites its
/// card every hour, so three missed rewrites mean it is asleep, off or cut off from iCloud.
public actor LinkEngine: LinkService {
    /// Where the engine reads and writes, and the facts it would otherwise read from this Mac. Tests give every simulated Mac its own.
    public struct Setup: Sendable {
        public var cards: URL = LinkPaths.cards
        /// This Mac's link folder: the key, known_hosts and the copy of authorized_keys made before the first change.
        public var folder: URL = LinkPaths.folder
        public var authorizedKeys: URL = LinkPaths.authorizedKeys
        /// Where ssh_host_*_key.pub are. AGENTHELPER_SSH_HOST_KEYS moves it, for tests.
        public var hostKeys = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AGENTHELPER_SSH_HOST_KEYS"] ?? "/etc/ssh")
        /// iCloud Drive itself. When it is missing, iCloud Drive is off here (`no_icloud`). nil: not checked, as when AGENTHELPER_ICLOUD moves the cards.
        public var iCloudRoot: URL? = ProcessInfo.processInfo.environment["AGENTHELPER_ICLOUD"] == nil
            ? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~CloudDocs") : nil
        /// Remote Login is read from this port of 127.0.0.1.
        public var sshPort: UInt16 = 22
        public var loginTimeout: TimeInterval = 1
        /// This Mac's hardware ID, name, model and login. nil: read from the Mac.
        public var here: LinkHere?
        /// This Mac's addresses. nil: read from the Mac each round (see `LinkHere.addresses`).
        public var hosts: [String]?
        /// More names for this Mac, before those of `macs.extra_names` (Config.linkExtraNames), which every round reads.
        public var extraNames: [String] = []
        /// agentbar, for the lines in authorized_keys. nil: the installed one.
        public var agentbar: String?
        public var appVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        /// Ask Tailscale for its name, within 2 s.
        public var tailscale = true
        public var awayAfter: TimeInterval = 3 * 3600
        public var rewriteAfter: TimeInterval = 3600
        /// A listed Mac is `ready` while its last answer over SSH is at most this old. The helper asks the others about once a minute.
        public var answeredLately: TimeInterval = 15 * 60
        public var clock: @Sendable () -> Date = { Date() }
        /// Is this card only in iCloud, with no bytes on this Mac (dataless)? Such a file cannot be read until iCloud brings it back.
        public var isDataless: @Sendable (URL) -> Bool = { LinkFile.isDataless($0) }
        /// Asks iCloud to download a card that is not here, for a later round.
        public var fetch: @Sendable (URL) -> Void = { try? FileManager.default.startDownloadingUbiquitousItem(at: $0) }
        public init() {}
    }

    /// What the engine remembers between rounds and restarts. Kept in kv `link.state`.
    struct Memory: Codable {
        struct Known: Codable { var card: LinkCard; var joinedAt: Date }
        struct Bad: Codable { var hash: String; var title: String; var at: Date? }
        var known: [String: Known] = [:]            // the last good card of each Mac whose key is the first one seen
        var changed: [String: LinkCard] = [:]       // cards that verify, but with another key than the first one seen
        var bad: [String: Bad] = [:]                // cards in the folder now that do not read or verify
        var mine: [String: LinkDecision] = [:]      // decisions made on this Mac. They go into its card
        var decisions: [String: LinkDecision] = [:] // the newest decision about each Mac seen anywhere
        var reportedKey: [String: String] = [:]     // the changed key last reported for a Mac, so it is reported once
        var removedSaid: Set<String> = []
        var joinedSaid: Set<String> = []
        var removedHere = false
        var wrote: String?                          // hash of the card bytes last written here
        var wroteOnce = false
        var asideDone = false                       // authorized_keys was set aside before the first change, or there was no file to set aside
        var marksSaid = false
        var waitingSaid: Set<String>? = []          // Macs whose wait for approval was reported. Optional so state from before decodes
        var approvalsMigrated: Bool?                // Macs let in before approval was needed were recorded as added, once
    }

    let ctx: HelperContext
    let setup: Setup
    let signer: LinkSigner
    private var memory: Memory?
    private var last: LinkStatus?
    private var listed: Set<String> = []
    private var answered: [String: Date] = [:]      // hardware ID -> when it last answered over SSH, as the helper saw it. Not kept across restarts
    private var here: LinkHere?
    private var extraNames: [String]
    private var problemSet: Set<String> = []
    private var verified: [String: String] = [:]   // hardware ID -> hash of the card bytes that verified last
    private var carry: [LinkEvent] = []             // events from rounds run inside remove, readd and setOn, handed out by the next round
    private var synced = false                      // the last round reached authorized_keys at all
    private var authorizedProblem: String?          // why the last round could not bring authorized_keys in line. nil: it did
    private var contested: Set<String> = []         // addresses, lower case, that more than one trusted card claims
    private var stateUnreadable = false             // link.state did not decode. Set aside in kv; the next round recovers this Mac's decisions from its card
    private var tail: Task<Void, Never>?
    private var lastWritten: LinkCard?              // this Mac's card as last written here, for when iCloud has taken its bytes away. Not kept across restarts

    /// Paths come from LinkPaths, so AGENTHELPER_HOME, AGENTHELPER_ICLOUD and AGENTHELPER_SSH_DIR move them.
    public init(_ ctx: HelperContext) { self.init(ctx, setup: Setup()) }
    public init(_ ctx: HelperContext, setup: Setup) { self.ctx = ctx; self.setup = setup; self.signer = LinkSigner(folder: setup.folder); self.extraNames = setup.extraNames; self.here = setup.here }

    var knownHostsURL: URL { setup.folder.appending(path: "known_hosts") }
    var asideURL: URL { setup.folder.appending(path: "authorized_keys.before-mah") }
    func cardURL(_ uuid: String) -> URL { setup.cards.appending(path: uuid + ".json") }

    // MARK: the service

    /// Remote Login is asked of the port each time, not taken from the last round: the set-up screen asks every 2 s while it waits for it to come on.
    public func status() async -> LinkStatus {
        let login = await remoteLoginHere()
        if var last { last.problems = problemSet.sorted(); last.remoteLoginHere = login; return last }
        let on = (try? await isOn()) ?? true, now = setup.clock()
        return LinkStatus(on: on, folder: on ? .unknown : .off, remoteLoginHere: login, me: nil, macs: macs(await loadMemory() ?? Memory(), now: now), at: now, problems: problemSet.sorted())
    }
    public func round(listed: Set<String>, answered: [String: Date]) async -> [LinkEvent] {
        (try? await serial { await self.doRound(listed, answered: answered) }) ?? []
    }
    public func remove(_ uuid: String) async throws { try await serial { try await self.decide(uuid, .removed) } }
    public func readd(_ uuid: String) async throws { try await serial { try await self.decide(uuid, .added) } }
    public func setOn(_ on: Bool) async throws { try await serial { try await self.doSetOn(on) } }
    public func remoteLoginHere() async -> Bool? {
        let port = setup.sshPort, t = setup.loginTimeout
        return await Task.detached { LinkHere.portAnswers(port, timeout: t) }.value
    }

    /// More names for this Mac (`macs.extra_names`), used from the next round.
    public func setExtraNames(_ names: [String]) { extraNames = names }
    /// Problems that have no place in LinkStatus yet, as codes: `link.authorized_keys_marks` and the others listed in the report.
    public func problems() -> [String] { problemSet.sorted() }

    /// One thing at a time: a round, a decision or the switch. An actor gives way at every await, and these must not interleave.
    private func serial<T: Sendable>(_ f: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = tail
        let t = Task { _ = await before?.value; return try await f() }
        tail = Task { _ = try? await t.value }
        return try await t.value
    }

    // MARK: a round

    func doRound(_ listed: Set<String>, answered: [String: Date] = [:]) async -> [LinkEvent] {
        self.listed = listed
        let now = setup.clock()
        // An answer dated ahead of this Mac's clock by more than a minute says nothing.
        for (id, at) in answered where at <= now.addingTimeInterval(60) && at > (self.answered[id] ?? .distantPast) { self.answered[id] = at }
        var ev = carry; carry = []
        synced = false; authorizedProblem = nil
        let login = await remoteLoginHere()
        guard var m = await loadMemory(), let on = try? await isOn(), let me = hereNow() else {
            problemSet.insert("link.state_read")
            last = LinkStatus(on: true, folder: .unknown, remoteLoginHere: login, me: last?.me, macs: macs(memory ?? Memory(), now: now), at: now); return ev
        }
        problemSet.remove("link.state_read")
        let recovering = stateUnreadable; stateUnreadable = false
        guard on else {
            authorizedProblem = await syncAuthorized(&m, ids: [], events: &ev)        // in case turning it off could not take the lines out
            synced = true
            await save(m); last = LinkStatus(on: false, folder: .off, remoteLoginHere: login, me: nil, macs: macs(m, now: now), at: now); return ev
        }
        let mahKey = await signer.ensureKey(uuid: me.uuid)
        if mahKey == nil { problemSet.insert("link.key_failed") } else { problemSet.remove("link.key_failed") }
        let hosts: [String], extra = extraNames + (await ctx.config.value.linkExtraNames).filter { !extraNames.contains($0) }   // macs.extra_names
        if let h = setup.hosts { hosts = LinkHere.addresses(localHostName: nil, interfaces: [], tailscale: nil, extra: h + extra) }
        else { hosts = await LinkHere.probeAddresses(extra: extra, tailscale: setup.tailscale) }
        let macID = await ctx.config.value.macID
        if recovering, let mahKey, let back = await ownDecisions(me.uuid, key: mahKey) { m.mine = back }
        var card: LinkCard? = mahKey.map {
            LinkCard(uuid: me.uuid, id: macID, title: Text.safe(me.title, max: 40), modelCode: me.modelCode, user: me.user, mahKey: $0, hostKeys: LinkHere.hostKeys(in: setup.hostKeys),
                     hosts: hosts, remoteLogin: login, appVersion: setup.appVersion, at: now, decisions: m.mine.filter { $0.key != me.uuid })
        }
        var folder = prepareFolder(m)
        if folder == .ok || folder == .missing {
            // After state that did not decode, this Mac's card is left as it is for this round: it holds the decisions that were lost.
            if let fresh = card, !recovering {
                let w = await writeCard(fresh, &m, now: now)
                if let f = w.folder { folder = f }
                if let c = w.card { card = c }
                if w.rewritten { ev.append(LinkEvent(kind: .cardRewritten, mac: me.uuid, title: Text.safe(me.title, max: 40), at: now)) }
            }
            if folder == .ok || folder == .missing { _ = await readCards(&m, me: me.uuid, now: now, events: &ev, folder: &folder) }
            if folder == .ok || folder == .missing { migrateApprovals(&m, me: me, now: now) }
        }
        applyDecisions(&m, me: me, now: now, events: &ev)
        let ids = trusted(m)
        var waitingSaid = m.waitingSaid ?? []
        for id in m.known.keys.sorted() where isWaiting(m, id) {
            if waitingSaid.insert(id).inserted { ev.append(LinkEvent(kind: .waiting, mac: id, title: title(m, id), at: now)) }
        }
        waitingSaid = waitingSaid.filter { isWaiting(m, $0) }; m.waitingSaid = waitingSaid
        authorizedProblem = await syncAuthorized(&m, ids: ids, events: &ev)
        synced = true
        syncKnownHosts(m, ids: ids)
        for id in ids {
            if listed.contains(id) { m.joinedSaid.insert(id) }
            else if !m.joinedSaid.contains(id) { m.joinedSaid.insert(id); ev.append(LinkEvent(kind: .joined, mac: id, title: title(m, id), at: now)) }
        }
        await save(m)
        last = LinkStatus(on: true, folder: folder, remoteLoginHere: login, me: card, macs: macs(m, now: now), at: now)
        return ev
    }

    /// The Macs let in from here: a first key, a good card remembered, approved once by the owner (the newest decision about it is `added`,
    /// from this Mac or from a Mac trusted here), and this Mac not removed itself.
    func trusted(_ m: Memory) -> [String] {
        guard !m.removedHere else { return [] }
        return m.known.keys.filter { m.decisions[$0]?.kind == .added && m.changed[$0] == nil }.sorted()
    }
    /// A good card, its first key, and no decision yet that lets it in or removes it: it waits for the owner.
    func isWaiting(_ m: Memory, _ id: String) -> Bool { m.known[id] != nil && m.changed[id] == nil && m.bad[id] == nil && m.decisions[id] == nil }

    /// Once, after the upgrade that made approval needed: each Mac whose app key this Mac already let in (its line is in authorized_keys
    /// with the key first seen for it) and that no card removes is recorded as added here, so Macs linked before are not locked out.
    /// Every card seen afterwards waits for the owner.
    func migrateApprovals(_ m: inout Memory, me: LinkHere, now: Date) {
        guard m.approvalsMigrated != true else { return }
        m.approvalsMigrated = true
        guard case .data(let d) = LinkFile.read(setup.authorizedKeys) else { return }
        let lines = String(decoding: d, as: UTF8.self).split(separator: "\n").map(String.init)
        // Whose word counted before approval was needed: every Mac known here.
        let before = LinkDecisions.resolve([(signer: me.uuid, decisions: m.mine)] + m.known.sorted { $0.key < $1.key }.map { (signer: $0.key, decisions: $0.value.card.decisions) }, now: now)
        for (id, k) in m.known where m.mine[id] == nil && m.changed[id] == nil && before[id]?.kind != .removed {
            guard let key = LinkCheck.mahKey(k.card.mahKey)?.blob,
                  lines.contains(where: { $0.contains("peer-gate \(id)\",") && $0.contains(key) }) else { continue }
            m.mine[id] = LinkDecision(.added, at: LinkDecisions.after(before[id]?.at, now: now))
        }
    }

    /// The decisions come from this Mac's own and from the last good card of each Mac trusted here, which stays when a card goes missing.
    /// A card that is not trusted has no say, so a card planted in the folder cannot approve itself or another planted card.
    /// Trust grows from this Mac's own decisions: a Mac it approved counts, then the Macs that one approved, until it settles.
    /// See `LinkDecisions.resolve` for whose word counts among them.
    func applyDecisions(_ m: inout Memory, me: LinkHere, now: Date, events ev: inout [LinkEvent]) {
        var counted: Set<String> = [], merged: [String: LinkDecision] = [:]
        for _ in 0...(m.known.count + 1) {
            let sources = [(signer: me.uuid, decisions: m.mine)] + m.known.filter { counted.contains($0.key) }.sorted { $0.key < $1.key }.map { (signer: $0.key, decisions: $0.value.card.decisions) }
            merged = LinkDecisions.resolve(sources, now: now)
            let next = Set(m.known.keys.filter { merged[$0]?.kind == .added && m.changed[$0] == nil })
            if next == counted { break }
            counted = next
        }
        m.decisions = merged
        let removedHere = merged[me.uuid]?.kind == .removed
        if removedHere && !m.removedHere { ev.append(LinkEvent(kind: .removedHere, mac: me.uuid, title: Text.safe(me.title, max: 40), at: now)) }
        m.removedHere = removedHere
        for (id, d) in merged.sorted(by: { $0.key < $1.key }) where id != me.uuid {
            if d.kind == .removed {
                if !m.removedSaid.contains(id) { m.removedSaid.insert(id); if m.known[id] != nil || m.changed[id] != nil { ev.append(LinkEvent(kind: .removed, mac: id, title: title(m, id), at: now)) } }
                m.joinedSaid.remove(id)
            } else { m.removedSaid.remove(id) }
        }
    }

    // MARK: cards

    func prepareFolder(_ m: Memory) -> LinkStatus.Folder {
        let fm = FileManager.default
        if let root = setup.iCloudRoot {
            var st = stat()
            if lstat(root.path, &st) != 0 { return errno == ENOENT ? .noICloud : errno == EPERM || errno == EACCES ? .denied : .unknown }
        }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: setup.cards.path, isDirectory: &isDir) {
            guard isDir.boolValue else { return .unknown }
            do { _ = try fm.contentsOfDirectory(atPath: setup.cards.path); return .ok } catch { return Self.folderState(error) }
        }
        do { try fm.createDirectory(at: setup.cards, withIntermediateDirectories: true); return m.wroteOnce ? .missing : .ok } catch { return Self.folderState(error) }
    }
    static func folderState(_ e: Error) -> LinkStatus.Folder {
        let n = e as NSError
        if n.domain == NSPOSIXErrorDomain, n.code == Int(EPERM) || n.code == Int(EACCES) { return .denied }
        if n.domain == NSCocoaErrorDomain, n.code == CocoaError.fileReadNoPermission.rawValue || n.code == CocoaError.fileWriteNoPermission.rawValue { return .denied }
        if let u = n.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain, u.code == Int(EPERM) || u.code == Int(EACCES) { return .denied }
        return .unknown
    }

    /// Writes this Mac's card when it is missing, was changed by anyone else, says something else now, or is older than `rewriteAfter`.
    func writeCard(_ fresh: LinkCard, _ m: inout Memory, now: Date) async -> (card: LinkCard?, rewritten: Bool, folder: LinkStatus.Folder?) {
        let u = cardURL(fresh.uuid)
        var old: LinkCard?, missing = false, altered = false
        // iCloud took the bytes of this Mac's own card away to save room. Nobody changed it: it is what was written here, unless it says something else now.
        if setup.isDataless(u) {
            setup.fetch(u)
            if let w = lastWritten, Self.same(w, fresh), now.timeIntervalSince(w.at) < setup.rewriteAfter, w.at.timeIntervalSince(now) <= 300 { problemSet.remove("link.card_write"); return (w, false, nil) }
            return await placeCard(fresh, u, &m, now: now, rewritten: false)
        }
        switch LinkFile.read(u, most: 65_536) {
        case .data(let d): old = try? Wire.decoder().decode(LinkCard.self, from: d); altered = LinkFile.hash(d) != m.wrote
        case .missing: missing = true
        case .failed: altered = true
        }
        var need = missing || altered || old == nil
        if let o = old, !need { need = !Self.same(o, fresh) || now.timeIntervalSince(o.at) >= setup.rewriteAfter || o.at.timeIntervalSince(now) > 300 }
        if !need { problemSet.remove("link.card_write"); lastWritten = old; return (old, false, nil) }      // read whole and as last written here
        return await placeCard(fresh, u, &m, now: now, rewritten: missing || altered)
    }
    private func placeCard(_ fresh: LinkCard, _ u: URL, _ m: inout Memory, now: Date, rewritten: Bool) async -> (card: LinkCard?, rewritten: Bool, folder: LinkStatus.Folder?) {
        var c = fresh; c.at = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970)); c.sig = nil
        guard let bytes = try? LinkCard.signed(c), let sig = await signer.sign(bytes) else { problemSet.insert("link.sign_failed"); return (nil, false, nil) }
        problemSet.remove("link.sign_failed")
        c.sig = sig
        guard let data = try? Wire.encoder(pretty: true).encode(c), data.count <= 65_536 else { problemSet.insert("link.card_write"); return (nil, false, nil) }
        do { try LinkFile.write(data, to: u, mode: 0o644) } catch { problemSet.insert("link.card_write"); return (nil, false, Self.folderState(error)) }
        problemSet.remove("link.card_write")
        m.wrote = LinkFile.hash(data); m.wroteOnce = true; lastWritten = c
        return (c, rewritten, nil)
    }
    static func same(_ a: LinkCard, _ b: LinkCard) -> Bool {
        var a = a, b = b; a.at = .distantPast; b.at = .distantPast; a.sig = nil; b.sig = nil
        guard let x = try? LinkCard.signed(a), let y = try? LinkCard.signed(b) else { return false }
        return x == y
    }

    /// Reads every other card. Returns the ones that verify with the first key seen for their Mac.
    func readCards(_ m: inout Memory, me: String, now: Date, events ev: inout [LinkEvent], folder: inout LinkStatus.Folder) async -> [LinkCard] {
        let fm = FileManager.default
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: setup.cards.path) } catch { folder = Self.folderState(error); return [] }
        var seen: Set<String> = [], good: [LinkCard] = [], unread = false
        defer { if unread { problemSet.insert("link.card_unread") } else { problemSet.remove("link.card_unread") } }
        for n in names.sorted() {
            if n.hasPrefix("."), n.hasSuffix(".icloud") {
                // Only a placeholder is here: iCloud is asked for the file, and it is read in a later round.
                let real = String(n.dropFirst().dropLast(7))
                if real.hasSuffix(".json"), LinkCheck.isUUID(String(real.dropLast(5))), real != me + ".json" { setup.fetch(setup.cards.appending(path: real)); unread = true }
                continue
            }
            guard n.hasSuffix(".json") else { continue }
            let id = String(n.dropLast(5)); guard LinkCheck.isUUID(id), id != me else { continue }
            let u = setup.cards.appending(path: n)
            // Only in iCloud, with no bytes here yet: iCloud is asked for it, it is read in a later round, and until then it is a problem, not nothing.
            // What is known of that Mac stays as it was.
            if setup.isDataless(u) { setup.fetch(u); unread = true; seen.insert(id); continue }
            let d: Data
            switch LinkFile.read(u, most: 65_536) {
            case .data(let x): d = x
            case .missing: continue                                                                  // gone since the folder was listed
            case .failed: unread = true; continue                                                    // over 64 KB, refused, or not a plain file
            }
            let h = LinkFile.hash(d)
            let card = try? Wire.decoder().decode(LinkCard.self, from: d)
            if let card, card.uuid != id { continue }                                               // its name is not its hardware ID
            seen.insert(id)
            guard let card, LinkCheck.card(card, file: id), let sig = card.sig, let key = LinkCheck.mahKey(card.mahKey) else { markBad(&m, id, h, card, now: now, events: &ev); continue }
            if verified[id] != h {
                guard let bytes = try? LinkCard.signed(card), await signer.verify(bytes, sig: sig, key: card.mahKey, identity: id) else { markBad(&m, id, h, card, now: now, events: &ev); continue }
                verified[id] = h
            }
            m.bad[id] = nil
            // A card older than one already taken for this Mac is a replay, or iCloud running behind. It changes nothing: not a pending
            // key change, not the addresses or host keys, not the decisions.
            if let newest = [m.known[id]?.card.at, m.changed[id]?.at].compactMap({ $0 }).max(), card.at < newest { continue }
            let stored: String?
            do { stored = try await ctx.db.get("link.key." + id) } catch { continue }                // not known this round: nothing is decided on it
            if stored == nil {
                do { try await ctx.db.set("link.key." + id, key.plain) } catch { continue }
                m.known[id] = .init(card: card, joinedAt: now); m.changed[id] = nil
            } else if stored == key.plain {
                m.known[id] = .init(card: card, joinedAt: m.known[id]?.joinedAt ?? now); m.changed[id] = nil; m.reportedKey[id] = nil
            } else {
                m.changed[id] = card
                if m.reportedKey[id] != key.plain { m.reportedKey[id] = key.plain; ev.append(LinkEvent(kind: .keyChanged, mac: id, title: Text.safe(card.title, max: 40), at: now)) }
                continue
            }
            good.append(card)
        }
        for id in m.bad.keys where !seen.contains(id) { m.bad[id] = nil }
        for id in verified.keys where !seen.contains(id) { verified[id] = nil }
        return good
    }
    func markBad(_ m: inout Memory, _ id: String, _ h: String, _ card: LinkCard?, now: Date, events ev: inout [LinkEvent]) {
        verified[id] = nil
        let t = Text.safe(card?.title ?? m.known[id]?.card.title ?? "", max: 40)
        if m.bad[id]?.hash != h { ev.append(LinkEvent(kind: .badCard, mac: id, title: t, at: now)) }
        m.bad[id] = .init(hash: h, title: t, at: card?.at)
    }

    // MARK: the owner's SSH files

    /// Every reason `syncAuthorized` can give.
    static let authorizedProblems = ["link.agentbar_missing", "link.authorized_keys_link", "link.authorized_keys_unreadable", "link.authorized_keys_aside",
                                     "link.authorized_keys_write", "link.authorized_keys_changed", "link.authorized_keys_marks"]

    /// Brings the app's block in authorized_keys in line with `ids`. nil when it is; otherwise the problem code, which is in `problems()` too.
    /// `link.agentbar_missing` is said with nil: the block is then taken away, which is in line.
    func syncAuthorized(_ m: inout Memory, ids: [String], events ev: inout [LinkEvent]) async -> String? {
        for p in Self.authorizedProblems where p != "link.authorized_keys_marks" { problemSet.remove(p) }
        var lines: [String] = []
        if !ids.isEmpty {
            // Without the gate no line could do anything, and keeping the old ones would keep a Mac a person has since removed. So the block goes.
            if let gate = setup.agentbar ?? LinkHere.findAgentbar(), LinkCheck.isGatePath(gate) {
                lines = ids.compactMap { id in m.known[id].flatMap { LinkCheck.mahKey($0.card.mahKey) }.map { AuthorizedKeys.line(agentbar: gate, uuid: id, key: $0) } }
            } else { problemSet.insert("link.agentbar_missing") }
        }
        func fail(_ code: String) -> String { problemSet.insert(code); return code }
        let u = setup.authorizedKeys
        // The owner may change the file while it is being written. Then it is read again once; after that it waits for the next round.
        for attempt in 0..<2 {
            if LinkFile.isSymlink(u) { return fail("link.authorized_keys_link") }
            let old: Data?
            switch LinkFile.read(u, most: 4_000_000) {
            case .data(let d): old = d
            case .missing: old = nil
            case .failed(let e): return fail(e == ELOOP ? "link.authorized_keys_link" : "link.authorized_keys_unreadable")
            }
            switch AuthorizedKeys.edit(old, lines: lines) {
            case .same: problemSet.remove("link.authorized_keys_marks"); m.marksSaid = false; return nil
            case .malformed:
                if !m.marksSaid { m.marksSaid = true; ev.append(LinkEvent(kind: .authorizedKeysMarks, mac: "", title: "link.authorized_keys_marks", at: setup.clock())) }
                return fail("link.authorized_keys_marks")
            case .write(let d):
                let fm = FileManager.default, dir = u.deletingLastPathComponent()
                if !fm.fileExists(atPath: dir.path) {
                    do { try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return fail("link.authorized_keys_write") }
                }
                if !m.asideDone {
                    if let old { guard await setAside(old) else { return fail("link.authorized_keys_aside") } }
                    m.asideDone = true
                }
                do { try LinkFile.replace(u, with: d, expecting: old, mode: LinkFile.mode(u) ?? 0o600) }
                catch LinkFile.Replace.changed { if attempt == 0 { continue }; return fail("link.authorized_keys_changed") }
                catch LinkFile.Replace.link { return fail("link.authorized_keys_link") }
                catch { return fail("link.authorized_keys_write") }
                problemSet.remove("link.authorized_keys_marks"); m.marksSaid = false
                return nil
            }
        }
        return fail("link.authorized_keys_changed")
    }

    /// Sets the owner's authorized_keys aside before the app first changes it. true when a good copy is in place.
    /// A copy already there counts only when it is the one this Mac recorded (kv `link.aside`, its hash), or reads as an authorized_keys
    /// from before the app. One that does not is never overwritten: the copy goes beside it under a name with the time.
    func setAside(_ old: Data) async -> Bool {
        try? FileManager.default.createDirectory(at: setup.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let recorded = try? await ctx.db.get("link.aside")
        func counts(_ u: URL) -> Bool? {
            switch LinkFile.read(u, most: 8_000_000) {
            case .missing: return nil
            case .failed: return false
            case .data(let d): return LinkFile.hash(d) == recorded || AuthorizedKeys.looksLikeFormer(d)
            }
        }
        var u = asideURL
        switch counts(u) {
        case true?: return true
        case false?:
            u = setup.folder.appending(path: asideURL.lastPathComponent + "-" + String(Int(setup.clock().timeIntervalSince1970)))
            if counts(u) == true { return true }
        case nil: break
        }
        guard LinkFile.createOnce(old, at: u, mode: 0o600) else { return false }
        try? await ctx.db.set("link.aside", LinkFile.hash(old))          // only a help for later checks: the copy itself was read back
        return true
    }

    /// The app's own known_hosts: each trusted Mac's host keys under each of its addresses. An address that more than one trusted card claims
    /// is left out for all of them (`link.address_contested`): one card must not be able to take another Mac's address.
    func syncKnownHosts(_ m: Memory, ids: [String]) {
        var claims: [String: Set<String>] = [:]
        for id in ids { for h in m.known[id]?.card.hosts ?? [] where LinkCheck.isHost(h) { claims[h.lowercased(), default: []].insert(id) } }
        contested = Set(claims.filter { $0.value.count > 1 }.keys)
        if contested.isEmpty { problemSet.remove("link.address_contested") } else { problemSet.insert("link.address_contested") }
        var lines: [String] = []
        for id in ids { guard let c = m.known[id]?.card else { continue }
            let hosts = c.hosts.filter { LinkCheck.isHost($0) && !contested.contains($0.lowercased()) }; guard !hosts.isEmpty else { continue }
            for k in c.hostKeys { if let k = LinkCheck.publicKey(k, types: LinkCheck.hostKeyTypes) { lines.append(hosts.joined(separator: ",") + " " + k.plain) } }
        }
        let d = Data(lines.map { $0 + "\n" }.joined().utf8)
        switch LinkFile.read(knownHostsURL) { case .data(let x) where x == d: problemSet.remove("link.known_hosts_write"); return; case .missing where d.isEmpty: problemSet.remove("link.known_hosts_write"); return; default: break }
        try? FileManager.default.createDirectory(at: setup.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do { try LinkFile.write(d, to: knownHostsURL, mode: 0o600); problemSet.remove("link.known_hosts_write") } catch { problemSet.insert("link.known_hosts_write") }
    }

    // MARK: decisions and the switch

    func decide(_ uuid: String, _ kind: LinkDecision.Kind) async throws {
        guard let me = hereNow() else { throw Failure(.failed, "This Mac's hardware ID could not be read. Nothing was changed.") }
        guard var m = await loadMemory() else { throw Failure(.failed, "The database could not be read. Nothing was changed.", said: Said("link.state_read")) }
        guard LinkCheck.isUUID(uuid), uuid != me.uuid, m.known[uuid] != nil || m.changed[uuid] != nil || m.bad[uuid] != nil || m.decisions[uuid] != nil else {
            throw Failure(.notFound, "No Mac with that hardware ID has a card here.", said: Said("link.unknown_mac", .text(uuid)))
        }
        let now = setup.clock()
        // Adding a removed Mac back only takes the removal away. If its key changed meanwhile, it then shows as key_changed, and saying yes
        // to the new key is a second, separate step.
        if kind == .added, m.decisions[uuid]?.kind != .removed, let c = m.changed[uuid], let k = LinkCheck.mahKey(c.mahKey) {
            do { try await ctx.db.set("link.key." + uuid, k.plain) } catch { throw Failure(.failed, "The new key could not be saved. Nothing was changed.", said: Said("link.state_save")) }
            m.known[uuid] = .init(card: c, joinedAt: now); m.changed[uuid] = nil; m.reportedKey[uuid] = nil
        }
        let d = LinkDecision(kind, at: LinkDecisions.after(m.decisions[uuid]?.at, now: now))
        m.mine[uuid] = d; m.decisions[uuid] = d
        if kind == .removed { m.removedSaid.insert(uuid) } else { m.removedSaid.remove(uuid) }
        m.joinedSaid.remove(uuid)
        let saved = await save(m)
        carry += await doRound(listed)
        let removing = kind == .removed
        if !synced {
            throw Failure(.failed, removing ? "The database could not be read, so the SSH keys file was not changed. This Mac may still let it in." : "The database could not be read, so the SSH keys file was not changed.", said: Said("link.state_read"))
        }
        if let code = authorizedProblem {
            if code == "link.authorized_keys_marks" {
                throw Failure(.failed, "The decision was saved, but the SSH keys file has the app's start mark without its end mark, or the other way round, so it was not changed.", fix: "Look at ~/.ssh/authorized_keys", said: Said(code))
            }
            throw Failure(.failed, removing ? "The decision was saved, but the SSH keys file could not be changed, so this Mac may still let it in." : "The decision was saved, but the SSH keys file could not be changed, so this Mac does not let it in yet.", fix: "Look at ~/.ssh/authorized_keys", said: Said(code))
        }
        if !saved || problemSet.contains("link.state_save") {
            throw Failure(.failed, "The decision is in effect on this Mac, but it could not be saved in the database, so it may be lost when the helper restarts.", said: Said("link.state_save"))
        }
        guard cardHolds(me.uuid, uuid, d) else {
            throw Failure(.failed, removing ? "This Mac no longer lets it in, but the decision could not be written to this Mac's card in iCloud Drive, so the other Macs were not told." : "This Mac lets it in again, but the decision could not be written to this Mac's card in iCloud Drive, so the other Macs were not told.", said: Said("link.card_write"))
        }
    }

    /// Does this Mac's card in the folder hold decision `d` about `uuid` now?
    func cardHolds(_ me: String, _ uuid: String, _ d: LinkDecision) -> Bool {
        guard case .data(let x) = LinkFile.read(cardURL(me), most: 65_536), let c = try? Wire.decoder().decode(LinkCard.self, from: x) else { return false }
        return c.decisions[uuid] == d
    }

    func doSetOn(_ on: Bool) async throws {
        do { try await ctx.db.set("link.on", on ? "1" : "0") } catch { throw Failure(.failed, "The setting could not be saved. Nothing was changed.", said: Said("link.state_save")) }
        if on {
            carry += await doRound(listed)
            if !synced { throw Failure(.failed, "Linking is on, but the database could not be read, so the SSH keys file was not changed.", said: Said("link.state_read")) }
            if let code = authorizedProblem { throw Failure(.failed, "Linking is on, but the SSH keys file could not be changed, so the other Macs are not let in yet.", fix: "Look at ~/.ssh/authorized_keys", said: Said(code)) }
            if problemSet.contains("link.state_save") { throw Failure(.failed, "Linking is on, but the app's state could not be saved in the database.", said: Said("link.state_save")) }
            return
        }
        guard var m = await loadMemory() else { throw Failure(.failed, "Linking is off, but the database could not be read, so the app's lines are still in the SSH keys file.", said: Said("link.state_read")) }
        var ev: [LinkEvent] = []
        if let me = hereNow() {
            let u = cardURL(me.uuid)
            if FileManager.default.fileExists(atPath: u.path) {
                do { try FileManager.default.removeItem(at: u) } catch { throw Failure(.failed, "Linking is off, but this Mac's card could not be taken out of iCloud Drive.", said: Said("link.card_write")) }
            }
        }
        let problem = await syncAuthorized(&m, ids: [], events: &ev)
        let saved = await save(m); carry += ev
        last = LinkStatus(on: false, folder: .off, remoteLoginHere: last?.remoteLoginHere, me: nil, macs: macs(m, now: setup.clock()), at: setup.clock())
        if let problem { throw Failure(.failed, "Linking is off, but the app's lines could not be taken out of the SSH keys file.", fix: "Look at ~/.ssh/authorized_keys", said: Said(problem)) }
        if !saved { throw Failure(.failed, "Linking is off, but the app's state could not be saved in the database.", said: Said("link.state_save")) }
    }

    // MARK: memory and the list

    /// On unless turned off. Throws when the database cannot be read, and then nothing is changed.
    func isOn() async throws -> Bool { try await ctx.db.get("link.on") != "0" }
    func hereNow() -> LinkHere? { if here == nil { here = LinkHere.probe() }; return here }

    /// nil when the database cannot be read just now: starting from nothing would forget every key and decision at the next save.
    /// State that does not decode is kept aside in kv (`link.state.bad.<time>`) and said (`link.state_unreadable`); the engine then starts
    /// from nothing, and the next round takes this Mac's own decisions back from its signed card before that card is written again.
    func loadMemory() async -> Memory? {
        if let memory { return memory }
        let s: String?
        do { s = try await ctx.db.get("link.state") } catch { return nil }
        guard let s else { memory = Memory(); return memory }
        if let m = try? Wire.decoder().decode(Memory.self, from: Data(s.utf8)) { memory = m; return m }
        do { try await ctx.db.set("link.state.bad." + String(Int(setup.clock().timeIntervalSince1970)), s) } catch { return nil }
        problemSet.insert("link.state_unreadable"); stateUnreadable = true
        memory = Memory(); return memory
    }
    /// This Mac's decisions from its own card in the folder, if the card is signed with this Mac's key.
    func ownDecisions(_ me: String, key: String) async -> [String: LinkDecision]? {
        guard case .data(let x) = LinkFile.read(cardURL(me), most: 65_536), let c = try? Wire.decoder().decode(LinkCard.self, from: x), c.uuid == me,
              LinkCheck.mahKey(c.mahKey)?.plain == LinkCheck.mahKey(key)?.plain, let sig = c.sig, let bytes = try? LinkCard.signed(c),
              await signer.verify(bytes, sig: sig, key: c.mahKey, identity: me) else { return nil }
        return c.decisions.filter { $0.key != me }
    }
    /// false when the database did not take it (`link.state_save`). What is in memory stays in effect until the helper restarts.
    @discardableResult
    func save(_ m: Memory) async -> Bool {
        memory = m
        do {
            let d = try Wire.encoder().encode(m)
            try await ctx.db.set("link.state", String(decoding: d, as: UTF8.self))
            problemSet.remove("link.state_save"); return true
        } catch { problemSet.insert("link.state_save"); return false }
    }

    func title(_ m: Memory, _ id: String) -> String { Text.safe(m.changed[id]?.title ?? m.known[id]?.card.title ?? m.bad[id]?.title ?? "", max: 40) }

    func macs(_ m: Memory, now: Date) -> [LinkMac] {
        let ids = Set(m.known.keys).union(m.changed.keys).union(m.bad.keys).subtracting(here.map { [$0.uuid] } ?? [])
        return ids.map { id -> LinkMac in
            let k = m.known[id], ch = m.changed[id], bad = m.bad[id], card = ch ?? k?.card
            let state: LinkMac.State
            if m.decisions[id]?.kind == .removed { state = .removed }
            else if ch != nil { state = .keyChanged }
            else if bad != nil || k == nil { state = .badCard }
            else if m.decisions[id] == nil { state = .joining }       // waiting for the owner: see `isWaiting`
            else if let c = k?.card, now.timeIntervalSince(c.at) > setup.awayAfter { state = .away }
            else if k?.card.remoteLogin == false { state = .needsRemoteLogin }
            // Ready only once it answered over SSH lately, after this Mac trusted its key. Being on the list and having a fresh card is not enough.
            else if listed.contains(id), let a = answered[id], a >= (k?.joinedAt ?? .distantFuture), now.timeIntervalSince(a) <= setup.answeredLately { state = .ready }
            else { state = .joining }
            return LinkMac(id: id, macID: Text.safe(card?.id ?? "", max: 40), title: title(m, id), modelCode: card?.modelCode.map { Text.safe($0, max: 24) }, hosts: card?.hosts.filter { LinkCheck.isHost($0) && !contested.contains($0.lowercased()) } ?? [],
                           state: state, why: isWaiting(m, id) ? Self.waitingWhy : Self.why[state], cardAt: card?.at ?? bad?.at, joinedAt: k?.joinedAt, listed: listed.contains(id), user: card.map(\.user).flatMap { LinkCheck.isUser($0) ? $0 : nil },
                           waiting: isWaiting(m, id) ? true : nil)
        }.sorted { ($0.title, $0.id) < ($1.title, $1.id) }
    }
    /// Stub sentences until Neon writes them (the project’s own notes, Link.state.*).
    static let why: [LinkMac.State: String] = [
        .joining: "Its card was seen. The keys are being put in place.",
        .needsRemoteLogin: "Remote Login is off on that Mac.",
        .away: "Its card has not been written again for more than 3 hours.",
        .keyChanged: "Its card has another key than the first one seen. It is not let in until a person decides.",
        .badCard: "Its card could not be read, or its signature does not match. It is ignored.",
        .removed: "A person removed it. It is not let in.",
    ]
    static let waitingWhy = "Waiting for approval"
}

/// The newest decision about each Mac wins. On the same second, removed wins.
enum LinkDecisions {
    static func newest(_ sets: [[String: LinkDecision]]) -> [String: LinkDecision] {
        var o: [String: LinkDecision] = [:]
        for s in sets { for (k, d) in s { if let e = o[k], e.at > d.at || (e.at == d.at && (e.kind == .removed || d.kind == e.kind)) { continue }; o[k] = d } }
        return o
    }
    /// How far ahead of this Mac's clock a decision may be dated and still count.
    static let ahead: TimeInterval = 600

    /// The newest decision about each Mac, from decisions signed by each Mac (`signer`: whose card, or this Mac for its own).
    /// Not counted: a Mac's word about itself, so a removed Mac cannot add itself back; a decision dated more than 10 minutes ahead of `now`;
    /// and every decision of a Mac whose own newest decision is `removed`, so a removed Mac has no say. That last rule is applied again
    /// until it settles. It starts from the decisions taken in time order (a Mac's word counts only while it is not removed), so a Mac removed
    /// first cannot remove the one that removed it. If it still goes round in a circle, every Mac caught in it counts as removed.
    static func resolve(_ sources: [(signer: String, decisions: [String: LinkDecision])], now: Date) -> [String: LinkDecision] {
        let limit = now.addingTimeInterval(ahead)
        let clean = sources.map { s in (signer: s.signer, decisions: s.decisions.filter { $0.key != s.signer && $0.value.at <= limit }) }
        let signers = Set(clean.map(\.signer))
        func merge(_ without: Set<String>) -> [String: LinkDecision] { newest(clean.filter { !without.contains($0.signer) }.map(\.decisions)) }
        func removed(_ d: [String: LinkDecision]) -> Set<String> { signers.filter { d[$0]?.kind == .removed } }
        // In time order. On the same second, added before removed, as `newest` lets removed win a tie.
        let all = clean.flatMap { s in s.decisions.map { (signer: s.signer, about: $0.key, d: $0.value) } }
            .sorted { ($0.d.at, $0.d.kind == .removed ? 1 : 0, $0.signer, $0.about) < ($1.d.at, $1.d.kind == .removed ? 1 : 0, $1.signer, $1.about) }
        var timed: [String: LinkDecision] = [:]
        for x in all where timed[x.signer]?.kind != .removed { timed = newest([timed, [x.about: x.d]]) }
        var without = removed(timed), seen = [without]
        for _ in 0..<64 {
            let d = merge(without), next = removed(d)
            if next == without { return d }
            if seen.contains(next) { break }
            seen.append(next); without = next
        }
        let caught = seen.reduce(Set<String>()) { $0.union($1) }
        var d = merge(caught)
        for id in caught where d[id]?.kind != .removed {
            if let r = clean.compactMap({ $0.decisions[id] }).filter({ $0.kind == .removed }).max(by: { $0.at < $1.at }) { d[id] = r }
        }
        return d
    }
    /// A whole second, as cards keep it, and later than `previous`, so a decision is never lost to one made in the same second.
    static func after(_ previous: Date?, now: Date) -> Date {
        let t = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        guard let p = previous, t <= p else { return t }
        return Date(timeIntervalSince1970: floor(p.timeIntervalSince1970) + 1)
    }
}
