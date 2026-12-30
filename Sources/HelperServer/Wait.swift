import Foundation
import HelperCore

/// Some connections are always left for other work, however many waits there are.
final class WaitPlaces: @unchecked Sendable {
    private let lock = NSLock(), most: Int; private var taken = 0
    init(_ most: Int = SocketServer.maxConnections - 16) { self.most = most }
    func take() -> Bool { lock.withLock { guard taken < most else { return false }; taken += 1; return true } }
    func give() { lock.withLock { taken -= 1 } }
    var isEmpty: Bool { lock.withLock { taken == 0 } }
}

extension Duration { var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 } }

extension Router {
    func wait(_ args: Args, _ who: Who) async throws -> Answer {
        guard waits.take() else { throw Failure(.limit, "Too many waits. This wait did not start.", fix: "Try again when another wait ends.", retry: "safe") }
        defer { waits.give() }               // also when the caller has hung up
        return try await waited(args, who)
    }
    /// One answer when it is true, or at the deadline. Looks again only when something it depends on was written, so many waits cost nothing.
    /// With a Mac named, that Mac's own helper does the waiting: its readings are the current ones.
    private func waited(_ args: Args, _ who: Who) async throws -> Answer {
        let what = try args.need("what"), up = min(4 * 3600, max(1, try args.num("up_to_s") ?? 90)), start = ContinuousClock.now, end = start.advanced(by: .seconds(up))      // not the clock on the wall, which can be set back
        if what == "need" { return try await waitNeed(args, who, up: up) }
        guard ["drive", "limit", "mac", "sync", "hold", "need"].contains(what) else { throw Failure(.usage, "wait takes drive, limit, mac, sync, hold or need.") }
        var here = who.viaPeer != nil
        if let named = try Self.macName(args, "on") {
            let id = try await resolveMac(named)
            if id != hub.macID {
                guard who.viaPeer == nil else { throw Failure(.usage, "A question from another Mac cannot be passed on again.") }
                return try await wait(on: id, args, who, up, until: end)
            }
            here = true
        }
        var id = what == "sync" ? "sync" : try args.need("id"), holder: String?
        if what == "sync", !(await hub.sync.fresh(75)) { await hub.refreshSync() }
        let first = await hub.fleet(), mine = [first.macs[0]]
        switch what {
        case "drive":
            // On the Mac that was named first: two Macs can each have a drive of that name.
            let low = id.lowercased(), near = mine[0].drives.filter { $0.id == id || $0.name.lowercased() == low || $0.label?.lowercased() == low }
            if here, near.count == 1 { id = near[0].id }
            else { do { id = try await drive(id).id } catch let e as Failure where e.code == .notFound { } }   // a drive never seen before can still arrive under that name
        case "mac": id = try await resolveMac(id)
        case "limit":
            let all = await hub.mergedAccounts(), low = id.lowercased(), hit = all.filter { $0.id == id || $0.displayName.lowercased() == low || Plain.account($0).lowercased() == low || $0.provider.rawValue == low }.filter { !here || $0.signedInOn.contains(first.me) }
            guard hit.count == 1 else { throw hit.isEmpty ? Failure(.notFound, "No account called \(Say.quote(id, max: 40)) is known\(here ? " on this Mac" : "").", fix: "MacAgentHelper show usage") : Failure(.ambiguous, "\(hit.count) accounts match \(Say.quote(id, max: 40)).", fix: "Use an id from: MacAgentHelper show usage --json") }
            id = hit[0].id
        case "hold":
            if await s.power.holdOwner(id) != nil || mine[0].awake?.holds.contains(where: { $0.id == id }) == true { holder = first.me }
            else if !here, let there = try Self.onlyOne(await hub.farHold(id), id) {
                // Only that Mac's own list says whether it is there now. The copy of it here can be older than the hold.
                if there != first.me { return try await wait(on: there, args, who, up, until: end) }
                holder = there
            }
        case "sync": guard await hub.sync.fresh(75) else { throw Failure(.stale, "This Mac's sync has not been read, so its next finish cannot be told from an old one.", fix: "MacAgentHelper show sync", retry: "safe") }
        default: break
        }
        let window = try args.text("window"), syncBefore = await hub.sync.value?.lastFinished
        let parts: Changes.Part = switch what { case "limit": [.accounts, .peers, .config]; case "sync": .sync; case "hold": [.awake, .peers]; case "drive": [.drives, .peers, .other]; default: [.host, .agents, .drives, .peers] }
        var looking = true
        while true {
            if who.isHere { await hub.looked() }
            if what == "drive" { await checkShare(id, here: here) }
            let stamp = hub.changes.stamp(parts), f = await hub.fleet()
            // The first look counts however long it took. After that, true only once the time is up is too late: the Mac may have slept in between.
            if let (text, facts) = try await met(what, id, here, holder, window, syncBefore, f), looking || ContinuousClock.now < end {
                let secs = Int((ContinuousClock.now - start).seconds)
                return Answer(req: "", text: "\(text)\nReady after \(secs < 90 ? "\(secs) s" : "\(secs / 60) min")", facts: facts, data: .object(["met": true, "waited_s": .number(Double(secs))]))
            }
            looking = false; let left = (end - .now).seconds
            guard left > 0 else {
                if what == "hold", hold(id, holder, here: here, f) == nil { return Self.notMet(up, "Couldn’t confirm that hold \(Say.quote(id, max: 40)) ended. Check MacAgentHelper show holds", as: "") }
                return Self.notMet(up, (what == "sync" ? "a sync to end" : "\(what) \(Say.quote(id, max: 40))") + why(what, id, here, f))
            }
            try await hub.changes.next(parts, after: stamp, within: min(left, 60))      // and once a minute in any case
        }
    }
    static func notMet(_ up: Double, _ t: String, as lead: String? = nil) -> Answer {
        let t = (lead ?? "Timed out after \(Int(up)) s waiting for ") + t + "."
        return Answer(req: "", outcome: .notDone, text: t, data: .object(["met": false, "waited_s": .number(up.rounded())]), error: Failure(.notMet, t, fix: "Wait again, or tell the owner: MacAgentHelper report needs-owner <text>", retry: "safe"))
    }

