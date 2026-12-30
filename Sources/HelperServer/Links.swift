import Foundation
import HelperCore

/// What the helper keeps of linking between rounds. LinkKit keeps the rest.
actor LinkState {
    private(set) var last: LinkStatus?
    private var busy = false, again = false
    /// Macs that could not be taken off the list, such as while the VPN goes through them. Said in the log once, and tried again every round.
    private var stuck: Set<String> = []
    /// One round at a time. A round asked for while one runs makes one more after it, not two at once.
    func start() -> Bool { if busy { again = true; return false }; busy = true; return true }
    func next() -> Bool { if again { again = false; return true }; busy = false; return false }
    func keep(_ s: LinkStatus) { last = s }
    /// true the first time a Mac could not be taken off.
    func stuck(_ mac: String) -> Bool { stuck.insert(mac).inserted }
    func unstuck(_ mac: String) { stuck.remove(mac) }
}

/// What the helper keeps about a Mac on the list that has a card, in kv `link.joined.<hardware ID>`.
struct LinkMark: Codable, Sendable, Equatable {
    /// The ways the link last wrote for it. nil: not the link's to change, because a person put it on the list or changed them.
    var hosts: [String]?
    /// "A new Mac joined" was raised for it.
    var told: Bool
    /// It was seen on the list. Taken off afterwards by somebody, it is not put back until a person adds it again.
    var on: Bool
}
private struct LinkPlan {
    var join: [LinkMac] = [], hosts: [(mac: String, hosts: [String])] = [], drop: [PeerSpec] = [], marks: [(mac: String, mark: LinkMark)] = []
    var isEmpty: Bool { join.isEmpty && hosts.isEmpty && drop.isEmpty && marks.isEmpty }
}
private struct LinkDone: Sendable { var before: [PeerSpec], added: [PeerSpec] = [], moved: [PeerSpec] = [], dropped: [PeerSpec] = [] }

/// The notices linking raises. The app finds the words and the button by `ref`: the project’s own notes, Link.notice.*.
enum LinkNotice {
    static func joined(_ mac: String) -> String { "link.joined/" + mac }            // Link.notice.joined.*, with Link.notice.remove: link-remove {mac}
    static func keyChanged(_ mac: String) -> String { "link.key_changed/" + mac }   // Link.notice.keyChanged.*, decided in Settings, Macs
    static func waiting(_ mac: String) -> String { "link.waiting/" + mac }          // Link.notice.waiting.*, with Link.notice.allow: link-readd {mac}
    /// The ref as raised: the kind and the hardware ID, then the Mac's name, so the app can name it in its own words. Cleared by the first two parts.
    static func named(_ ref: String, _ title: String) -> String { let t = Text.safe(title, max: 40); return t.isEmpty ? ref : ref + "/" + t }
    static func matches(_ ref: String?, _ base: String) -> Bool { guard let ref else { return false }; return ref == base || ref.hasPrefix(base + "/") }
    static func asker(_ mac: String) -> NeedStore.Asker { .init(key: "helper/link/" + mac, isCertain: true, by: NeedItem.helper, via: nil, claimed: false) }
}

/// A refusal with its code for `said`, so the app can say it in its own language (CONTRACT, "Sentences in other languages").
/// The code goes in the answer's `data.said`, beside the English text.
struct LinkRefusal: Error {
    var failure: Failure, said: Said
    init(_ code: ErrorCode, _ text: String, _ said: Said, fix: String? = nil) { failure = Failure(code, text, fix: fix, said: said); self.said = said }
    func answer(_ id: String) -> Answer { Self.answer(id, failure) }
    /// LinkKit's own failure, with its code for `said` beside the English, as a refusal.
    static func answer(_ id: String, _ f: Failure) -> Answer { Answer(req: id, outcome: .notDone, text: f.message, data: f.said.map { .object(["said": Wire.value($0)]) }, error: f) }
    static let notBuilt = LinkRefusal(.failed, "Linking is not built in this version. Nothing was changed.", Said("link.not_built"))
    static let off = LinkRefusal(.notMet, "Linking through iCloud is turned off on this Mac. Nothing was changed.", Said("link.off"), fix: "agentbar setup set macs.icloud=on --owner-said \"…\"")
}

