import Foundation
import HelperCore

/// `MacAgentHelper update`. Anybody may look. An agent's request to install waits for a person's click, unless a person chose that agents may install.
/// The result is said for each Mac, and the request goes on after this helper was replaced by the new one.
extension Hub {
    /// What an update waits for on this Mac. The installer asks once more just before it stops the helper.
    func updateBusy(_ now: Date = Date()) -> [UpdateBusy] {
        var out: [UpdateBusy] = []
        if running("backup") || backup.value?.running == true { out.append(.init(.saving)) }
        if running("sync") || sync.value?.running == true { out.append(.init(.syncing)) }
        if running("carry") { out.append(.init(.carrying)) }
        if isMovingAny || storage.value?.stores.contains(where: { $0.phase == .copying || $0.phase == .verifying }) == true { out.append(.init(.moving)) }
        for h in awake.value?.holds ?? [] where h.by != "owner" && h.until > now { out.append(.init(.hold, what: "\(Text.safe(h.id, max: 40)) by \(Say.tool(h.by))", until: h.until)) }
        return out
    }
    func setUpdate(_ g: UpdateGlance) { guard update != g else { return }; update = g; changes.bump(.other) }
}

private enum UpdateWords {
    static func why(_ r: UpdateReason) -> String { switch r {
        case .owner: "waits for a person to click Update in Mac Agent Helper"
        case .switching: "our installer is at work there now"
        case .saving: "chats are being saved"; case .syncing: "a sync is running"; case .moving: "files are being moved"; case .carrying: "saved chats are being carried"
        case .hold: "an agent keeps it awake for a job"; case .busy: "a copy or a move is under way"
        case .agentsOff: "agents may not install updates there. A person can click Update on that Mac, or allow it in Settings, General"
        case .lower: "a newer version is there already"; case .signature: "the signature of the download is wrong"; case .team: "it is not signed by the team that signed the installed app"
        case .notChecked: "Apple has not checked this copy"; case .feed: "the list of versions could not be used"; case .offline: "the download page did not answer"; case .cutOff: "the download was cut off"
        case .space: "there is not enough free space"; case .oldSystem: "it needs a newer macOS"; case .signedOut: "nobody is signed in at its desktop"; case .loginItems: "macOS holds the helper back in Login Items"
        case .noAnswer: "the new helper did not answer"; case .putBackBefore: "this version was put back there before"; case .other: "see the helper's log"
    } }
    static func line(_ m: UpdateMac) -> String {
        let t = Text.safe(m.title, max: 40), to = m.to ?? "", why = m.reason.map { ": " + Self.why($0) } ?? ""
        return switch m.result {
        case .updated: "\(t): updated to \(to). The new helper answers."
        case .current: "\(t): already current."
        case .away: "\(t): away. It did not answer, so nothing was done there."
        case .waiting: "\(t): waiting\(why)."
        case .putBack: "\(t): put back\(why). The earlier version runs again."
        case .refused: "\(t): refused\(why). Nothing was changed."
        case .unfinished: "\(t): not finished\(why)."
        }
    }
}

extension Router {
    private static let noSource = Failure(.notMet, "This copy of the app has no address for new versions, so nothing was asked and nothing was changed.", fix: "MacAgentHelper install --on NAME sends the installed version to another Mac.")
    func noteUpdate() async { await hub.setUpdate(updates.glance(ctx.config.value.updates)) }

    /// The Macs that are meant: one, all, or this one.
    private func meant(_ args: Args, all first: Bool) async throws -> [(id: String, title: String, peer: PeerSpec?)] {
        let c = await ctx.config.value, every = [(id: hub.macID, title: c.macTitle, peer: PeerSpec?.none)] + c.peers.map { (id: $0.id, title: $0.title, peer: Optional($0)) }
        guard let on = try Self.macName(args, "on") else { return first ? every : [every[0]] }
        if on == "all" { return every }; let id = try await resolveMac(on); return every.filter { $0.id == id }
    }
    private func seen(_ macs: [(id: String, title: String, peer: PeerSpec?)]) async -> [String: MacSnapshot] {
        var out = [hub.macID: await hub.me()]; let far = Set(macs.map(\.id)).subtracting([hub.macID]); guard !far.isEmpty else { return out }
        await withTaskGroup(of: MacSnapshot?.self) { g in for id in far { g.addTask { await self.s.sync.snapshot(of: id, deadline: 8) } }; for await m in g { if let m { out[m.id] = m } } }; return out
    }