    /// Passed on once. A Mac that is asleep is asked again until the time is up.
    private func wait(on peer: String, _ args: Args, _ who: Who, _ up: Double, until end: ContinuousClock.Instant) async throws -> Answer {
        while true {
            let left = max(1, (end - .now).seconds); var a = args; a["on"] = nil; a["up_to_s"] = .number(left.rounded(.down)); let asked = ContinuousClock.now
            do { return try await fromFar(try await s.sync.call(peer: peer, verb: "wait", args: a, caller: who.caller, timeout: left + 7), peer, who) }
            catch let e as Failure where e.code == .peerDown {
                let rest = (end - .now).seconds; guard rest > 1 else { return Self.notMet(up, Text.safe(e.message, max: 160).trimmingCharacters(in: .init(charactersIn: ".")), as: "Timed out after \(Int(up)) s. ") }
                try await Task.sleep(for: .seconds(min(rest, max(1, 15 - (ContinuousClock.now - asked).seconds))))
            }
        }
    }
    /// A network drive only counts once it has answered just now.
    private func checkShare(_ id: String, here: Bool) async {
        let m = await hub.me(); guard let d = m.drives.first(where: { $0.id == id }), d.kind == .network else { return }
        _ = await hub.works.recent(hub, wait: 8)
    }
    private func why(_ what: String, _ id: String, _ here: Bool, _ f: FleetSnapshot) -> String {
        if what == "limit" { return f.accounts.first { $0.id == id }.map(Say.permission).map { $0.isEmpty ? "" : "." + $0 } ?? "" }
        guard what == "drive", let m = (here ? [f.macs[0]] : f.macs).first(where: { $0.drives.contains { $0.id == id } }) else { return "" }
        return ". It is mounted on \(Text.safe(m.title, max: 30)), but has not answered" + (m.id == f.me ? "" : ". To check it there use --on \(m.id)")
    }
    private func met(_ what: String, _ id: String, _ here: Bool, _ holder: String?, _ window: String?, _ before: Date?, _ f: FleetSnapshot) async throws -> (String, [Fact])? {
        let macs = here ? [f.macs[0]] : f.macs
        switch what {
        case "drive":
            let low = id.lowercased()
            for m in macs where m.state == .live { for d in m.drives where d.id == id || d.name.lowercased() == low || d.label?.lowercased() == low {
                guard await hub.answers(d, on: m, within: 90) == true else { continue }
                return ("\(Say.drive(d)) is on \(Text.safe(m.title, max: 30)), \(Text.bytes(d.freeBytes)) free\(d.kind == .network ? ", and answers" : "").", [Say.fact(d, on: m, me: f.me)]) } }
        case "mac": if let m = f.macs.first(where: { $0.id == id }), m.state == .live { return (Say.macLine(m, isMe: id == f.me), [Say.fact(m, me: f.me)]) }
        case "limit":
            guard let a = f.accounts.first(where: { $0.id == id }), a.hasRoom(below: 90, window: window) else { return nil }
            return ("\(a.provider.title) · Under 90% used. \(Say.limits(a))", [Say.fact(a)])
        case "sync":
            guard let y = f.macs[0].sync, !y.running, let done = y.lastFinished, done > (before ?? .distantPast) else { return nil }
            // Only the Macs this round was for. The copy on this Mac is no other Mac, and a row from an earlier round is no news.
            let failed = { (r: SyncStatus.PeerSync) in r.error != nil || !r.reachable }, own = y.perPeer.filter { $0.id == f.me && failed($0) }.map { Text.safe($0.id, max: 30) }
            let others = y.perPeer.filter { $0.id != f.me && y.asked?.contains($0.id) != false }, bad = others.filter(failed).map { Text.safe($0.id, max: 30) } + own
            guard others.isEmpty ? own.isEmpty : !others.allSatisfy(failed) else { throw Failure(.notMet, "The sync on \(Text.safe(f.macs[0].title, max: 30)) ended, but \(others.isEmpty ? "its chats were not copied" : "reached no other Mac"). Not synced: \(bad.joined(separator: ", ")).", fix: "MacAgentHelper show sync", retry: "safe") }
            return ("Sync ended on \(Text.safe(f.macs[0].title, max: 30)). \(Text.safe(y.message, max: 200))" + (bad.isEmpty ? "" : " Not synced: \(bad.joined(separator: ", "))."), [await hub.reading("sync")])
        case "hold":
            let scope = holder.map { h in macs.filter { $0.id == h } } ?? macs
            if hold(id, holder, here: here, f) == false {
                let facts = await readings("holds", scope)
                if !facts.isEmpty, facts.allSatisfy({ $0.state == .live }) { return ("No active hold \(id).", facts) }
            }
        default: break
        }
        return nil
    }
    /// Is this hold or session still there? Nil: the Mac it is on, or was last seen on, has not said lately.
    static func hold(_ id: String, _ on: String?, _ f: FleetSnapshot) -> Bool? {
        func has(_ m: MacSnapshot) -> Bool { m.awake.map { $0.holds.contains { $0.id == id } || $0.report?.reasons.contains { $0.id == id } == true } ?? false }
        let macs = f.macs.filter { on == nil || $0.id == on }
        if macs.contains(where: { has($0) && Say.holdsCurrent($0, local: $0.id == f.me) }) { return true }
        // This Mac must have read its own list. Another one counts when it was named, or when it had this hold before it went quiet.
        return macs.contains { m in
            !Say.holdsCurrent(m, local: m.id == f.me) && (m.id == f.me || on != nil || has(m))
        } ? nil : false
    }
    /// The same, when nobody is known to have it: then every Mac has to say so.
    private func hold(_ id: String, _ holder: String?, here: Bool, _ f: FleetSnapshot) -> Bool? {
        var f = f; if here { f.macs = [f.macs[0]] }
        let on = here ? f.me : holder, v = Self.hold(id, on, f)
        return v == false && on == nil && f.macs.contains { $0.id != f.me && !Say.holdsCurrent($0, local: false) } ? nil : v
    }
}