extension Hub {
    /// When each Mac on the list, by hardware ID, last answered with a live reading over SSH: the proof linking needs before it says `ready`.
    func linkAnswers(_ list: [PeerSpec]) -> [String: Date] {
        var o: [String: Date] = [:]
        for m in peers.value ?? [] { if let u = list.first(where: { $0.id == m.id })?.uuid, let at = lastReply(m) { o[u] = at } }
        return o
    }
}

/// Linking Macs through iCloud, as the helper sees it: the rounds, what they bring, the verbs and the facts.
/// LinkKit does the work behind `LinkService`. Design: the project’s own notes. Contract: docs/CONTRACT.md, "Linking Macs".
extension Router {
    // MARK: Rounds
    /// About once a minute, and after a wake or a change of network. Nothing but the switch while linking is off here.
    /// Each round brings the list in line with the status as it is then: a missed or failed event is made good in the next round.
    func linkRound() async {
        guard let link = s.link, await linking.start() else { return }
        repeat {
            await alignLink()
            guard await ctx.config.value.linkOn else { await linking.keep(await link.status()); continue }
            let peers = await ctx.config.value.peers, listed = Set(peers.compactMap(\.uuid))
            let events = await link.round(listed: listed, answered: await hub.linkAnswers(peers)); await linking.keep(await link.status())
            for e in events { await take(e) }
            await settleList(link)
            await tellJoined()
        } while await linking.next()
    }
    /// The settings are the one truth about the switch. LinkKit's own switch follows them, also after a helper that stopped between the two.
    /// Waits for a set-up change of the switch to finish. A failure is tried again next time.
    func alignLink() async {
        guard let link = s.link else { return }
        let ids: Set = ["macs.icloud"]
        do { try await hub.desk.begin(ids) } catch { Self.logLink("switch_busy", ""); return }
        let want = await ctx.config.value.linkOn, st = await link.status()
        if st.on != want {
            do { try await link.setOn(want); Self.logLink(want ? "switch_on" : "switch_off", "") }
            catch { Self.logLink("switch_failed", "", (error as? Failure)?.message ?? "\(error)") }
        }
        await hub.desk.end(ids)
    }
    /// In the daemon's log, with the time first. A hardware ID is shortened, and a title is outside text.
    static func logLink(_ what: String, _ mac: String, _ title: String = "") {
        print("\(Date().formatted(.iso8601)) link.\(what) mac=\(Text.shortHash(mac))\(title.isEmpty ? "" : " " + Say.quote(title, max: 40))")
    }
    /// Events are for the log and the notices. What goes on or off the list comes from the status, in `settleList`.
    private func take(_ e: LinkEvent) async {
        Self.logLink(e.kind.rawValue, e.mac, e.title)
        switch e.kind {
        case .keyChanged: await linkNotice(e.mac, ref: LinkNotice.named(LinkNotice.keyChanged(e.mac), e.title), "The key of \(Say.quote(e.title, max: 40)) changed. It is not let in until you decide in Settings, Macs.")
        case .waiting: await linkNotice(e.mac, ref: LinkNotice.named(LinkNotice.waiting(e.mac), e.title), "\(Say.quote(e.title, max: 40)) was found in iCloud and is waiting for approval.\nApprove it if it is yours, or remove it if not, in Settings > Macs.")
        case .removed: await clearLinkNotices(e.mac)
        // The other Macs no longer let this one in. The list stays as it is, and nothing joins until this Mac is trusted again.
        case .removedHere: try? await ctx.db.set(Self.removedHereKey, "1")
        case .joined: _ = try? await ctx.db.run("DELETE FROM kv WHERE k=?", [.text(Self.removedHereKey)])     // only a Mac that trusts the others hears of one joining
        default: break
        }
    }
    static let removedHereKey = "link.removed_here"
    func isRemovedHere() async -> Bool { (try? await ctx.db.get(Self.removedHereKey)) == "1" }