    // MARK: Looking
    func updateLook(_ args: Args, _ who: Who) async throws -> Answer {
        let action = try args.text("action") ?? "check"; guard ["check", "status"].contains(action) else { throw Failure(.usage, "Use update --check, update status or update. Nothing was done.", fix: "MacAgentHelper update --help") }
        guard who.viaPeer == nil else { throw Failure(.usage, "Ask on the Mac you are on. Its helper asks the others.") }
        if action == "status" { return await updateStatus() }
        guard updates.source != nil else { throw Self.noSource }
        let trouble = await updates.check(); await noteUpdate()
        let state = await updates.state, macs = try await meant(args, all: true), now = await seen(macs), newest = state.item
        // The version to offer: the newest one, or this Mac's own when it is newer than the list.
        let target = newest.map { UpdateBuild.isNewer(updates.build, than: $0.build) ? updates.build : $0.build } ?? updates.build
        var lines: [String] = [], rows: [JSONValue] = [], behind = false, facts: [Fact] = []
        if let i = newest { lines.append("Newest: \(Text.safe(i.version, max: 20)) (\(i.build))\(i.published.map { ", from \(Say.clock($0))" } ?? "").\(trouble == nil ? "" : " The list could not be read again just now: \(UpdateWords.why(trouble!)).")") }
        else { lines.append(trouble.map { "No list of versions: \(UpdateWords.why($0)). Nothing was changed." } ?? "The list has no version for this Mac.") }
        for m in macs {
            let x = now[m.id], live = m.id == hub.macID || x?.state == .live, g = x?.update, title = Text.safe(m.title, max: 40), old = g.map { UpdateBuild.isNewer(target, than: $0.build) } ?? true
            let busy = live ? (m.id == hub.macID ? await hub.updateBusy() : g?.busy ?? Self.oldBusy(x)) : []
            let version = g.map { "\(Text.safe($0.version, max: 20)) (\($0.build))" } ?? "a version from before updates"
            lines.append(!live ? "\(title): away\(g.map { ", last seen with \(Text.safe($0.version, max: 20)) (\($0.build))" } ?? "")." : !old ? "\(title): \(version), current." : "\(title): \(version), can be updated. " + (busy.isEmpty ? "Now is a safe time." : "Not now: " + busy.map { UpdateWords.why($0.reason) + ($0.what.map { " (\($0))" } ?? "") }.joined(separator: ", ") + "."))
            behind = behind || live && old
            rows.append(.object(["id": .string(m.id), "title": .string(title), "answers": .bool(live), "installed": g.map { .string($0.build) } ?? .null, "installed_version": g.map { .string($0.version) } ?? .null, "current": live || g != nil ? .bool(!old) : .null,
                                 "safe_now": live ? .bool(busy.isEmpty) : .null, "waits_for": Wire.value(busy), "agents_may_install": g.map { .bool($0.agents) } ?? .null]))
            facts.append(Fact(what: "update", id: m.id, state: live ? .live : .lastKnown, ageSeconds: x.map { max(0, Int(Date().timeIntervalSince($0.takenAt))) }, src: "helper", values: ["title": .string(title)]))
        }
        let isNew = newest.map { UpdateBuild.isNewer($0.build, than: updates.build) || behind } ?? false
        if isNew, let a = newest?.agents, !a.isEmpty { lines.append("For agents:"); lines += a.map { "- " + $0 } }
        let data: JSONValue = .object(["newest": newest.map { .object(["build": .string($0.build), "version": .string($0.version), "for_agents": .array($0.agents.map(JSONValue.string))]) } ?? .null, "checked_at": state.checkedAt.map { Wire.value($0) } ?? .null, "problem": trouble.map { .string($0.rawValue) } ?? .null, "macs": .array(rows)])
        var a = Answer(req: "", outcome: trouble == nil ? .complete : .partial, text: lines.joined(separator: "\n"), facts: facts, data: data, next: behind ? [macs.count > 1 ? "MacAgentHelper update --all" : "MacAgentHelper update"] : [])
        if newest == nil, let trouble { a.outcome = .notDone; a.next = []; a.error = Failure(trouble == .offline ? .peerDown : .failed, lines[0], fix: "MacAgentHelper update --check", retry: "safe") }
        return a
    }
    /// A Mac with a version from before this has no word of its own for it.
    private static func oldBusy(_ m: MacSnapshot?) -> [UpdateBusy] { (m?.backup?.running == true ? [.init(.saving)] : []) + (m?.sync?.running == true ? [.init(.syncing)] : []) }

