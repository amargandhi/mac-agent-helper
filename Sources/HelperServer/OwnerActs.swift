import Foundation
import HelperCore

extension Router {
    func owner(_ id: String, _ verb: String, _ args: Args, _ who: Who) async throws -> Answer {
        switch verb {
        case "storage-root-add":
            guard let kind = StorageRoot.Kind(rawValue: try args.need("kind")) else { throw Failure(.usage, "kind must be local, external or network. Nothing was added.") }
            let title = try args.need("title", max: 60), path = try args.exact("path")
            guard path.hasPrefix("/") else { throw Failure(.usage, "The path must be complete, starting with /. Nothing was added.") }
            let taken = Set(await ctx.config.value.roots.map(\.id)); var rid = Text.slug(title); if rid.isEmpty { rid = "place" }; let base = rid; var i = 2; while taken.contains(rid) || rid == "original" { rid = "\(base)-\(i)"; i += 1 }; rid = try await freeRootID(rid, path)
            let r = try await s.storage.addRoot(StorageRoot(id: rid, title: title, kind: kind, driveID: try args.text("drive_id"), path: path)); try await usedRootID(r)
            await hub.refreshStorage(); await hub.log("storage", "Place \(Say.quote(r.title, max: 40)) added.")
            return Answer(req: id, text: "Added \(Say.quote(r.title, max: 40)). Adding a folder won’t move any files.", data: Wire.value(r))
        case "storage-root-remove":
            let r = try args.need("id"); try await refusePlaceInUse(r); if let p = await ctx.config.value.roots.first(where: { $0.id == r }) { try await usedRootID(p) }; try await s.storage.removeRoot(r); await hub.refreshStorage(); await hub.log("storage", "Place \(r) removed from the list.")
            return Answer(req: id, text: "Removed \(r) from the list. Files stay on the drive.")
        case "storage-delete-original":
            let store = try args.need("store"); guard await !moves.has(store) else { throw Failure(.failed, "\(store) is being moved now. Nothing was deleted.") }
            // One yes deletes the one original it was about. With none named, nothing is, and the answer says which it would be.
            guard let path = args["path"]?.string, !path.isEmpty else {
                let next = await s.storage.status().stores.first { $0.id == store }?.keptOriginal
                throw Failure(.usage, next.map { "Say which original: the next one is \(Say.quote($0, max: 300)). Nothing was deleted." } ?? "Say which original, by its full path. Nothing was deleted.", fix: "MacAgentHelper show storage --json has the path.")
            }
            let freed = try await s.storage.deleteKeptOriginal(store: store, path: args.exact("path")); await hub.refreshStorage(); await hub.log("storage", "The set-aside original of \(store) was deleted, \(Text.bytes(freed)).")
            return Answer(req: id, text: "Deleted the set-aside original of \(store) after checking every file again. \(Text.bytes(freed)) of files removed.", data: .object(["bytes": .number(Double(freed))]))
        case "peer-add":
            // An id that is on the list means that entry. It is changed only if the same Mac answers.
            let named = try args.text("id"), old = await ctx.config.value.peers.first { $0.id == named }, test = try args.flag("test_only") ?? false
            let hosts = try args.list("hosts") ?? old?.hosts ?? []
            let useName = try test && args.flag("use_mac_name") == true
            let title = try useName ? "" : (args.text("title", max: 40) ?? old?.title ?? args.need("title", max: 40))
            guard !hosts.isEmpty, hosts.allSatisfy({ !$0.hasPrefix("-") && !$0.contains(where: { $0.isWhitespace }) }) else { throw Failure(.usage, "Give at least one SSH name. Nothing was added.") }
            let chats = try args.flag("sync_chats"), consent = ChatConsent(ctx.db)
            guard chats != true || who.owner else { throw Failure(.ownerOnly, "Only the owner can turn on chat sharing between Macs. Nothing was added.", fix: "Add the Mac without it. The owner turns it on in the app.") }
            var r = try await s.sync.addPeer(PeerSpec(id: named ?? "", title: title, hosts: hosts), PeerAdd(replacing: old?.id, chats: chats == true && !test ? nil : chats, saves: !test, expectedUUID: try args.text("expected_uuid", max: 64)))
            if !test { do { try await share(&r.peer, chats, consent) } catch { await hub.refreshConfig(); throw error } }
            let name = Text.safe(r.peer.title, max: 30)
            let silent = r.silent.isEmpty ? "" : " No answer from \(r.silent.map { Text.safe($0, max: 40) }.joined(separator: ", ")), so " + (test ? "it was not checked." : "it is used only once it leads to the same Mac.")
            if test { return Answer(req: id, outcome: r.silent.isEmpty ? .complete : .partial, text: "\(name) replied. Nothing was changed.\(silent)", data: Wire.value(r)) }
            await hub.refreshConfig(); await hub.log("mac", "\(name) \(r.isNew ? "added" : "changed on the list")."); tellSharing(); Task(executorPreference: Lanes.work) { await self.hub.refreshPeers() }
            let copies = await s.sync.copiesChats(), isShared = r.peer.syncChats && copies
            return Answer(req: id, text: "\(r.isNew ? "Added" : "Changed") \(name). Its chats are \(isShared ? "" : "not ")copied here.\(silent)", data: Wire.value(r))
        case "peer-remove":
            let p = try await peerID(args.need("id")), vpn = await ctx.config.value.proxy, uuid = await ctx.config.value.peers.first { $0.id == p }?.uuid
            // A Mac with a link is taken off every Mac, as link-remove does it, so it needs what link-remove needs: a person, or Manage with the owner's words here.
            if !who.owner, await isLinked(uuid) {
                try await needWords(.manage, verb, args, who, as: "link-remove")
                await hub.log("owner", "\(verb) relayed by \(Say.tool(who.agent)). Owner's words: \(Say.quote(args["owner_said"]?.string ?? "", max: 110))")
            }
            guard vpn.kind != "ssh" || vpn.endpoint != p else { throw Failure(.notMet, "The VPN uses \(p). It was not removed.", fix: "Choose another connection first: MacAgentHelper vpn configure") }
            // The others are asked afterwards: one that is asleep must not hold this up.
            defer { tellSharing(); Task(executorPreference: Lanes.work) { await self.hub.refreshPeers() } }
            do { try await s.sync.removePeer(p) } catch { await hub.refreshConfig(); if await !ctx.config.value.peers.contains(where: { $0.id == p }) { await hub.forgetPeer(p) }; throw error }
            await hub.refreshConfig(); await hub.forgetPeer(p); await hub.log("mac", "\(p) removed from the list.")
            try await forgetSharing(uuid)
            // Its link goes too, so its card does not put it back on the list. The decision is kept in this Mac's card.
            var unlinked = "", said: Said?
            if let u = uuid, let link = s.link {
                do { try await link.remove(u); await clearLinkNotices(u); await setLinkMark(u, nil); Self.logLink("remove", u, p) }
                catch { let f = error as? Failure; said = f?.said; unlinked = " Its link through iCloud was not removed: \(Text.safe(f?.message ?? "\(error)", max: 160))"; Self.logLink("remove_failed", u, p) }
            }
            return Answer(req: id, outcome: unlinked.isEmpty ? .complete : .partial, text: "Removed \(p) from the list. Files on that Mac and in the library stay where they are." + unlinked, data: said.map { .object(["said": Wire.value($0)]) }, next: unlinked.isEmpty ? [] : ["MacAgentHelper links"])
        case "peer-discover":
            let p = await s.sync.discover(); await hub.desk.found(p); return Answer(req: id, text: p.isEmpty ? "No new Macs answered. Check Remote Login on the other Mac." : "\(Say.n(p.count, "Mac")) found: \(p.map { Text.safe($0.title, max: 30) }.joined(separator: ", ")).", data: Wire.value(p))
        case "awake-mode":
            guard let m = AwakeMode(rawValue: try args.need("mode")) else { throw Failure(.usage, "mode must be auto, on, timed or off. Nothing was changed.") }
            let until = try args.date("until"); if m == .timed { guard let until, until > Date() else { throw Failure(.usage, "Choose a later end time. Nothing was changed.") } }
            try await s.power.setMode(m, until: until); await hub.refreshAwake(); await hub.log("hold", "Keep awake set to \(m.rawValue)\(until.map { " until \(Say.clock($0))" } ?? "").", said: Said("event.awake.changed", Say.doer("owner")))
            return Answer(req: id, text: Say.awake(await hub.me()), data: await hub.awake.value.map { Wire.value($0) })
        case "rename-account":
            let a = try args.need("id"), name = try args.need("name", max: 60)
            if s.history is Organising { return try await organise(["action": "name", "kind": "account", "id": .string(a), "name": .string(name)], who) }
            try await s.usage.rename(a, to: name); await hub.refreshConfig(); await hub.refreshAccounts()
            return Answer(req: id, text: "Renamed to \(Say.quote(name, max: 60)).")
        case "vpn-import":
            let name = try await importVPN(args); await hub.log("vpn", "A VPN file was imported.", said: Said("event.vpn.changed", Say.doer("owner")))
            guard try args.flag("use") == true else { return Answer(req: id, text: "Imported as \(name). It is stored privately on this Mac.", data: .object(["secret_file": .string(name)])) }
            // One step: added, chosen and tried. Only the switch is left.
            let c = await s.proxy.tryFile(name), old = await ctx.config.value.proxy
            _ = try await s.proxy.configure { p in
                if p.kind != "wireguard" { p.kind = "wireguard"; p.endpoint = nil }; p.secretFile = name; p.title = c.file.provider; p.fileFrom = c.file.code
                if old.kind == "none", !p.isChosen { VPNChange.claude.apply(to: &p, browsers: []) }       // nothing was ever chosen: Claude, and nothing else
            }
            await hub.refreshConfig(); await hub.refreshProxy()
            var data = Wire.value(c); if case .object(var o) = data { o["secret_file"] = .string(name); data = .object(o) }
            return Answer(req: id, outcome: c.answer == .works ? .complete : .partial, text: Text.safe(c.text, max: 300), data: data, next: c.answer == .works ? ["MacAgentHelper vpn on"] : [])
        default: return try await set(id, args)
        }
    }