    /// The Macs whose card can be trusted from here.
    static let trusted: Set<LinkMac.State> = [.ready, .joining, .needsRemoteLogin, .away]
    /// What the status asks of the list: Macs to put on it, ways to bring up to date, removed Macs to take off, and what to keep about each.
    private func plan(_ st: LinkStatus) async -> LinkPlan {
        let cfg = await ctx.config.value, blocked = await isRemovedHere(); var p = LinkPlan()
        for m in st.macs {
            let peer = cfg.peers.first { $0.uuid == m.id }, mark = await linkMark(m.id)
            if m.state == .removed { if let peer { p.drop.append(peer) }; continue }
            guard Self.trusted.contains(m.state), !m.isWaiting else { continue }       // waiting for the owner: not let in, so not reached
            let hosts = Self.linkHosts(m)
            guard let peer else {
                // A Mac that was on the list and was taken off by somebody stays off until a person adds it again.
                if !blocked, mark?.on != true, !hosts.isEmpty { p.join.append(m) }
                continue
            }
            var k = mark ?? LinkMark(hosts: nil, told: true, on: true)      // on the list from before: its ways are not the link's
            k.on = true; if let h = k.hosts, h != peer.hosts { k.hosts = nil }       // changed by hand: never again by the link
            if k != mark { p.marks.append((m.id, k)) }
            if let h = k.hosts, !hosts.isEmpty, hosts != h { p.hosts.append((m.id, hosts)) }
        }
        return p
    }
    /// Brings the list in line with the status. The status is read again once nobody else is changing the list,
    /// so a removal that finished while this waited is never undone.
    private func settleList(_ link: LinkService) async {
        guard !(await plan(await link.status())).isEmpty else { return }
        let done: LinkDone
        do {
            done = try await changingList {
                var done = LinkDone(before: await ctx.config.value.peers)
                guard await ctx.config.value.linkOn else { return done }
                let now = await link.status(); await linking.keep(now)
                let p = await plan(now)
                for (mac, k) in p.marks { await setLinkMark(mac, k) }
                for peer in p.drop {
                    guard let u = peer.uuid else { continue }
                    do { try await dropPeer(peer); done.dropped.append(peer); await linking.unstuck(u); await setLinkMark(u, nil); Self.logLink("unlisted", u, peer.title) }
                    catch { if await linking.stuck(u) { Self.logLink("unlist_failed", u, (error as? Failure)?.message ?? "\(error)") } }
                }
                let was = await ctx.config.value; var list = was.peers, c = was
                for m in p.join where !list.contains(where: { $0.uuid == m.id }) {
                    c.peers = list; let t = Text.safe(m.title, max: 40)
                    let peer = PeerSpec(id: Self.freeID(m, c), title: t.isEmpty ? m.macID : t, hosts: Self.linkHosts(m), syncChats: false, uuid: m.id)
                    list.append(peer); done.added.append(peer)
                    await setLinkMark(m.id, LinkMark(hosts: peer.hosts, told: await linkMark(m.id)?.told ?? false, on: false))       // before the list: a stop in between is made good next round
                }
                for h in p.hosts { if let i = list.firstIndex(where: { $0.uuid == h.mac }) { list[i].hosts = h.hosts; done.moved.append(list[i]) } }
                guard list != was.peers else { return done }
                do {
                    try await s.sync.replacePeers(list)
                    for peer in done.added + done.moved { if let u = peer.uuid, var k = await linkMark(u) { k.hosts = peer.hosts; k.on = true; await setLinkMark(u, k) } }
                } catch { Self.logLink("add_failed", "", (error as? Failure)?.message ?? "\(error)"); done.added = []; done.moved = [] }
                return done
            }
        } catch { Self.logLink("list_busy", "", (error as? Failure)?.message ?? "\(error)"); return }
        for p in done.dropped { if let u = p.uuid { await clearLinkNotices(u) } }
        guard !(done.added.isEmpty && done.moved.isEmpty && done.dropped.isEmpty) else { return }
        await hub.refreshConfig()
        for p in done.added { await hub.log("mac", "\(Text.safe(p.title, max: 30)) added."); Self.logLink("added", p.uuid ?? "", p.title) }
        for p in done.moved { Self.logLink("ways_changed", p.uuid ?? "", p.title) }
        await noteMacs(done.before)
        for p in done.added { if let u = p.uuid { await tellJoined(u, p.title) } }
        let h = hub; Task(executorPreference: Lanes.work) { await h.refreshSync(); await h.refreshPeers() }
    }
    /// "A new Mac joined", once per Mac: also for one put on the list just before the helper stopped.
    private func tellJoined() async {
        for p in await ctx.config.value.peers { if let u = p.uuid, let k = await linkMark(u), k.on, !k.told { await tellJoined(u, p.title) } }
    }
    private func tellJoined(_ mac: String, _ title: String) async {
        guard var k = await linkMark(mac), !k.told else { return }
        await linkNotice(mac, ref: LinkNotice.named(LinkNotice.joined(mac), title), "A new Mac joined through iCloud: \(Say.quote(title, max: 40)). If you did not add it, remove it.")
        k.told = true; await setLinkMark(mac, k)
    }
    func linkMark(_ mac: String) async -> LinkMark? {
        guard let v = try? await ctx.db.get("link.joined." + mac) else { return nil }
        return try? Wire.decoder().decode(LinkMark.self, from: Data(v.utf8))
    }
    func setLinkMark(_ mac: String, _ k: LinkMark?) async {
        if let k, let d = try? Wire.encoder().encode(k) { try? await ctx.db.set("link.joined." + mac, String(decoding: d, as: UTF8.self)) }
        else { _ = try? await ctx.db.run("DELETE FROM kv WHERE k=?", [.text("link.joined." + mac)]) }
    }
    /// Takes one Mac off the list, at once, also when it is asleep. Refused while the VPN goes through it. No files are deleted on either Mac.
    func dropPeer(_ p: PeerSpec) async throws {
        let vpn = await ctx.config.value.proxy
        guard vpn.kind != "ssh" || vpn.endpoint != p.id else { throw Failure(.notMet, "The VPN uses \(p.id). It was not removed.", fix: "Choose another connection first: agentbar vpn configure") }
        defer { let h = hub; Task(executorPreference: Lanes.work) { await h.refreshSync(); await h.refreshPeers() } }
        do { try await s.sync.removePeer(p.id) } catch { await hub.refreshConfig(); if await !ctx.config.value.peers.contains(where: { $0.id == p.id }) { await hub.forgetPeer(p.id) }; throw error }
        await hub.refreshConfig(); await hub.forgetPeer(p.id); await hub.log("mac", "\(p.id) removed from the list.")
        try await forgetSharing(p.uuid)
    }
    /// A change to the list nobody asked for in a request waits for one somebody is making, as set-up does.
    func changingList<T: Sendable>(_ go: () async throws -> T) async throws -> T {
        let ids: Set = ["macs.others"]; try await hub.desk.begin(ids)
        do { let v = try await go(); await hub.desk.end(ids); return v } catch { await hub.desk.end(ids); throw error }
    }
    /// The list of changes in set-up shows it, as it shows peer-add and peer-remove.
    private func noteMacs(_ before: [PeerSpec]) async {
        let after = await ctx.config.value.peers; guard before != after else { return }
        let share = (try? await sharing()) ?? ChatConsent.State()
        let c = SetupChange(by: NeedItem.helper, person: false, run: nil, what: "link", fields: [.init("macs.others", before: .array(before.map { SetupPicture.value($0, sharing: share) }), after: .array(after.map { SetupPicture.value($0, sharing: share) }))])
        do { try await hub.setupStore.save(c, keep: [], touched: ["macs.others"]); await hub.desk.made(["macs.others"]) } catch { Self.logLink("change_not_noted", "", "\(error)") }
        await refreshSetup()
    }

