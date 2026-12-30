import Foundation
import HelperCore

/// Where an account can be opened. It only reads: the window is opened by the app or by the owner's own MacAgentHelper.
extension Router {
    func openAccount(_ args: Args, _ who: Who) async throws -> Answer {
        let word = try args.need("account", max: 120)
        if who.viaPeer != nil { return try await openHere(word, name: nil, who) }        // asked by another Mac, about this one
        let f = await hub.fleet(), a = try Self.named(word, in: f.accounts)
        guard OpenAccount.isAccount(a.id) else { throw Failure(.failed, "Which account is signed in to \(a.provider.title) is not known, so it cannot be opened by name.", fix: "Open \(a.provider.title) yourself.") }
        let on = a.signedInOn.compactMap { id in f.macs.first { $0.id == id } }, title = { (m: MacSnapshot) in Text.safe(m.title, max: 30) }
        var mac = on.first { $0.id == f.me } ?? on.first { $0.state == .live } ?? on.first
        if let m = try args.text("mac", max: 60) {
            let id = try await resolveMac(m)
            guard let there = on.first(where: { $0.id == id }) else { throw Failure(.notFound, "\(Say.quote(a.displayName, max: 64)) is not signed in on that Mac.", fix: on.isEmpty ? "Sign in there first." : "It is signed in on \(on.map(title).joined(separator: ", ")).") }
            mac = there
        }
        guard let mac else { throw Failure(.notFound, "\(Say.quote(a.displayName, max: 64)) is not signed in on any Mac now.", fix: "Sign in with \(a.provider.commandTitle), then try again.") }

        var p: OpenPlace
        if mac.id == f.me { p = try await openLocal(Accounts.id(of: a, on: mac.id)) } else {
            // Each Mac knows its accounts by its own ids.
            let there = Accounts.id(of: a, on: mac.id); guard OpenAccount.isAccount(there) else { throw Failure(.failed, "That account cannot be opened.") }
            let r = try await s.sync.call(peer: mac.id, verb: "open-account", args: ["account": .string(there)], caller: who.caller, timeout: 16)
            if let e = r.error { throw e.code == .usage ? Failure(.failed, "\(Say.quote(title(mac), max: 30)) has an older Mac Agent Helper, which cannot open accounts.", fix: "Install the same version on both Macs.") : e }
            guard let d = r.data, let got = try? Wire.decode(OpenPlace.self, from: d), got.account == there, got.provider == a.provider else { throw Failure(.failed, "\(Say.quote(title(mac), max: 30)) sent an answer that cannot be read.", fix: "Install the same version on both Macs.") }
            p = got; p.mac = OpenMac(id: mac.id, title: title(mac))
            let route = await s.sync.status().perPeer.first { $0.id == mac.id }?.route, saved = await ctx.config.value.peers.first { $0.id == mac.id }?.hosts ?? []
            guard let h = route.flatMap({ saved.contains($0) ? $0 : nil }) ?? saved.first else { throw Failure(.notFound, "\(Say.quote(title(mac), max: 30)) has no SSH name saved.", fix: "Add it in the main window → Macs → Mac Group Settings.") }
            p.host = h
        }
        p.account = a.id; p.name = Text.safe(a.displayName, max: 80); p.macs = on.map { OpenMac(id: $0.id, title: title($0)) }; p.asker = who.agent
        if let n = await normalAccount(a.provider) { p.normal = f.accounts.first { Accounts.id(of: $0, on: f.me) == n }.map { Text.safe($0.displayName, max: 80) } }
        return Answer(req: "", text: "\(a.provider.title) \(Say.quote(p.name, max: 64)) on \(title(mac)).", data: Wire.value(p))
    }
    private func openHere(_ id: String, name: String?, _ who: Who) async throws -> Answer {
        guard OpenAccount.isAccount(id) else { throw Failure(.usage, "That is not an account id.") }
        return Answer(req: "", text: "Found.", data: Wire.value(try await openLocal(id)))
    }

    /// An id, the owner's name, the email, or the provider when it has one account.
    static func named(_ word: String, in all: [AccountUsage]) throws -> AccountUsage {
        if let a = all.first(where: { $0.id == word }) { return a }
        let low = word.lowercased()
        for hits in [all.filter { $0.displayName.lowercased() == low || $0.email?.lowercased() == low || Plain.account($0).lowercased() == low }, all.filter { $0.provider.rawValue == low }, all.filter { $0.displayName.lowercased().contains(low) }] {
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { throw Failure(.ambiguous, "More than one account matches \(Say.quote(word, max: 40)): \(hits.prefix(6).map { "\($0.id) \(Say.quote($0.displayName, max: 40))" }.joined(separator: ", ")).", fix: "Use one of those ids.") }
        }
        throw Failure(.notFound, "No account called \(Say.quote(word, max: 40)) is known.", fix: "MacAgentHelper show usage")
    }

