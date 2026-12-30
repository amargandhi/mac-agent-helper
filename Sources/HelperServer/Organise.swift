import Foundation
import HelperCore

/// Projects and names, asked for by the app and by `MacAgentHelper projects` and `MacAgentHelper name`. What is kept, and who wins, is decided in HistoryKit.
/// Names live in the settings of each Mac, where everything already reads them. The list of choices carries them between Macs, and `tellNames` keeps the two alike.
extension Router {
    private func organiser() throws -> Organising { guard let o = s.history as? Organising else { throw Failure(.failed, "Projects are not kept on this Mac.") }; return o }

    /// Said when nothing was found for a project: a name with a typing mistake must not look like a project without work. nil: it is there, or nobody can tell.
    func noProject(_ name: String?) async -> String? {
        guard let name, !name.isEmpty, let o = s.history as? Organising else { return nil }
        do { _ = try await within(9, ends: true) { try await o.organise(.archive(name, false), by: Chosen(by: .agent, who: "MacAgentHelper", at: Date()), isDry: true) }; return nil }
        catch { return (error as? Failure)?.code == .notFound ? "There is no project called \(Say.quote(name, max: 60))." : nil }
    }

    // MARK: Looking
    func projects(_ args: Args, _ who: Who) async throws -> Answer {
        let o = try organiser(), what = try args.text("what") ?? "list", now = Date(), limit = Int(max(1, min(500, try args.num("limit") ?? 50))), after = try args.text("after", max: 60)
        let titles = try args.flag("titles") != false && who.mayReadTitles
        switch what {
        case "list":
            let l = try await list(args, o, now), named = l.projects.filter { !$0.archived || $0.figures.tokens.total > 0 }
            var lines = ["\(Say.n(named.count, "project")), \(Say.n(l.folders.count + l.foldersLeftOut, "folder")) in no project. \(UsageWords.tokens(l.total.tokens.total)) tokens in all, \(UsageWords.tokens(l.none.tokens.total)) in no folder."]
            lines += named.prefix(12).map { "\(Say.quote($0.name, max: 60))\($0.archived ? " (archived)" : ""): \(Self.figures($0.figures))" } + l.folders.prefix(8).map { "folder \(Say.quote($0.name, max: 60)): \(Self.figures($0.figures))" }
            lines += Say.reading(l.coverage, me: hub.macID)
            return Answer(req: "", text: Say.fit(lines, tokens: 500, more: "Use --json."), raw: Wire.bytes(l), next: l.folders.isEmpty ? [] : ["MacAgentHelper projects unsorted"])
        case "chats":
            let p = try args.need("project", max: 200), q = try await query(args), page = try await within(9, ends: true) { [self] in try await o.projectChats(p, q, prices: CataloguePrices(await catalogue.value), after: after, limit: limit, titles: titles, now: now) }
            var a = Self.page(page, "MacAgentHelper projects chats \(Say.quote(p, max: 200))", titles: titles)
            guard page.chats.isEmpty, after == nil else { return a }
            // Nothing: a wrong name, or chats that are not counted yet, must not look like a project without work.
            let behind = Say.reading(try await list(args, o, now).coverage, me: hub.macID); if !behind.isEmpty { a.outcome = .partial }
            if let unknown = await noProject(p) { if behind.isEmpty { throw Failure(.notFound, unknown, fix: "MacAgentHelper projects") }; a.text = unknown; a.next = ["MacAgentHelper projects"] }
            if !behind.isEmpty { a.text += "\n" + behind.joined(separator: "\n") }
            return a
        case "unsorted":
            let f = try args.text("folder"), page = try await within(9, ends: true) { try await o.unsorted(folder: f, after: after, limit: limit, titles: titles, now: now) }
            return Self.page(page, "MacAgentHelper projects unsorted" + (f.map { " --folder \(Say.quote($0, max: 200))" } ?? ""), titles: titles)
        case "preview":
            var a = args; a["what"] = nil; let c = try await change(a, now), by = Self.chosen(a, who, now), d = try await within(9, ends: true) { try await o.organise(c, by: by, isDry: true) }
            return Answer(req: "", text: "Nothing was changed. " + Self.words(d, dry: true), raw: Wire.bytes(d))
        case "log":
            let l = try await o.organised(limit: limit, person: who.owner)
            return Answer(req: "", text: l.isEmpty ? "Nothing has been organised on this Mac yet." : Say.fit(l.map { "\($0.id) \(Say.clock($0.chosen.at)) \($0.chosen.by == .person ? "a person" : Say.tool($0.chosen.who)): \($0.action) \(Say.quote($0.what, max: 80))\($0.chosen.why.map { ", because " + Say.quote($0, max: 80) } ?? "")\($0.undone ? " (undone)" : "")" }, tokens: 500, more: "Use --json."), raw: Wire.bytes(l))
        default: throw Failure(.usage, "Projects cannot show \(Say.quote(what, max: 20)).", fix: "MacAgentHelper projects --help")
        }
    }
    private func query(_ args: Args) async throws -> UsageQuery {
        let c = await ctx.config.value, accounts = await hub.mergedAccounts(); var q = UsageQuery(.days30)
        if let t = try args.text("range") { guard let r = UsageRange(rawValue: t), r != .reset else { throw Failure(.usage, "\(Say.quote(t, max: 20)) is not a range.", fix: "MacAgentHelper usage --help") }; q.range = r }
        q.from = try args.date("from"); q.to = try args.date("to"); q.zone = try args.text("zone", max: 60); q.aliases = Accounts.aliases(accounts)
        if let m = try args.text("mac"), m != "all" { q.mac = m == "me" ? c.macID : try await resolveMac(m) }
        if let a = try args.text("account") { q.account = a == "unknown" ? "" : try Self.account(a, in: accounts).id }
        return q
    }
    private func list(_ args: Args, _ o: Organising, _ now: Date) async throws -> ProjectList {
        let q = try await query(args), macs = Dictionary(await ctx.config.value.peers.map { ($0.id, $0.title) }) { a, _ in a }
        return try await within(9, ends: true) { [self] in try await o.projects(q, prices: CataloguePrices(await catalogue.value), macs: macs, now: now) }
    }
    static func figures(_ f: UsageFigures) -> String {
        let c = f.cost.words; return "\(UsageWords.tokens(f.tokens.total)) tokens, \(c)" + (f.chats.map { $0 > 0 ? ", \(Say.n($0, "chat"))" : "" } ?? "") + (f.seconds.map { $0 >= 60 ? ", \(Self.worked($0)) of agent time" : "" } ?? "")
    }
    static func worked(_ s: Double) -> String { s < 5400 ? "\(Int((s / 60).rounded())) min" : "\(Int((s / 3600).rounded())) h" }
    private static func page(_ p: UnsortedPage, _ again: String, titles: Bool) -> Answer {
        var lines = p.folders.isEmpty ? [] : ["Folders: " + p.folders.prefix(8).map { "\(Say.quote($0.name, max: 40)) \(Say.n($0.chats, "chat"))" }.joined(separator: ", ") + "."]
        lines += p.chats.map { c in "\(c.id) \(Say.quote(c.title ?? "no title here", max: 60)) in \(c.folders.first.map { Say.quote($0, max: 40) } ?? "no folder"), \(UsageWords.tokens(c.figures.tokens.total)) tokens" }
        if p.left > 0 { lines.append("\(p.left) more\(p.next.map { ": \(again) --after \($0)" } ?? ".")") }
        if p.chats.isEmpty { lines.append("No chats here.") }; if !titles { lines.append(Who.noTitles) }
        return Answer(req: "", outcome: p.next == nil ? .complete : .partial, text: Say.fit(lines, tokens: 900, more: "Use --json."), raw: Wire.bytes(p))
    }