    /// The ways to that Mac its card gives, best first, as `user@address` when the card names its login. A way is one plain SSH name.
    /// At most 6, as a Mac on the list can have.
    static func linkHosts(_ m: LinkMac) -> [String] {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:@[]%"))
        let user = m.user.flatMap { u in !u.isEmpty && u.first != "-" && u.unicodeScalars.allSatisfy({ $0.isASCII && plain.contains($0) && $0 != "@" }) ? u : nil }
        var out: [String] = []
        for h in m.hosts.map({ $0.trimmingCharacters(in: .whitespaces) }).map({ h in user != nil && !h.contains("@") ? user! + "@" + h : h }) where (1...200).contains(h.utf8.count) && h.first != "-" && h.unicodeScalars.allSatisfy({ $0.isASCII && plain.contains($0) }) && !out.contains(h) { out.append(h) }
        return Array(out.prefix(6))
    }
    /// The id that Mac gives itself, as peer-add would choose it. Another Mac on the list, or this one, keeps its own.
    static func freeID(_ m: LinkMac, _ c: Config) -> String {
        var id = String(Text.slug(m.macID).prefix(40)); if id.isEmpty { id = String(Text.slug(m.title).prefix(40)) }; if id.isEmpty { id = "mac-" + Text.shortHash(m.id) }
        if ["all", "me", "original"].contains(id) || id == c.macID || c.peers.contains(where: { $0.id == id }) { id += "-" + Text.shortHash(m.id) }
        return id
    }