    /// `content`: the file as the app read it, base64, 64 KB at most, with `name` only for its extension. `path`: the command line's, opened by the helper.
    private func importVPN(_ args: Args) async throws -> String {
        if let v = args["content"], v != .null {
            guard let t = v.string, t.utf8.count <= 90_000, let d = Data(base64Encoded: t), !d.isEmpty, d.count <= 65536 else { throw Failure(.usage, "That file could not be opened. Nothing was added.", fix: "Choose the .conf file from your VPN provider.") }
            let kind = (try args.text("name", max: 255)).map { ($0 as NSString).pathExtension } ?? ""
            return try await s.proxy.importSecret(d, kind: kind)
        }
        let path = try args.exact("path"); guard path.hasPrefix("/") else { throw Failure(.usage, "The path must be complete, starting with /. Nothing was imported.") }
        return try await s.proxy.importSecret(from: URL(fileURLWithPath: path))
    }
    /// A Claude folder whose chats were moved stays on the list, or nothing would show where they are, and removing the app would leave them there.
    func foldersMayGo(to dirs: [String], _ c: Config) async throws {
        let gone = Self.dropped(from: c, to: dirs); guard !gone.isEmpty else { return }
        try Self.noneMoved(from: c, to: dirs); let now = Dictionary(await s.storage.status().stores.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (path, id) in gone {
            if await moves.has(id) { throw Self.stays(path, id, "are being moved") }
            // A folder that was never there has no record, so there is nothing to lose sight of.
            guard let x = now[id] else { if access(path + "/projects", F_OK) == 0 || errno != ENOENT { throw Self.stays(path, id, "could not be checked") }; continue }
            if x.rootID != nil || x.phase != .original { throw Self.stays(path, id, x.phase == .copying || x.phase == .verifying ? "are being moved" : "were moved to another place") }
            if x.keptOriginal != nil { throw Self.stays(path, id, "have an original set aside") }
        }
    }
    static func noneMoved(from c: Config, to dirs: [String]) throws { for (path, id) in dropped(from: c, to: dirs) where c.storeRoots[id] != nil { throw stays(path, id, "were moved to another place") } }
    private static func dropped(from c: Config, to dirs: [String]) -> [(path: String, id: String)] {
        let kept = Set(c.folders(as: dirs).map(\.names.storage)); return c.claudeFolders.filter { !kept.contains($0.names.storage) }.map { (($0.path as NSString).expandingTildeInPath, "claude-projects@" + $0.names.storage) }
    }
    private static func stays(_ path: String, _ id: String, _ why: String) -> Failure {
        Failure(.failed, "\(Say.quote(path, max: 160)) stays on the list, because its chats \(why). Nothing was changed.", fix: "Keep that folder on the list. Return its chats to this Mac first, then take it off: MacAgentHelper storage move \(id) original --owner.")
    }

    /// Plain settings only. Places, Macs, stores and the VPN have their own verbs because they need checking.
    private func set(_ id: String, _ args: Args) async throws -> Answer {
        let allowed: Set = ["macTitle", "defaultKeepFreeGB", "extraClaudeConfigDirs", "libraryRootID", "syncEnabled", "syncMinutes", "backupEnabled", "backupHours", "usageMinutes", "notify", "setupDone"]
        guard !args.isEmpty else { throw Failure(.usage, "Name a setting. Nothing was changed.") }
        if let bad = args.keys.first(where: { !allowed.contains($0) }) { throw Failure(.usage, "\(Say.quote(bad, max: 30)) is not a plain setting. Nothing was changed.") }
        let c = await ctx.config.value
        func whole(_ k: String, _ r: ClosedRange<Double>) throws -> Int? { guard let n = try args.num(k) else { return nil }; guard r.contains(n), n == n.rounded() else { throw Failure(.usage, "\(k): use a whole number from \(Int(r.lowerBound)) to \(Int(r.upperBound)). Nothing was changed.") }; return Int(n) }
        let title = try args.text("macTitle", max: 40), keep = try args.num("defaultKeepFreeGB"), dirs = try args.list("extraClaudeConfigDirs"), lib = try args.text("libraryRootID")
        if let keep, !(0...100_000).contains(keep) { throw Failure(.usage, "defaultKeepFreeGB: choose from 0 to 100,000 GB to keep free. Nothing was changed.") }
        if let dirs, !dirs.allSatisfy({ $0.hasPrefix("/") }) { throw Failure(.usage, "Folders must be complete paths. Nothing was changed.") }
        if let lib, !c.roots.contains(where: { $0.id == lib }) { throw Failure(.notFound, "There is no storage folder called \(Say.quote(lib, max: 40)). Nothing was changed.") }
        if let lib, await isCloud(lib, c) { throw Failure(.notMet, CloudWords.shared) }
        let clearLib = args["libraryRootID"] == .null || args["libraryRootID"]?.string == ""
        let syncOn = try args.flag("syncEnabled"), backupOn = try args.flag("backupEnabled"), notify = try args.flag("notify"), done = try args.flag("setupDone")
        guard syncOn != true else { throw Failure(.usage, "Sharing chats is turned on with macs.share_chats. Nothing was changed.", fix: "MacAgentHelper setup macs.share_chats") }
        let sm = try whole("syncMinutes", 1...1440), bh = try whole("backupHours", 1...168), um = try whole("usageMinutes", 5...1440)
        if let dirs { try await foldersMayGo(to: dirs, c) }
        let new = try await ctx.config.update { v in
            if let dirs { try Self.noneMoved(from: v, to: dirs) }
            if let title { v.macTitle = title }; if let keep { v.defaultKeepFreeGB = keep }; if let dirs { v.extraClaudeConfigDirs = dirs }
            if let lib { guard v.roots.contains(where: { $0.id == lib }) else { throw Failure(.notFound, "\(Say.quote(lib, max: 40)) was removed at the same moment. Nothing was changed.") }; v.libraryRootID = lib } else if clearLib { v.libraryRootID = nil }
            if let syncOn { v.syncEnabled = syncOn }; if let backupOn { v.backupEnabled = backupOn }; if let notify { v.notify = notify; if notify { v.notifyTarget = "local" } }; if let done { v.setupDone = done }
            if let sm { v.syncMinutes = sm }; if let bh { v.backupHours = bh }; if let um { v.usageMinutes = um }
        }
        await hub.log("setting", "Settings changed: \(args.keys.sorted().joined(separator: ", ")).", said: Said("event.setting.changed", Say.doer("owner")))
        if syncOn == false {
            // The settings already say no. A failure here only means that the others hear it later.
            do { try await s.sync.setCopiesChats(false) } catch { await hub.log("setting", "Chat sharing is off. The other Macs could not be notified yet.") }
            tellSharing()
        }
        return Answer(req: id, text: "Saved.", data: Wire.value(new))
    }
    /// One Mac's own switch, saved apart from adding it: the yes is for the hardware id that answered.
    private func share(_ p: inout PeerSpec, _ on: Bool?, _ consent: ChatConsent) async throws {
        guard let on else { p.syncChats = ChatConsent.State(with: try await consent.macs()).allows(p); return }
        guard let uuid = p.uuid else { if on { throw Failure(.failed, "\(Say.quote(p.title, max: 40)) was added without chat sharing. It did not say which Mac it is.", retry: "safe") }; return }
        guard on else { try await consent.remove(uuid); return }
        try await consent.add(uuid); let id = p.id
        p.syncChats = try await ctx.config.edit { c in guard let i = c.peers.firstIndex(where: { $0.id == id && $0.uuid == uuid }) else { return false }; c.peers[i].syncChats = true; return true }
    }
    /// The other Macs are told at once whom this one shares chats with, not at the next sync. Reading the state does that. The answer does not wait for it.
    /// Whatever takes a Mac off the list, peer-remove or its link: its yes to share chats goes too, so on the list again it shares nothing
    /// until somebody chooses it again, and the sharing is settled and told at once.
    func forgetSharing(_ uuid: String?) async throws {
        if let uuid { try await ChatConsent(ctx.db).remove(uuid) }
        tellSharing()
    }
    private func tellSharing() { let h = hub, shared = s.shared; Task(executorPreference: Lanes.work) { await shared?.settle(); await h.refreshSync() } }
}