    func updateStatus() async -> Answer {
        await settleUpdate(); guard let j = await updates.state.job else { return Answer(req: "", text: "No update was asked for on this Mac.", data: .object(["over": true, "macs": .array([])])) }
        return Self.answer(j)
    }
    private static func answer(_ j: UpdateJob) -> Answer {
        let bad = j.macs.filter { [.refused, .putBack, .unfinished].contains($0.result) }, good = j.macs.filter { [.updated, .current].contains($0.result) }
        var a = Answer(req: "", outcome: good.count == j.macs.count ? .complete : .partial, text: (["Version \(Text.safe(j.version, max: 20)) (\(j.build)), asked by \(Say.tool(j.by)) at \(Say.clock(j.at))."] + j.macs.map(UpdateWords.line)).joined(separator: "\n"),
                       data: .object(["id": .string(j.id), "build": .string(j.build), "version": .string(j.version), "over": .bool(j.isOver), "waits_for_owner": .bool(j.waitsForOwner && !j.isGoing), "macs": Wire.value(j.macs)]), next: j.isOver ? [] : ["MacAgentHelper update status"])
        // Nothing worked and nothing is going on: a script must not take that for done.
        if j.isOver, good.isEmpty, !j.macs.isEmpty { a.outcome = .notDone; a.error = Failure(bad.isEmpty ? .peerDown : .failed, j.macs.map(UpdateWords.line).joined(separator: " "), fix: "MacAgentHelper update --check") }
        return a
    }