    // MARK: Changing
    static func chosen(_ args: Args, _ who: Who, _ now: Date) -> Chosen { Chosen(by: who.owner ? .person : .agent, who: who.owner ? "" : who.agent, at: now, why: args["why"]?.string.map { Text.safe($0, max: 120) }.flatMap { $0.isEmpty ? nil : $0 }) }
    func change(_ args: Args, _ now: Date) async throws -> OrganiseChange {
        let action = try args.need("action")
        func many(_ k: String, _ most: Int = 2000) throws -> [String] { let l = try args.list(k) ?? []; guard l.count <= most, l.allSatisfy({ (1...400).contains($0.count) && Text.safe($0, max: 400) == $0 }) else { throw Failure(.usage, "\(k) can hold \(most) at most, each on one line. Nothing was changed.") }; return l }
        func name(_ most: Int = 60) throws -> String? { try args["name"].flatMap { $0 == .null ? nil : $0 }.map { _ in let n = try args.whole("name", most: most, "Nothing was changed."); guard !n.hasPrefix("project/") else { throw Failure(.usage, "A name cannot start with project/. Nothing was changed.") }; return n } }
        func look() throws -> (String?, String?) {
            let c = args["colour"]?.string, y = args["symbol"]?.string
            if let c, !c.isEmpty, !ProjectSpec.isColour(c) { throw Failure(.usage, "That is not a colour. Nothing was changed.", fix: "Use #3B82F6, or one of: \(ProjectSpec.colours.joined(separator: ", ")).") }
            if let y, !y.isEmpty, !ProjectSpec.isSymbol(y) { throw Failure(.usage, "That is not the name of an SF Symbol. Nothing was changed.", fix: "For example: hammer.fill") }
            return (c, y)
        }
        switch action {
        case "make": let (c, y) = try look(); guard let n = try name() else { throw Failure(.usage, "Enter name. Nothing was changed.") }; return .make(ProjectSpec(name: n, colour: c.flatMap { $0.isEmpty ? nil : $0 }, symbol: y.flatMap { $0.isEmpty ? nil : $0 }), folders: try many("folders"), chats: try many("chats"))
        case "change": let (c, y) = try look(), n = try name(); guard n != nil || c != nil || y != nil else { throw Failure(.usage, "Say what to change: name, colour or symbol. Nothing was changed.") }; return .change(try args.need("project"), name: n, colour: c, symbol: y)
        case "join": let l = try many("projects", 200); guard !l.isEmpty else { throw Failure(.usage, "Say which projects to join. Nothing was changed.") }; return .join(l, into: try args.need("into"))
        case "archive": return .archive(try args.need("project"), try args.flag("archived") ?? true)
        case "put":
            let c = try many("chats"), f = try many("folders"); guard !c.isEmpty || !f.isEmpty else { throw Failure(.usage, "Say which chats or folders. Nothing was changed.") }
            guard args["into"] != nil else { throw Failure(.usage, "Say which project. Nothing was changed.") }; return .put(chats: c, folders: f, into: try args.text("into"))
        case "rule": guard let k = ProjectRule.Kind(rawValue: try args.need("kind")) else { throw Failure(.usage, "kind must be folder, repo or title. Nothing was changed.") }; return .rule(k, try args.whole("text", most: 200, "Nothing was changed."), into: try args.need("into"))
        case "end_rule": return .endRule(try args.need("rule", max: 60))
        case "undo": return .undo(try args.changeID("MacAgentHelper projects log"))
        case "name":
            guard let k = Labelled(rawValue: try args.need("kind")) else { throw Failure(.usage, "kind must be account, mac, project, drive or chat. Nothing was changed.") }
            let which = try args.need("id"), new = args["name"]?.string == "" ? nil : try name(k.most); if new == nil, args["name"]?.string != "" { throw Failure(.usage, "Enter name. Nothing was changed.") }
            if k == .project { guard let new else { throw Failure(.usage, "A project needs a name. Nothing was changed.") }; return .change(which, name: new, colour: nil, symbol: nil) }
            let ids = try await labelled(k, which)
            if let new { try await free(new, k, but: ids) } else if k == .mac { throw Failure(.usage, "A Mac needs a name. Nothing was changed.") }
            return .name(k, ids, new)
        default: throw Failure(.usage, "Projects cannot be changed by \(Say.quote(action, max: 20)). Nothing was changed.", fix: "MacAgentHelper projects --help")
        }
    }
    func organise(_ args: Args, _ who: Who) async throws -> Answer {
        let o = try organiser(), now = Date(); if args["why"] != nil { _ = try args.whole("why", most: 120, "Nothing was changed.") }
        // What was named in the settings a moment ago is noted first, so undoing this goes back to it.
        await tellNames(quietly: true)
        let c = try await change(args, now)
        // A Mac's first name is kept nowhere but in its settings, so it is noted before the first change.
        if case .name(.mac, let ids, _) = c, let id = ids.first, try await o.labels()["mac/" + id] == nil {
            let x = await ctx.config.value, old = id == x.macID ? x.macTitle : x.peers.first { $0.id == id }?.title
            try await o.noteLabels(ids.map { OrganiseEntry(key: "mac/" + $0, value: old, at: now.timeIntervalSince1970 - 1, person: true, who: "", why: nil, act: "names") })
        }
        let d = try await o.organise(c, by: Self.chosen(args, who, now), isDry: false)
        if d.act != nil { await tellNames(quietly: true) }
        if case .name(.account, let ids, let new) = c {
            let names = await ctx.config.value.accountNames
            guard ids.allSatisfy({ names[$0] == new }) else {
                throw Failure(.failed, "The name was recorded but could not be confirmed in this Mac’s settings.", fix: "Check this Mac’s settings and run MacAgentHelper show usage before trying again.")
            }
        }
        guard let act = d.act else { return Answer(req: "", text: d.stayed > 0 ? "Nothing was changed. " + Self.words(d, dry: false) : "Nothing was changed: it is so already.", raw: Wire.bytes(d)) }
        nudge()
        var text: String
        if case .name(_, _, let new) = c {
            text = (new.map { "Named \(Say.quote($0, max: 60)) on this Mac." } ?? "It has its first name again on this Mac.") + " Other Macs will get the change when they next sync."
        } else if case .make(let p, _, _) = c {
            // The name is said back: words without quotation marks are one name, not two projects.
            text = Self.words(d, dry: false).replacing("Done.", with: "Made \(Say.quote(p.name, max: 60)).", maxReplacements: 1)
        } else { text = Self.words(d, dry: false) }
        text += " To undo: MacAgentHelper projects undo \(act)"
        return Answer(req: "", text: text, raw: Wire.bytes(d), next: ["MacAgentHelper projects undo \(act)"])
    }
    static func words(_ d: OrganiseDone, dry: Bool) -> String {
        let stayed = d.stayed > 0 ? " \(Say.n(d.stayed, "choice")) made by a person, or made since, \(d.stayed == 1 ? "stays" : "stay")." : ""
        guard d.chats > 0 else { return (dry ? "No chat would be shown in another place." : "Done. No chat is shown in another place.") + stayed }
        let moved = d.moved.prefix(6).map { "\($0.from.isEmpty ? "no folder" : Say.quote($0.from, max: 40)) to \($0.to.isEmpty ? "no folder" : Say.quote($0.to, max: 40)): \($0.chats)" }.joined(separator: ", ")
        return "\(dry ? "It would move" : "Done. Moved") \(Say.n(d.chats, "chat")) with \(UsageWords.tokens(d.tokens)) tokens. \(moved).\(d.moved.count > 6 ? " And \(d.moved.count - 6) more." : "")\(stayed)"
    }