    // MARK: Notices
    private func linkNotice(_ mac: String, ref: String, _ text: String) async {
        let cfg = await ctx.config.value, desk = await hub.needDesk()
        do { _ = try await hub.needs.raise(.init(text: text, asker: LinkNotice.asker(mac), ref: ref, kind: NeedItem.asked, to: cfg.notify ? desk.sendsTo : nil), limit: nil) }
        catch { Self.logLink("notice_failed", mac, "\(error)") }
        await hub.reloadNeeds()
    }
    /// A Mac that is gone, or decided about, needs nothing more.
    func clearLinkNotices(_ mac: String, only: [String]? = nil) async {
        let refs = only ?? [LinkNotice.joined(mac), LinkNotice.keyChanged(mac), LinkNotice.waiting(mac)]
        guard let open = try? await hub.needs.open() else { return }
        for r in open where refs.contains(where: { LinkNotice.matches(r.item.ref, $0) }) { _ = try? await hub.needs.clear(r.item.id, why: "met") }
        await hub.reloadNeeds()
    }

    // MARK: Verbs
    /// `links` (read, any caller) → LinkStatus.
    func links() async throws -> Answer {
        guard let link = s.link else { return LinkRefusal.notBuilt.answer("") }
        var st = await link.status(); await linking.keep(st)
        if await isRemovedHere(), !st.problems.contains(Self.removedHereKey) { st.problems.append(Self.removedHereKey) }      // the others no longer let this Mac in
        return Answer(req: "", text: Self.words(st), data: Wire.value(st), next: st.macs.isEmpty ? [] : ["agentbar links --json"])
    }
    /// `link-remove` {mac} and `link-readd` {mac}: a person, or Manage with the owner's words (AccessTable).
    /// What LinkKit could not do comes back as it said it, with its `said`, never as done.
    func linkAct(_ id: String, _ verb: String, _ args: Args) async throws -> Answer {
        do {
            guard let link = s.link else { throw LinkRefusal.notBuilt }
            let named = try args.need("mac", max: 80)
            guard await ctx.config.value.linkOn else { throw LinkRefusal.off }
            let now = await link.status(); await linking.keep(now)
            let (mac, title) = try await whichMac(named, now)
            if verb == "link-remove" {
                // The list is held already, as for peer-remove (`noting`), so a round cannot put it back on between the decision and the list.
                let listed = await ctx.config.value.peers.first { $0.uuid == mac }, vpn = await ctx.config.value.proxy
                if let p = listed, vpn.kind == "ssh", vpn.endpoint == p.id { throw Failure(.notMet, "The VPN uses \(p.id). It was not removed.", fix: "Choose another connection first: agentbar vpn configure") }
                try await link.remove(mac); Self.logLink("remove", mac, title)
                var left: Failure?
                if let p = listed { do { try await dropPeer(p) } catch { left = (error as? Failure) ?? Failure(.failed, Text.safe("\(error)", max: 200)) } }
                await clearLinkNotices(mac)
                if let f = left {
                    return Answer(req: id, outcome: .partial, text: "\(Say.quote(title, max: 40)) is no longer let in here, but it is still on the list: \(Text.safe(f.message, max: 160)) The next round tries again.", data: Wire.value(await link.status()), next: ["agentbar links"])
                }
                await setLinkMark(mac, nil)
                return Answer(req: id, text: "Removed \(Say.quote(title, max: 40)). It is no longer let in here, and your other Macs follow within a minute.", data: Wire.value(await link.status()))
            }
            try await link.readd(mac); Self.logLink("readd", mac, title)
            // Added again by a person: a Mac that was taken off the list may go back on it.
            if await !ctx.config.value.peers.contains(where: { $0.uuid == mac }) { await setLinkMark(mac, nil) }
            let after = await link.status(); await linking.keep(after)
            // A removed Mac whose key changed meanwhile: adding it back only took the removal away. It is still not let in until a person
            // says yes to the new key (link-readd again, Trust in Settings, Macs), so its warning stays and the answer says so.
            if after.macs.first(where: { $0.id == mac })?.state == .keyChanged {
                let warning = "The key of \(Say.quote(title, max: 40)) changed. It is not let in until you decide in Settings, Macs."
                await linkNotice(mac, ref: LinkNotice.named(LinkNotice.keyChanged(mac), title), warning)
                Task(executorPreference: Lanes.work) { await self.linkRound() }
                return Answer(req: id, text: warning, data: Wire.value(after), next: ["agentbar link-readd \(mac)"])
            }
            await clearLinkNotices(mac, only: [LinkNotice.keyChanged(mac), LinkNotice.waiting(mac)])
            Task(executorPreference: Lanes.work) { await self.linkRound() }
            // Approved: a Mac that was waiting for the owner.
            if now.macs.first(where: { $0.id == mac })?.isWaiting == true {
                return Answer(req: id, text: "\(Say.quote(title, max: 40)) is approved and allowed on this Mac.\nYour other Macs will also allow it.\nIt will appear in the list after the next check.", data: Wire.value(after))
            }
            return Answer(req: id, text: "\(Say.quote(title, max: 40)) is let in again. It goes back on the list after the next round.", data: Wire.value(after))
        } catch let r as LinkRefusal { return r.answer(id) }
        catch let f as Failure where f.said != nil { return LinkRefusal.answer(id, f) }
    }
    /// Has this Mac on the list a link: a card that is, or was, trusted from here? Then removing it reaches every Mac.
    func isLinked(_ uuid: String?) async -> Bool {
        guard let uuid, let link = s.link else { return false }
        return await link.status().macs.contains { $0.id == uuid && (Self.trusted.contains($0.state) || $0.state == .keyChanged) }
    }
    /// A Mac by its hardware ID, the id it gives itself, its id on the list or its title. Never a guess between two.
    private func whichMac(_ named: String, _ st: LinkStatus) async throws -> (mac: String, title: String) {
        let peer = await ctx.config.value.peers.first { $0.id == named }
        var hits = st.macs.filter { $0.id == named || $0.macID == named || ($0.id == peer?.uuid && peer?.uuid != nil) }
        if hits.isEmpty { hits = st.macs.filter { $0.title.lowercased() == named.lowercased() } }
        if hits.count > 1 { throw Failure(.ambiguous, "More than one Mac matches \(Say.quote(named, max: 30)). Nothing was changed.", fix: "Use its id from agentbar links --json.") }
        if let m = hits.first { return (m.id, m.title) }
        // On the list with a hardware ID, and no card to be seen now: a decision is still kept for it.
        if let p = peer, let u = p.uuid { return (u, p.title) }
        throw LinkRefusal(.notFound, "No Mac called \(Say.quote(named, max: 40)) in the cards. Nothing was changed.", Said("link.unknown_mac", .text(Text.safe(named, max: 40))), fix: "agentbar links")
    }