    // MARK: Installing
    func update(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        guard who.viaPeer == nil else { throw Failure(.usage, "Ask on the Mac you are on. Its helper sends the version on. Nothing was done.") }
        guard updates.source != nil else { throw Self.noSource }
        switch try args.need("action") {
        case "install": return try await updateInstall(id, args, who)
        case "stop":
            guard let j = await updates.state.job, !j.isOver else { return Answer(req: id, text: "No update is waiting.") }
            guard who.owner || !j.owner else { throw Failure(.ownerOnly, "A person asked for this update. Only they stop it.") }
            // One that is being put in place right now is left to end: half an update is worse than either version.
            try await updates.change { s in for n in s.job!.macs.indices where s.job!.macs[n].result == .waiting && s.job!.macs[n].reason != .switching { s.job!.macs[n].result = .refused; s.job!.macs[n].reason = nil } }
            await noteUpdate(); await hub.log("update", "\(Say.tool(who.agent)) took back the update."); return Answer(req: id, text: "The update was taken back where it had not begun.")
        case "ready":        // the app, just before it starts Sparkle
            let item: UpdateItem?
            do { item = try await updates.prepare() } catch { await noteUpdate(); throw Self.failure(error) }
            guard let i = item else { await noteUpdate(); throw Failure(.notMet, "No newer version was found.") }
            return Answer(req: id, text: "The new version was downloaded and checked.", data: .object(["build": .string(i.build), "version": .string(i.version), "signature": .string(i.signature), "length": .number(Double(i.length)), "waits_for": Wire.value(await hub.updateBusy())]))
        case "begun":        // Sparkle has the new version and asks to put it in. From here on this Mac counts as being updated
            await settleUpdate(); let me = hub.macID
            if args["undo"]?.bool == true { try await updates.change { s in if let n = s.job?.macs.firstIndex(where: { $0.id == me && $0.reason == .switching }) { s.job!.macs[n].result = .refused; s.job!.macs[n].reason = .other } }; await noteUpdate(); return Answer(req: id, text: "Nothing was updated.") }
            guard let i = await updates.state.ready, i.build == args["build"]?.string, i.signature == args["signature"]?.string, UpdateBuild.isNewer(i.build, than: updates.build), FileManager.default.fileExists(atPath: updates.was.path) else { throw Failure(.notMet, "No checked version is ready. Nothing was changed.") }
            if let j = await updates.state.job, !j.isOver, j.macs.contains(where: { $0.id == me && $0.reason == .switching }) { throw Failure(.notMet, "Another update is under way. Nothing was changed.", fix: "MacAgentHelper update status", retry: "safe") }
            if let b = await hub.updateBusy().first { throw Failure(.notMet, "The update waits: \(UpdateWords.why(b.reason)).", fix: b.reason.rawValue, retry: "safe") }
            try? FileManager.default.removeItem(at: updates.log); let t = await ctx.config.value.macTitle
            let m = UpdateMac(id: me, title: Text.safe(t, max: 40), reason: .switching, from: updates.build, to: i.build)
            try await updates.change { s in
                let old = s.job?.build == i.build ? s.job : nil
                var job = UpdateJob(id: id, by: "owner", owner: true, build: i.build, version: i.version, macs: (old?.macs.filter { $0.id != me } ?? []) + [m])
                job.approvals = old?.approvals ?? [:]
                job.approvals?[me] = .person
                s.job = job
            }
            await hub.log("update", "The owner puts in version \(Text.safe(i.version, max: 20))."); await noteUpdate(); return Answer(req: id, text: "Go on.")
        default: throw Failure(.usage, "Use update, update --check, update status or update stop. Nothing was done.", fix: "MacAgentHelper update --help")
        }
    }
    static func reason(_ e: Error) -> UpdateReason { (e as? UpdateTrouble)?.reason ?? ((e as? CocoaError)?.code == .fileWriteOutOfSpace || (e as? POSIXError)?.code == .ENOSPC ? .space : .other) }
    static func failure(_ e: Error) -> Failure { let r = reason(e); return Failure(r == .offline ? .peerDown : .failed, "Not updated: \(UpdateWords.why(r)). Nothing was changed.", fix: r.rawValue, retry: [.offline, .cutOff].contains(r) ? "safe" : "no") }

    private func updateInstall(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        await settleUpdate(); let c = await ctx.config.value, may = who.owner || c.updates?.agents == true
        if let ask = try args.text("ask") {          // the person's click on what an agent asked for
            guard who.owner else { throw Failure(.ownerOnly, "Only a person can allow this. Nothing was changed.") }
            guard let j = await updates.state.job, j.id == ask, j.waitsForOwner else { throw Failure(.notMet, "That request is no longer open. Nothing was changed.") }
            try await updates.change { s in
                guard var job = s.job, job.id == ask else { return }
                job.owner = true
                if job.approvals == nil { job.approvals = [:] }
                for n in job.macs.indices where job.macs[n].reason == .owner {
                    job.approvals?[job.macs[n].id] = .person
                    job.macs[n].reason = nil
                }
                s.job = job
            }
            await hub.log("update", "The owner allowed the update to \(Text.safe(j.version, max: 20))."); await noteUpdate(); kickUpdate(); return Self.answer(await updates.state.job!)
        }
        if let trouble = await updates.check() { throw Self.failure(UpdateTrouble(trouble)) }
        let macs = try await meant(args, all: false), now = await seen(macs), item = await updates.state.item
        guard let item else { throw Failure(.notMet, "The list has no version for this Mac. Nothing was changed.") }
        // This Mac may already have the newest one, and the others not.
        let mine = !UpdateBuild.isNewer(item.build, than: updates.build), build = mine ? updates.build : item.build, version = mine ? updates.version : item.version
        var rows: [UpdateMac] = []
        for m in macs {
            let x = now[m.id], g = x?.update; var r = UpdateMac(id: m.id, title: Text.safe(m.title, max: 40), from: g?.build, to: build)
            if m.id != hub.macID, x?.state != .live { r.result = .away } else if let g, !UpdateBuild.isNewer(build, than: g.build) { r.result = .current }
            else if m.id != hub.macID, !who.owner, may, g?.agents != true { r.result = .refused; r.reason = .agentsOff }
            else { r.reason = may ? nil : .owner }
            rows.append(r)
        }
        let old = await updates.state.job, going = old.map { !$0.isOver } ?? false
        if let old, old.isGoing, old.build != build || !may { throw Failure(.notMet, "Another update is under way. Nothing was added.", fix: "MacAgentHelper update status", retry: "safe") }
        // Two agents that ask for the same thing make one request. A person who asks for one Mac says nothing about the others in it: those go on waiting for a click of their own.
        var j = UpdateJob(id: id, by: who.agent, owner: who.owner, build: build, version: version, macs: rows)
        j.approvals = [:]
        for m in rows { j.approvals?[m.id] = who.owner ? .person : .agent }
        if let old, going, old.build == build {
            j.id = old.id
            if !who.owner { j.by = old.by; j.owner = old.owner }
            let kept = old.macs.filter { o in !rows.contains { $0.id == o.id } || o.reason == .switching }
            for m in kept { j.approvals?[m.id] = old.approval(for: m.id) }
            j.macs = kept + rows.filter { r in !old.macs.contains { $0.id == r.id && $0.reason == .switching } }
        }
        let new = j; try await updates.change { $0.job = new }; await noteUpdate()
        if !j.isOver { await hub.log("update", "\(Say.tool(who.agent)) \(may ? "asked for" : "asks to install") version \(version) on \(j.macs.filter { $0.result == .waiting }.map { Text.safe($0.title, max: 30) }.joined(separator: ", ")).") }
        if j.isGoing { kickUpdate() }
        return Self.answer(j)
    }
    func kickUpdate() { Task(executorPreference: Lanes.work) { await self.updateStep() } }