    // MARK: This Mac
    func openLocal(_ id: String) async throws -> OpenPlace {
        let provider = Provider(rawValue: String(id.prefix { $0 != "/" }))!, cfg = await ctx.config.value
        guard let folder = try await signInFolder(id, provider) else { throw Failure(.notFound, "That account is not signed in on \(Say.quote(cfg.macTitle, max: 30)) now.", fix: "MacAgentHelper show usage") }
        return OpenPlace(account: id, provider: provider, name: "", mac: OpenMac(id: cfg.macID, title: Text.safe(cfg.macTitle, max: 30)), folder: folder.path, tool: provider.commands().first, agentbar: OpenAccount.agentbar, projects: await OpenProjects.recent(provider, folder: folder.path, db: ctx.db))
    }
    /// The place the usage check last found it in. The normal folder wins, because it needs no variable.
    private func signInFolder(_ id: String, _ p: Provider) async throws -> (path: String?, Void)? {
        // An older Antigravity is signed in without saying to whom. It has only one place to be signed in.
        if p == .antigravity, id == "antigravity/unnamed-\(await ctx.config.value.macID)" { return (nil, ()) }
        let rows: [[String: Database.Value]]
        do { rows = try await ctx.db.run("SELECT folder FROM usage_signin WHERE account=? AND until IS NULL", [.text(id)]) } catch { throw Failure(.failed, "The list of sign-ins could not be read.", fix: "Try again in a minute.", retry: "safe") }
        let found = rows.compactMap { $0["folder"]?.string }.filter { $0.hasPrefix(p.rawValue + ":") }.map { String($0.dropFirst(p.rawValue.count + 1)) }
        if found.contains("default") { return (nil, ()) }
        let real = found.filter { OpenAccount.isFolder($0) && OpenProjects.isFolder($0) }.sorted()
        if real.isEmpty, !found.isEmpty { throw Failure(.notFound, "The settings folder of that account is missing, or has a name that cannot be used in a command.") }
        return real.first.map { ($0, ()) }
    }
    private func normalAccount(_ p: Provider) async -> String? {
        try? await ctx.db.run("SELECT account FROM usage_signin WHERE folder=? AND until IS NULL ORDER BY since DESC", [.text(p.rawValue + ":default")]).first?["account"]?.string
    }
}

/// Folders worked in lately, from the start of each recent chat. Only its `cwd` is taken.
enum OpenProjects {
    static func recent(_ p: Provider, folder: String?, db: Database, home: String = NSHomeDirectory(), limit: Int = 6) async -> [OpenProject] {
        guard let rows = try? await db.run("SELECT path,last_seen FROM history_runs WHERE tool=? ORDER BY last_seen DESC LIMIT 1500", [.text(p.rawValue)]) else { return [] }
        let own = (folder ?? home + (p == .antigravity ? "/.gemini" : "/." + p.rawValue)) + "/"
        return await Task.detached(priority: .utility) {
            var out: [OpenProject] = [], seen: Set<String> = [], reads = 0
            for r in rows {
                guard out.count < limit, reads < 60 else { break }
                guard let path = r["path"]?.string, let at = r["last_seen"]?.double else { continue }
                // Claude Code keeps one folder for each project, so one chat from each is enough. Its sub-agents are one level further in.
                let box = (path as NSString).deletingLastPathComponent
                if p == .claude { guard ((box as NSString).deletingLastPathComponent as NSString).lastPathComponent == "projects", seen.insert(box).inserted else { continue } }
                reads += 1
                guard let cwd = p == .antigravity ? AntigravityChats.folder(of: path) : cwd(path), seen.insert(cwd).inserted, worth(cwd, home: home) else { continue }
                out.append(OpenProject(path: cwd, at: Date(timeIntervalSince1970: at), chats: path.hasPrefix(own)))
            }
            return out
        }.value
    }
    /// The first `"cwd":"…"` in the file. Inside chat text its quotes would be escaped, so only the tool's own field matches.
    static func cwd(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }; defer { try? h.close() }
        guard let d = try? h.read(upToCount: 65536), let k = d.range(of: Data("\"cwd\":\"".utf8)) else { return nil }
        var i = k.upperBound; while i < d.endIndex, d[i] != 34 { i += d[i] == 92 ? 2 : 1 }
        guard i < d.endIndex else { return nil }
        return (try? JSONSerialization.jsonObject(with: d[(k.upperBound - 1)...i], options: .fragmentsAllowed)) as? String
    }
    /// Leaves out scratch folders, tools' own hidden folders and network drives, which could hang.
    static func worth(_ f: String, home: String) -> Bool {
        guard OpenAccount.isFolder(f), f != home, f != "/", !["/tmp/", "/private/", "/var/"].contains(where: f.hasPrefix), !f.contains("/.") else { return false }
        if ["Documents", "Desktop", "Downloads"].contains(where: { f.hasPrefix(home + "/\($0)/") }) { return true }    // looking there makes macOS ask the owner, so it is not checked
        return isFolder(f)
    }
    static func isFolder(_ f: String) -> Bool {
        if f.hasPrefix("/Volumes/") {
            let v = "/Volumes/" + (f.dropFirst(9).split(separator: "/").first ?? "")
            guard local.contains(v) else { return false }
        }
        var s = stat(); return stat(f, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
    }
    /// Mounted drives that are not on a network, from what the kernel already knows, so a dead one cannot hold this up.
    private static var local: Set<String> {
        var list: UnsafeMutablePointer<statfs>?; let n = getmntinfo_r_np(&list, MNT_NOWAIT); defer { free(list) }
        return Set((0..<Int(max(0, n))).compactMap { i in
            guard var m = list?[i], m.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
            return withUnsafePointer(to: &m.f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) } }
        })
    }
}