    // MARK: Names
    /// Every id this goes by, so the label is found whichever one a Mac uses.
    private func labelled(_ k: Labelled, _ which: String) async throws -> [String] {
        switch k {
        case .account:
            let all = await hub.mergedAccounts(), a = try Self.account(which, in: all), keys = Accounts.nameIDs(all).unique
            guard let i = all.firstIndex(where: { $0.id == a.id }), !keys[i].isEmpty else {
                throw Failure(.ambiguous, "No unique account ID is known. Nothing was changed.", fix: "Check MacAgentHelper show usage after the next reading.")
            }
            return keys[i]
        case .mac: let id = try await resolveMac(which), c = await ctx.config.value; return [id] + (id == hub.macID ? Hardware.own() : c.peers.first { $0.id == id }?.uuid).map { [$0.uppercased()] }.orEmpty
        case .drive: return [try await drive(which).id]
        case .project, .chat: return [which]
        }
    }
    private func free(_ new: String, _ k: Labelled, but ids: [String]) async throws {
        let low = new.lowercased(), c = await ctx.config.value, taken: Bool
        switch k {
        case .account:
            let all = await hub.mergedAccounts(), own = Set(ids)
            taken = zip(all, Accounts.nameIDs(all).unique).contains { a, keys in a.displayName.lowercased() == low && own.isDisjoint(with: keys) }
        case .mac: taken = ([(c.macID, c.macTitle)] + c.peers.map { ($0.id, $0.title) }).contains { !ids.contains($0.0) && $0.1.lowercased() == low }
        case .drive: taken = c.driveLabels.contains { !ids.contains($0.key) && $0.value.label.lowercased() == low }
        case .project, .chat: taken = false         // two chats may well have one name
        }
        if taken { throw Failure(.ambiguous, "Another \(k == .mac ? "Mac" : k.rawValue) has that name already. Nothing was changed.", fix: "Choose a different name.") }
    }
    /// Makes the settings and the list of choices alike. A name changed in the settings goes into the list, and a newer one in the list goes into the settings.
    func tellNames(quietly: Bool = false) async {
        guard let o = s.history as? Organising, let list = try? await o.labels() else { return }
        let c = await ctx.config.value, key = "organise.applied", now = Date().timeIntervalSince1970, act = "names"
        var known = (try? await ctx.db.get(key)).flatMap { $0 }.flatMap { try? Wire.decoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]; let before = known
        var notes: [OrganiseEntry] = [], accounts: [String: String?] = [:], macs: [String: String] = [:], drives: [String: String?] = [:]
        /// One thing with every key it has. `now` is its name in the settings.
        func settle(_ keys: [String], _ now_: String?, person: Bool, by: String, first: Double, _ take: (String?) -> Void) {
            let entry = keys.compactMap { list[$0] }.reduce(nil as OrganiseEntry?) { a, b in a.map { b.beats($0) ? b : $0 } ?? b }, last = keys.lazy.compactMap { known[$0] }.first, cur = now_ ?? ""
            func note(_ at: Double) { for k in keys where list[k]?.value != now_ || list[k] == nil { notes.append(OrganiseEntry(key: k, value: now_, at: at, person: person, who: by, why: nil, act: act)) } }
            var end = cur
            if let last, last != cur { if entry?.value ?? "" != cur || entry == nil { note(now) } }
            else if let entry { if entry.value ?? "" != cur { take(entry.value); end = entry.value ?? "" } }
            else if !cur.isEmpty, first > 0 { note(first) }
            for k in keys { known[k] = end }
        }
        // An account can go by several ids. Whichever one was named, they are one account.
        let groups = Accounts.nameIDs(await hub.mergedAccounts()); var done = groups.shared
        for ids in groups.unique + Set(c.accountNames.keys).union(list.keys.filter { $0.hasPrefix("account/") }.map { String($0.dropFirst(8)) }).sorted().map({ [$0] }) {
            let ids = ids.filter { done.insert($0).inserted }; guard !ids.isEmpty else { continue }
            let named = ids.first { id in c.accountNames[id] != nil && known["account/" + id].map { $0 != c.accountNames[id] } == true } ?? ids.first { c.accountNames[$0] != nil }
            // Taken away in the settings counts as a change too.
            let gone = ids.contains { id in c.accountNames[id] == nil && known["account/" + id]?.isEmpty == false }
            settle(ids.map { "account/" + $0 }, gone && ids.allSatisfy { c.accountNames[$0] == nil } ? nil : named.flatMap { c.accountNames[$0] }, person: true, by: "", first: 1) { n in for i in ids { accounts[i] = .some(n) } }
            if accounts[ids[0]] == nil, let named, let n = c.accountNames[named] { for i in ids where c.accountNames[i] != n { accounts[i] = .some(n) } }
        }
        for (id, uuid, title) in [(c.macID, Hardware.own(), c.macTitle)] + c.peers.map({ ($0.id, $0.uuid, $0.title) }) {
            settle(["mac/" + id] + (uuid.map { ["mac/" + $0.uppercased()] } ?? []), title, person: true, by: "", first: 0) { n in if let n, !n.isEmpty { macs[id] = n } }
        }
        for id in Set(c.driveLabels.keys).union(list.keys.filter { $0.hasPrefix("drive/") }.map { String($0.dropFirst(6)) }).sorted() {
            let l = c.driveLabels[id]; settle(["drive/" + id], l?.label, person: l?.by == "owner", by: l?.by == "owner" ? "" : l?.by ?? "", first: 1) { drives[id] = .some($0) }
        }
        do {
            if !notes.isEmpty { try await o.noteLabels(notes) }
            if !accounts.isEmpty || !macs.isEmpty || !drives.isEmpty {
                let (a, m, d) = (accounts, macs, drives)
                try await ctx.config.update { x in
                    for (k, v) in a where x.accountNames[k] == c.accountNames[k] { x.accountNames[k] = v }
                    for (k, v) in m { if k == x.macID { if x.macTitle == c.macTitle { x.macTitle = v } } else if let i = x.peers.firstIndex(where: { $0.id == k }) { x.peers[i].title = v } }
                    for (k, v) in d where x.driveLabels[k]?.label == c.driveLabels[k]?.label { let old = x.driveLabels[k]; if let v { let e = list["drive/" + k]; x.driveLabels[k] = .init(label: v, purpose: old?.purpose, keepFreeGB: old?.keepFreeGB, by: e?.person == true ? "owner" : e?.who ?? "owner") } else { x.driveLabels[k] = nil } }
                }
                await hub.refreshConfig(); await hub.refreshAccounts(); if !drives.isEmpty { await hub.refreshDrives() }
            }
            if known != before { try await ctx.db.set(key, String(decoding: Wire.encoder().encode(known), as: UTF8.self)) }
        } catch { return }          // the next round tries again
        if !quietly, !notes.isEmpty { nudge() }
    }