    // MARK: The work
    func settleUpdate() async { if let m = await updates.settle(hub.macID) { await hub.log("update", UpdateWords.line(m)); await noteUpdate() } }
    /// false: it could not be saved, or that Mac is no longer part of this request. Nothing is begun without a saved word of it.
    @discardableResult private func set(_ id: String, _ r: UpdateResult, _ why: UpdateReason?, in job: String) async -> Bool {
        guard let j = await updates.state.job, j.id == job, let was = j.macs.first(where: { $0.id == id }), was.result == .waiting else { return false }; if was.result == r, was.reason == why { return true }
        guard (try? await updates.change { s in if let n = s.job?.macs.firstIndex(where: { $0.id == id }) { s.job!.macs[n].result = r; s.job!.macs[n].reason = why; s.job!.macs[n].at = Date() } }) != nil else { return false }
        if r != .waiting, let m = await updates.state.job?.macs.first(where: { $0.id == id }) { await hub.log("update", UpdateWords.line(m), mac: id) }
        await noteUpdate(); return true
    }
    /// The other Macs first and this one last, because this helper does not live through its own update.
    func updateStep() async {
        await settleUpdate(); guard let source = updates.source, await updates.begin() else { return }
        repeat { await work(source) } while await updates.end()
    }
    private func stillAllowed(_ j: UpdateJob, _ m: UpdateMac) async -> Bool {
        let choices = await ctx.config.value.updates
        switch j.approval(for: m.id) {
        case .person: return true
        case .agent: return choices?.agents == true
        case .automatic: return m.id == hub.macID && choices?.auto == true
        case nil: return false
        }
    }
    private func work(_ source: UpdateSource) async {
        guard let j = await updates.state.job, j.isGoing else { return }
        let c = await ctx.config.value, item = await updates.state.item, i = item.flatMap { $0.build == j.build ? $0 : nil } ?? UpdateItem(build: j.build, version: j.version, url: "", length: 0, signature: "")
        for m in j.macs where m.id != hub.macID && m.isGoing {
            if Date().timeIntervalSince(j.at) > 86_400 { await set(m.id, .refused, m.reason ?? .busy, in: j.id); continue }
            guard let p = c.peers.first(where: { $0.id == m.id }), let x = await s.sync.snapshot(of: p.id, deadline: 10), x.state == .live else { await set(m.id, .away, nil, in: j.id); continue }
            if let g = x.update, !UpdateBuild.isNewer(j.build, than: g.build) { await set(m.id, m.reason == .switching ? .updated : .current, nil, in: j.id); continue }
            guard await stillAllowed(j, m) else { await set(m.id, .waiting, .owner, in: j.id); continue }      // turned off again since it was asked for
            guard j.approval(for: m.id) == .person || x.update?.agents == true else { await set(m.id, .refused, .agentsOff, in: j.id); continue }
            if let b = (x.update?.busy ?? Self.oldBusy(x)).first { await set(m.id, .waiting, b.reason, in: j.id); continue }
            do {
                let app = try await updates.copy(of: i)
                // The download can take minutes. Ask again before sending anything to a peer.
                guard let latest = await s.sync.snapshot(of: p.id, deadline: 10), latest.state == .live else { await set(m.id, .away, nil, in: j.id); continue }
                guard j.approval(for: m.id) == .person || latest.update?.agents == true else { await set(m.id, .refused, .agentsOff, in: j.id); continue }
                if let busy = (latest.update?.busy ?? Self.oldBusy(latest)).first { await set(m.id, .waiting, busy.reason, in: j.id); continue }
                guard await ctx.config.value.peers.contains(p), await stillAllowed(j, m) else { await set(m.id, .waiting, .owner, in: j.id); continue }
                guard await updates.claimSwitch(j, mac: m.id) else { continue }
                let e = await updates.hands.send(app, p.hosts, id: p.uuid, strict: !source.isTest)
                await set(m.id, e.result, e.reason, in: j.id)
            } catch { await set(m.id, .refused, Self.reason(error), in: j.id) }
        }
        guard let m = await updates.state.job?.macs.first(where: { $0.id == hub.macID }), m.isGoing, m.reason != .switching else { return }
        guard await stillAllowed(j, m) else { await set(m.id, .waiting, .owner, in: j.id); return }
        if Date().timeIntervalSince(j.at) > 86_400 { await set(m.id, .refused, m.reason ?? .busy, in: j.id); return }
        if let b = await hub.updateBusy().first { await set(m.id, .waiting, b.reason, in: j.id); return }
        do {
            let app = try await updates.ready(i)
            if let b = await hub.updateBusy().first { await set(m.id, .waiting, b.reason, in: j.id); return }      // the download can take minutes
            // Approval may have been withdrawn during the download or the other Macs' installs.
            guard await stillAllowed(j, m) else { await set(m.id, .waiting, .owner, in: j.id); return }
            guard await updates.claimSwitch(j, mac: m.id) else { return }
            try? FileManager.default.removeItem(at: updates.log)
            try updates.hands.change(to: app, strict: !source.isTest, log: updates.log)
        } catch { await set(m.id, .refused, Self.reason(error), in: j.id) }
    }
    /// Once a minute. Without an address it does nothing at all.
    func updateBeat(_ now: Date = Date()) async {
        guard updates.source != nil else { return }; await settleUpdate(); let c = await ctx.config.value.updates ?? .init()
        if c.check != false, await updates.isDue(now), await updates.check(now) == nil, let i = await updates.newer { await hub.log("update", "Version \(Text.safe(i.version, max: 20)) can be installed.", said: Said("event.update.ready", .text(Text.safe(i.version, max: 20)))) }
        // By itself: this Mac only, and never one that was put back here before.
        let s = await updates.state
        if c.auto == true, s.failed == nil, s.job?.isOver != false, let i = await updates.newer, await !updates.wasPutBack(i.build), s.job.map({ $0.build != i.build || !$0.macs.contains { $0.id == hub.macID && $0.result == .refused && now.timeIntervalSince($0.at) < 86_400 } }) ?? true {
            let t = await ctx.config.value.macTitle
            try? await updates.change { state in
                guard state.job?.isOver != false else { return }
                state.job = UpdateJob(id: "u_" + UUID().uuidString.lowercased(), by: "owner", owner: true, build: i.build, version: i.version, macs: [UpdateMac(id: hub.macID, title: Text.safe(t, max: 40), from: updates.build, to: i.build)])
                state.job?.approvals = [hub.macID: .automatic]
            }
        }
        await updateStep(); await noteUpdate()
    }
}