    /// For agentbar, which stays English.
    static func words(_ st: LinkStatus) -> String {
        let login = st.remoteLoginHere.map { $0 ? "on" : "off" } ?? "not known"
        var l = ["Linking through iCloud is \(st.on ? "on" : "off") here. iCloud folder: \(st.folder.rawValue.replacingOccurrences(of: "_", with: " ")). Remote Login here: \(login)."]
        if st.problems.contains(removedHereKey) { l.append("Your other Macs removed this Mac, so they no longer let it in. Add it again on one of them.") }
        if st.macs.isEmpty { l.append("No other Mac's card has been seen yet.") }
        for m in st.macs {
            let state = m.isWaiting ? "waiting for approval" : m.state.rawValue.replacingOccurrences(of: "_", with: " ")
            l.append("\(Say.quote(m.title, max: 30)) (\(Text.safe(m.macID, max: 40))): \(state)\(m.listed ? ", on the list" : "")." + (m.why.map { " " + Text.safe($0, max: 160) } ?? ""))
        }
        return l.joined(separator: "\n")
    }
    /// For facts.json: states and counts only. No keys, no addresses, no names.
    func linkFacts() async -> JSONValue? {
        guard s.link != nil, let st = await linking.last else { return nil }
        var states: [String: JSONValue] = [:]; for m in st.macs { states[m.state.rawValue] = .number((states[m.state.rawValue]?.double ?? 0) + 1) }
        return .object(["on": .bool(st.on), "folder": .string(st.folder.rawValue), "remoteLoginHere": st.remoteLoginHere.map(JSONValue.bool) ?? .null,
                        "macs": .number(Double(st.macs.count)), "listed": .number(Double(st.macs.filter(\.listed).count)), "states": .object(states), "at": Wire.value(st.at)])
    }
}