    // MARK: Between Macs
    /// The others are told that there is something new. Each asks for it itself, so nothing is written there on this Mac's word.
    private func nudge() {
        Task(executorPreference: Lanes.work) { [self] in
            for p in await ctx.config.value.peers where await hub.peers.value?.contains(where: { $0.id == p.id && $0.state == .live }) == true {
                _ = try? await s.sync.call(peer: p.id, verb: "organise-page", args: ["nudge": true], caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 10)
            }
        }
    }
    func organisePage(_ args: Args, _ who: Who) async throws -> Answer {
        let o = try organiser()
        if try args.flag("nudge") == true {
            // Never answers another question with one: whoever is told only asks the Macs on its own list, and tells nobody.
            if Nudges.start(ObjectIdentifier(self)) { Task(executorPreference: Lanes.work) { [self] in
                repeat { Nudges.look(ObjectIdentifier(self)); for p in await ctx.config.value.peers { _ = try? await fetchOrganised(from: p.id) } } while Nudges.isWanted(ObjectIdentifier(self))
            } }
            return Answer(req: "", text: "It is looked at now.")
        }
        let after = Int(max(0, min(9e15, try args.num("after") ?? 0))), book = try args.text("book", max: 60), told = try args.text("told", max: 60), n = Int(max(1, min(5000, try args.num("limit") ?? 1000)))
        let p = try await within(9) { try await o.organisePage(after: after, book: book, told: told, limit: n) }
        return Answer(req: "", text: "What was organised on this Mac.", raw: Wire.bytes(p))
    }
}
extension Optional where Wrapped == [String] { var orEmpty: [String] { self ?? [] } }

/// One look at a time. A word that comes during one starts another after it.
enum Nudges {
    private final class Box: @unchecked Sendable { let lock = NSLock(); var on: [ObjectIdentifier: Bool] = [:] }
    private static let box = Box()
    static func start(_ i: ObjectIdentifier) -> Bool { box.lock.withLock { let was = box.on[i]; box.on[i] = true; return was == nil } }
    static func look(_ i: ObjectIdentifier) { box.lock.withLock { box.on[i] = false } }
    static func isWanted(_ i: ObjectIdentifier) -> Bool { box.lock.withLock { if box.on[i] == true { return true }; box.on[i] = nil; return false } }
}
/// The id of this Mac itself, the same one the others have for it.
enum Hardware {
    @TaskLocal static var given: String??          // for tests, where two Macs are one
    static func own() -> String? {
        if let given { return given }
        var id = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 2, tv_nsec: 0); guard gethostuuid(&id, &wait) == 0 else { return nil }
        return UUID(uuid: (id[0], id[1], id[2], id[3], id[4], id[5], id[6], id[7], id[8], id[9], id[10], id[11], id[12], id[13], id[14], id[15])).uuidString
    }
}
