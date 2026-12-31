import Foundation
import HelperCore

extension Router {
    /// An account that was used after its limits were read has used more by now, so after five minutes its facts do not say live. Only the answer says so: the app, the other Macs,
    /// the forecasts and `fit` go on with the reading and its time, as an older version does.
    private func saysBehind(_ answer: Answer, _ args: Args) async -> Answer {
        func late(_ f: Fact) -> Bool { f.what == "usage" && f.state == .live && (f.ageSeconds ?? 0) > 300 }
        guard args["at"] == nil, answer.facts.contains(where: late), case let ids = await behind(), !ids.isEmpty else { return answer }
        var a = answer
        for i in a.facts.indices where late(a.facts[i]) && ids.contains(a.facts[i].id) { a.facts[i].state = .lastKnown; a.facts[i].why = Self.usedSince; if a.outcome == .complete { a.outcome = .partial } }
        return a
    }
    /// The accounts of the merged list whose figure is behind. A limit that is used in full stays full until its reset, so that figure holds.
    private func behind(_ now: Date = Date()) async -> Set<String> {
        guard let use = await (s.usage as? any LimitWatchUse)?.lastUse(), !use.isEmpty else { return [] }
        return Set(await hub.mergedAccounts().filter { a in
            guard a.limits.state == .live, let read = a.limits.at, now.timeIntervalSince(read) > 300, let used = use[Accounts.id(of: a, on: hub.macID)] ?? use[a.id], used > read else { return false }
            return a.limits.value?.contains { $0.isShared && $0.isCurrent(at: now) && ($0.usedPercent ?? 0) >= 100 } != true
        }.map(\.id))
    }
    private static let usedSince = "Used since this was read."
    func read(_ verb: String, _ args: Args, _ who: Who, _ peer: PeerInfo) async throws -> Answer {
        if verb == "live" { return try await live(args, who) }
        if verb == "show", args["topic"] == "setup" {        // the same question as `setup`, asked in the same way
            var a = args; a["topic"] = nil; if a["on"] == nil { a["on"] = a["mac"] }; a["mac"] = nil; if a["field"] == nil { a["field"] = a["id"] }; a["id"] = nil; return try await read("setup", a, who, peer)
        }
        // show, wait and capacity pick the Mac out themselves. Any other read about another Mac is asked there, never answered with this one.
        if verb != "show", verb != "wait", verb != "capacity", let on = try Self.macName(args, "on") {
            guard on != "all" else { throw Failure(.usage, "\(verb) is about one Mac at a time.", fix: "Name one Mac with --on.") }
            let p = try await resolveMac(on)
            if p != hub.macID {
                guard verb != "run-words", verb != "job-card", verb != "rules" else { throw Failure(.usage, Who.noTitles) }      // not even which chat was asked for goes there
                guard who.viaPeer == nil else { throw Failure(.usage, "A question from another Mac cannot be passed on again.") }
                var a = args; a["on"] = nil; let slow = Verbs.slowPeerReads.contains(verb); if slow { a["timeout_s"] = 54 }      // reading every instruction file can take 50 s
                let titles = try verb == "run-facts" && args.flag("titles") == true && who.owner; if verb == "run-facts" { a["on_exact"] = nil; a["titles"] = titles ? true : nil }
                if titles { let id = "r_" + UUID().uuidString.lowercased(); await hub.vouch(id, mark: RequestLog.mark(verb, a)); a["request_id"] = .string(id) }
                var got = try await s.sync.call(peer: p, verb: verb, args: a, caller: who.caller, timeout: slow ? 58 : 16)
                if verb == "fit", got.error == nil {
                    // An older helper ranks every Mac it knows. A yes for one of those is not a yes for the one that was named.
                    guard !got.facts.isEmpty, got.facts.allSatisfy({ $0.what != "mac" || $0.id == p }) else { throw Failure(.failed, "\(p) did not answer for itself alone, so nothing is known of it here.", fix: "Install the same version of Mac Agent Helper on both Macs.") }
                    guard args["drive"] == nil || got.data?["drive"] == args["drive"] else { throw Failure(.failed, "\(p) runs an older version that cannot check a named drive, so that is not known.", fix: "Install the same version of Mac Agent Helper on both Macs.") }
                    if case .object(var d)? = got.data { d["shell_mac"] = .string(hub.macID); got.data = .object(d) }
                }
                if verb == "run-facts" { got = Self.cleaned(got, titles: titles) }
                return try await fromFar(got, p, who, data: !Verbs.omitPeerData.contains(verb))
            }
        }
        switch verb {
        case "now": let shown = try await shown(args, who); return await saysBehind(Self.sayingHidden(now(shown.picture(try await picture(args)), past: try args.date("at"), note: await catalogueNote(), shared: await sharing(who)), shown), args)
        case "show":
            let a = try await show(args, who), topic = args["topic"]?.string ?? "now"
            return await saysBehind(["now", "usage", "fleet"].contains(topic) ? Self.sayingHidden(a, try await shown(args, who, names: Self.showNames(args))) : a, args)
        case "snapshot":
            let scope = try args.text("scope") ?? "me", at = try args.date("at")
            guard scope == "me" || scope == "fleet" else { throw Failure(.usage, "scope must be me or fleet.") }
            if scope == "fleet", at == nil, who.isHere, try args.flag("background") != true { await hub.looked(); await (s.usage as? any LimitWatchUse)?.looked() }
            noteSession(args, who)
            if who.viaPeer == nil, at == nil, scope == "fleet", let a = try await link(args) { return a }
            func words() async -> String { if let at { Past.words(at) } else { await catalogueNote() ?? "" } }
            let pace = try scope == "fleet" && at == nil && who.isHere && args.flag("pace") == true
            func stripMacPaces(_ m: inout MacSnapshot) {
                for j in m.accounts.indices where m.accounts[j].paces != nil || m.accounts[j].cases != nil { m.accounts[j].paces = nil; m.accounts[j].cases = nil }
            }
            func prepareFleet(_ f: FleetSnapshot) async -> FleetSnapshot {
                var f = f
                // A pace belongs only to the merged list in a local answer.
                for i in f.macs.indices { stripMacPaces(&f.macs[i]) }
                if pace { f.accounts = await withPaces(f.accounts, agents: f.macs); f.cases = Self.cases(f.accounts, f.macs) }
                return f
            }
            func pastBytes(_ f: FleetSnapshot) async -> Data {
                guard scope == "fleet" else { var m = f.macs[0]; stripMacPaces(&m); return Wire.bytes(m) }
                return Wire.bytes(await prepareFleet(f))
            }
            guard let since = try args.text("since", max: 40) else {
                if scope == "me", at == nil {
                    var me = await hub.me(); stripMacPaces(&me)
                    let d = await snapshots.me(me)
                    // The round between two Macs: only what is different from the picture that Mac was sent before.
                    if let via = who.viaPeer, try args.flag("small") == true {
                        let moved = try args.flag("moved") == true, before = sentBefore.find(via, try args.text("have", max: 40))
                        if let v = moved ? SameReply.pack(d, before: before) : SmallReply.pack(d, before: before), let mark = v["mark"]?.string {
                            sentBefore.keep(via, mark, d); return Answer(req: "", text: moved ? "" : await words(), data: v)
                        }
                    }
                    return Answer(req: "", text: await words(), raw: d)
                }
                let f = try await picture(args).fleet
                let d = at == nil ? await snapshots.fleet(await prepareFleet(f), pace: pace) : await pastBytes(f)
                return Answer(req: "", text: await words(), raw: d)
            }
            // The app says what it already has ("none" at first), and is not sent it again.
            func unchanged() -> Answer { Answer(req: "", text: "Unchanged.", data: .object(["unchanged": true, "revision": .string(since)])) }
            if !pace, at == nil, await hub.isStill(scope, since) { return unchanged() }
            if scope == "me", at == nil {
                let (rawMe, stamp, until) = await hub.stampedMe(); var me = rawMe; stripMacPaces(&me)
                let (d, rev) = await snapshots.meWithRevision(me)
                await hub.keep(scope, rev, stamp: stamp, until: until)
                return since == rev ? unchanged() : Answer(req: "", text: await words(), raw: Revision.marked(d, rev))
            }
            let (f, stamp, until) = at == nil ? await hub.stamped() : (try await picture(args).fleet, 0, .distantPast)
            let d: Data, rev: String
            if at == nil {
                (d, rev) = await snapshots.fleetWithRevision(await prepareFleet(f), pace: pace)
                if !pace { await hub.keep(scope, rev, stamp: stamp, until: until) }
            } else {
                d = await pastBytes(f); rev = Revision.of(d)
            }
            return since == rev ? unchanged() : Answer(req: "", text: await words(), raw: Revision.marked(d, rev))
        case "series": return try await series(args)
        case "fit": return try await fit(args, who)
        case "find": if try args.flag("saved") == true { return try await historyFind(args) }; return try await find(args)
        case "wait": return try await wait(args, who)
        case "runs":
            if Self.allMacs(args) { return try await chats(args, who) }
            let days = min(366, max(0.04, try args.num("days") ?? 7)), h = s.history
            let after = try args.text("after"), titles = try args.flag("titles") ?? true, may = who.mayReadTitles
            return try await same.answer("runs|\(days)|\(after ?? "")|\(titles)|\(may)") { [self] in try await runs(h, days: days, after: after, titles: titles, may: may) }
        case "icon":
            if try args.flag("list") == true { let ids = ProductIcons.here(); return Answer(req: "", text: ids.joined(separator: ", "), data: .object(["brands": .array(ids.map { .string($0) })])) }
            guard let p = Brand[try args.text("brand") ?? args.need("provider")] else { throw Failure(.usage, "provider must be \(Provider.idList).") }
            guard let d = ProductIcons.png(p) else { throw Failure(.notFound, "\(p.title) is not installed on this Mac.") }
            return Answer(req: "", text: "\(p.title) icon.", data: .object(["png": .string(d.base64EncodedString())]))
        case "usage":
            // Only the providers shown, unless the question names some, or an account (Shown.swift).
            var a = args; if let list = try await shown(args, who).providers { a["providers"] = .array(list.map { .string($0.rawValue) }) }
            return try await usage(a, includeShares: who.isHere)
        case "limit-periods": return try await limitPeriods(args, who, includeOld: who.isHere)
        case "usage-split": return try await usageSplit(args, who)
        case "capacity": return try await capacity(args, who)
        case "limit-facts": return try await limitFacts(args, who)
        case "export": return try await export(args, who)
        case "before": return try await before(args, who)
        case "review": return try await review(args, shown: try await shown(args, who))
        case "look": return try await look(args, who)
        case "reviews": return try await reviews(args)
        case "projects": return try await projects(args, who)
        case "organise-page": return try await organisePage(args, who)
        case "usage-year": return try await usageYear(args)
        case "usage-page": return try await usagePage(args, who)
        case "run-facts": return try await runFacts(args, who, peer)
        case "run-summary": return try await runSummary(args)
        case "run-line": return try await runLine(args)
        case "run-words": return try await runWords(args, who)
        case "job-card": return try await jobCard(args, who)
        case "run-page": return try await runPage(args)
        case "rules": return try await rules(args, who)
        case "outages": return try await outages(args)
        case "setup-scan": return try await setupScan(args)
        case "changes": return try await changes(args, only: who.viaPeer != nil)
        case "switch": return try await modelSwitch(args, only: who.viaPeer != nil)
        case "can": return try await can(args, who)
        case "links": return try await links()
        case "blocked": return try await blocked(args, who)
        case "open-account": return try await openAccount(args, who)
        case "setup": return try await setup(args, who)
        case "awake": return try await awake(args)
        case "fleet-settings": return try await settingsOfAll(args, who)
        case "speed": return try await speed(args)
        case "provider-status": return try await providerStatus(args, who)
        case "carry": return try await carry(args)
        case "github":
            guard let w = try args.text("what") else { return try await github(args, who) }
            guard w == "work" else { throw Failure(.usage, "github has no \(Say.quote(w, max: 30)).", fix: "MacAgentHelper github work") }; return try await githubWork(args)
        case "vpn-state": return await vpnState()
        case "vpn-apps": return try await vpnApps(args)
        case "mailbox": return try await mailbox(args)
        case "history": return try await history(who, what: args["what"], args: args)
        case "week":
            let end = try args.date("ending") ?? Date(), h = s.history; let w = try await within(6, ends: true) { try await h.week(ending: end) }
            let kept = await historyWeek(end); var all = Wire.value(w); if let kept, case .object(var o) = all { o["history"] = Wire.value(kept); all = .object(o) }
            let elsewhere = await weekSplits(from: w.from, to: w.to); if !elsewhere.isEmpty, case .object(var o) = all { o["elsewhere"] = Wire.value(elsewhere.map(\.split)); all = .object(o) }
            return Answer(req: "", text: Say.fit(["\(Say.n(w.runs, "run")), \(w.ownerPrompts) prompts by the owner, \(w.tokensOut) tokens out, week to \(Say.clock(w.to))."] + w.notes.map { Text.safe($0, max: 160) } + (kept.map { ["This week, \(Say.n($0.chats, "chat")) checked, \($0.waiting) waiting."] } ?? []) + elsewhere.map { SplitWords.week($0.split, account: $0.account) }, tokens: 400, more: ""), data: all)
        default:
            return Answer(req: "", text: "Settings, without any logins or keys.", data: Wire.value(await ctx.config.value))
        }
    }
    /// Whoever asks for current readings only gets them read now. A Mac that was named and does not answer is said so, with the age of what is known of it.
    /// Without a name the others are asked too, and the answer says which of them are old.
    func askLive(_ verb: String, _ args: Args, _ who: Who) async throws {
        guard who.viaPeer == nil, args["at"] == nil, ["now", "show", "snapshot", "fit"].contains(verb), args["on"] == nil || verb == "show", verb != "snapshot" || args["scope"] == "fleet" else { return }
        // Only the local app's Refresh button requests a full limit check. CLI reads keep their used-account policy.
        if verb == "now", who.app, who.isHere { return try await hub.refreshUsageNow() }
        let topic = args["topic"]?.string ?? "now"
        guard verb != "show" || ["now", "fleet", "usage", "macs", "drives", "network", "holds", "vpn", "needs", "blocked"].contains(topic) else { return }      // the rest is asked there each time
        let named = verb != "show" ? nil : try Self.macName(args, "mac") ?? Self.macName(args, "on") ?? (topic == "macs" ? Self.macName(args, "id") : nil)
        // Limits are asked for by this Mac itself: once, and only of an account that was used since its figures were read. Beside that the other Macs are asked, so the longer of the two is all there is to wait.
        // A Mac that is asked over a link, and one that is asked about another Mac, starts nothing for it.
        let hasLimits = verb == "show" ? ["now", "fleet", "usage", "blocked"].contains(topic) : verb != "fit"
        guard let named else {
            async let limits: Void = askLimits(hasLimits); _ = await hub.askNow(await ctx.config.value.peers.map(\.id)); return await limits
        }
        let id = try await resolveMac(named); guard id != hub.macID else { return await askLimits(hasLimits) }
        guard await hub.askNow([id]).contains(id) else { return }
        let old = await hub.fleet().macs.first { $0.id == id }, name = Text.safe(old?.title ?? id, max: 30), seen = old.flatMap { $0.takenAt.timeIntervalSince1970 > 86400 ? $0.takenAt : nil }
        throw Failure(.stale, "\(name) did not answer just now. \(seen.map { "Its last reading is \(Say.howOld($0)) old." } ?? "Nothing is known of it yet.")", fix: "Check that Mac, or leave out --require-live to read what is known.", retry: "safe")
    }
    private func askLimits(_ wanted: Bool) async { if wanted, let limits = s.usage as? any LimitWatchUse, await limits.askUsed() { await hub.refreshAccounts() } }
    func picture(_ args: Args) async throws -> Past.Picture {
        let f = await hub.fleet(); guard let at = try args.date("at") else { return Past.Picture(fleet: f) }
        return try await Past.picture(at, now: f, db: ctx.db)
    }

    func now(_ picture: Past.Picture, past: Date?, note: String? = nil, shared: Sharing? = nil) -> Answer {
        let f = picture.fleet
        guard let past else { return Self.today(f, note: note, shared: shared, failed: ctx.db.saving.failures) }
        let me = f.macs[0]; var lines = ["\(Text.safe(me.title, max: 30)) · \(Past.words(past))", Past.line(me)]
        lines.append(me.awake.map { $0.awake ? "It was being kept awake." : "It was not being kept awake." } ?? "Awake: not recorded.")
        let open = f.needs.filter { $0.isDue(at: past) }.count; if open > 0 { lines.append(Say.n(open, "pending item") + ".") }
        // Fullest first, so a cut never hides the one that matters.
        func worst(_ a: AccountUsage) -> Double { a.limits.value?.filter { !$0.resetPassed(at: past) }.compactMap(\.usedPercent).max() ?? -1 }
        for a in f.accounts.sorted(by: { worst($0) > worst($1) }) { lines.append("\(a.provider.title) \(Say.quote(a.displayName, max: 64)): \(Say.limits(a, now: past))") }
        lines += f.macs.dropFirst().map(Past.line) + me.drives.filter { $0.kind != .internal }.map { picture.drive($0, on: me, name: Say.ownDrive($0)) }
        return Answer(req: "", outcome: .partial, text: Say.fit(lines, tokens: 210, more: "Try: MacAgentHelper show usage"), facts: picture.facts(Self.nowFacts(f)))
    }

    /// The one that was named, by ID or else by name. `every`: the same drive or store on several Macs is not a doubt.
    static func only<T>(_ rows: [T], _ args: Args, _ what: String, every: Bool = false, _ names: (T) -> [String]) throws -> [T] {
        guard let id = try args.text("id", max: 120) else { return rows }
        let exact = rows.filter { names($0).first == id }; if !exact.isEmpty { return exact }
        let near = rows.filter { names($0).contains { $0.lowercased() == id.lowercased() } }
        guard !near.isEmpty else { throw Failure(.notFound, "No \(what) called \(Say.quote(id, max: 40)) is known.", fix: "Leave out the name to see them all.") }
        guard every || near.count == 1 else { throw Failure(.ambiguous, "\(near.count) answer to \(Say.quote(id, max: 40)).", fix: "Use an ID. --json shows them.") }
        return near
    }

    func show(_ args: Args, _ who: Who) async throws -> Answer {
        let topic = try args.text("topic") ?? "now"
        if topic == "change" { return try await showChange(args) }
        // Only the providers shown, unless one is asked for by name, or an account (Shown.swift).
        let past = try args.date("at"), picture = try await shown(args, who, names: Self.showNames(args)).picture(try await self.picture(args)), f = picture.fleet
        var macs = f.macs, unasked: String?
        let named = try Self.macName(args, "mac") ?? Self.macName(args, "on") ?? (topic == "macs" ? Self.macName(args, "id") : nil)
        if let m = named {
            let id = try await resolveMac(m)
            // These are kept on the Mac itself, so they are asked there. This Mac's would be somebody else's answer.
            if id != f.me, ["request", "history"].contains(topic) || ["network", "state"].contains(topic) && (past != nil || args["since"] != nil) {
                guard who.viaPeer == nil else { throw Failure(.usage, "A question from another Mac cannot be passed on again.") }
                var a = args; a["mac"] = nil; a["on"] = nil
                return try await fromFar(try await s.sync.call(peer: id, verb: "show", args: a, caller: who.caller, timeout: 16), id, who, lookups: topic == "request")
            }
            // Its helper dates each of these by itself. Here they only have the time its last message came, which can be newer than what it read.
            if id != f.me, ["backup", "sync", "storage"].contains(topic), past == nil, who.viaPeer == nil {
                var a = args; a["mac"] = nil; a["on"] = nil
                do {
                    let got = try await s.sync.call(peer: id, verb: "show", args: a, caller: who.caller, timeout: 16)
                    guard let e = got.error, [.appDown, .sandboxed, .peerDown].contains(e.code) else { return try await fromFar(got, id, who) }
                    unasked = Text.safe(e.message, max: 160)
                } catch let e as Failure where e.code != .usage { unasked = Text.safe(e.message, max: 160) }
            }
            macs = f.macs.filter { $0.id == id }
            guard !macs.isEmpty else { throw Failure(.notFound, "\(Say.quote(m, max: 30)) has sent no reading yet, so nothing is known of it.", fix: "MacAgentHelper wait mac \(id) --up-to 90s") }
        }
        let me = macs[0], mine = me.id == f.me
        /// Its own helper could not be asked, so how old each part is, is not known.
        func dated(_ topic: String, _ macs: [MacSnapshot]) async -> [Fact] {
            var r = await readings(topic, macs); guard let unasked else { return r }
            for i in r.indices { r[i].why = unasked; r[i].ageSeconds = nil; if r[i].state == .live { r[i].state = .lastKnown } }
            return r
        }
        let last = unasked.map { ["\($0) This is from its last message, \(Say.age(me.takenAt)). When it was read is not known."] } ?? []
        func title(_ m: MacSnapshot) -> String { Text.safe(m.title, max: 30) + (m.state == .live ? "" : m.state == .unknown ? " (unknown)" : " (last known \(Say.age(m.takenAt)))") }
        func out(_ lines: [String], _ facts: [Fact] = [], next: [String] = [], data: JSONValue? = nil, more: String = "Add --json for all of it.") -> Answer {
            Answer(req: "", outcome: facts.contains { $0.state != .live } ? .partial : .complete, text: Say.fit((past.map { [Past.words($0)] } ?? []) + lines, tokens: 400, more: more), facts: picture.facts(facts), data: data, next: next)
        }
        switch topic {
        case "now": return now(picture, past: past, note: await catalogueNote(), shared: named == nil ? await sharing(who) : nil)
        case "usage":
            let accounts = past == nil && who.isHere ? await withPaces(f.accounts, agents: f.macs) : f.accounts
            let list = try Self.only(accounts.filter { a in named == nil || past != nil || a.signedInOn.contains(me.id) }, args, "account") { [$0.id, $0.displayName, Plain.account($0)] }
            let titles = Dictionary(f.macs.map { ($0.id, Text.safe($0.title, max: 30)) }, uniquingKeysWith: { a, _ in a }); var lines = list.map { Say.account($0, past: past, macs: titles) } + (named != nil && past != nil ? ["Which accounts were on that Mac then is not recorded, so none are left out."] : [])
            let together = named == nil && args["account"] == nil && accounts.contains { $0.paces != nil } ? Self.cases(accounts, f.macs) : []; lines = Say.order(together, accounts) + lines
            var data: [String: JSONValue] = [:]
            if !together.isEmpty { data["cases"] = .array(together.map(Say.useCase)) }
            if who.isHere, past == nil, args["account"] == nil {
                let extra = Self.providerLimits(macs, now: Date())
                if !extra.isEmpty {
                    lines += extra.map(\.line)
                    data["providerLimits"] = .array(extra.map(\.value))
                }
            }
            var a = out(lines.isEmpty ? ["No accounts found yet."] : lines, list.map(Say.fact), data: data.isEmpty ? nil : .object(data))
            if list.contains(where: Say.isDated) { a.outcome = .partial }
            return a
        case "macs":
            let lines = macs.flatMap { m in past == nil ? [Say.macLine(m, isMe: m.id == f.me)] + (m.mail.map { ["  iCloud: " + MailWords.note($0, now: Date())] } ?? []) : [Past.line(m)] }
            guard past == nil, named != nil, let m = macs.first else { return out(lines, macs.map { Say.fact($0, me: f.me) }, next: past == nil ? ["MacAgentHelper show macs <mac>"] : []) }
            let own = StillWords.lines(m) + m.accounts.filter { Accounts.isBlank($0) && $0.limits.value != nil }.map { "\($0.provider.title) on this Mac, account not known: \(Say.limits($0))" }        // figures nobody can put a name to
            // All of it, however long: this is where an agent judges its own job. How long the answer has stood is this Mac's own count where the readings do not say.
            let now = Date(), kept = m.id == f.me ? await hub.roomNow : nil, x = MacFull(m, began: kept.flatMap { $0.answer == m.readiness.answer ? Date(timeIntervalSince1970: $0.began) : nil }, now: now)
            var a = out([], [Say.fact(m, me: f.me)], data: .object(["machine": Wire.value(x), "agents": Wire.value(m.agents), "readings": m.host?.readings.map { Wire.value($0) } ?? .null]))
            a.text = (lines + Say.full(x, now: now) + own + Say.breakdown(m)).joined(separator: "\n"); return a
        case "drives":
            let rows = try Self.only(macs.flatMap { m in m.drives.map { (m, $0) } }, args, "drive", every: true) { [$0.1.id, $0.1.name, $0.1.label ?? ""] }
            return out(rows.isEmpty ? ["No drives read yet."] : rows.map { past == nil ? Say.driveLine($1, on: title($0)) + Say.share($1, on: $0) : picture.drive($1, on: $0) }, rows.map { Say.fact($1, on: $0, me: f.me) }, next: past == nil && rows.contains { $1.kind == .network && Say.check(of: $1, on: $0) == nil } ? ["MacAgentHelper can drives"] : [])
        case "apps":
            guard past == nil else { throw Failure(.usage, "Past versions are not kept in this list.", fix: "MacAgentHelper changes says when each one changed.") }
            return out(AppsWords.lines(f.macs, on: named == nil ? nil : me.id), macs.map { AppsWords.fact($0, me: f.me) }, data: .object(["tools": Wire.value(ToolDifferences.compare(f.macs).filter { d in named == nil || d.macs.contains { $0.mac == me.id && !$0.versions.isEmpty } })]))
        case "fleet":
            var f = f; if named != nil { f.macs = macs; f.accounts = f.accounts.filter { $0.signedInOn.contains(me.id) }.map { var a = $0; a.signedInOn = [me.id]; return a } }       // the other Macs are not in this answer, so they are not named by an id
            // Its data, facts, text and outcome say the same of a figure that is behind.
            if past == nil, case let ids = await behind(), !ids.isEmpty { for i in f.accounts.indices where ids.contains(f.accounts[i].id) { f.accounts[i].limits.state = .lastKnown; f.accounts[i].limits.why = Self.usedSince } }
            let at = Date(), answer = FleetAnswer(f, now: at)
            return out(Say.fleet(f, now: at, answer: answer), macs.map { var m = $0; m.title = Plain.mac(m.title, m.id); return Say.fact(m, me: f.me) } + f.accounts.map { var a = $0; a.displayName = Plain.account($0); return Say.fact(a) }, data: Wire.value(answer), more: "Use MacAgentHelper snapshot fleet --json.")
        case "state" where past != nil || args["since"] != nil: return try await pastState(args, title(me))
        case "state": return out(macs.map { "\(title($0)): \(Say.condition($0.condition, tools: $0.state == .live ? $0.tools : nil))" }, await readings("state", macs), next: ["MacAgentHelper show apps"])
        case "network" where past != nil || args["since"] != nil: return try await pastNetwork(args, title(me))
        case "network": return out(macs.map { "\(title($0)): \(Say.network($0.network))\(Say.tailnet($0))" }, await readings("network", macs))
        case "holds":
            let at = Date(), seen = await readings("holds", macs, now: at)
            let rows: [(MacSnapshot, Hold, Fact)] = zip(macs, seen).flatMap { m, list in
                (m.awake?.holds ?? []).filter { args["id"] == nil || args["id"]?.string == $0.id }.map { (m, $0, Say.holdFact($0, on: m, list: list, now: at)) }
            }
            if let id = try args.text("id", max: 40) {
                // One hold: is it there, and is it in force. A list that is old, or from another reason, answers neither.
                guard let (m, h, fact) = rows.first else {
                    if seen.allSatisfy({ $0.state == .live }) { throw Failure(.notFound, "No hold \(Say.quote(id, max: 40)) on \(macs.map { Text.safe($0.title, max: 30) }.joined(separator: " or ")).", fix: "MacAgentHelper show holds") }
                    return out(["Hold \(Say.quote(id, max: 40)): unknown. Not every Mac's list is current."], seen)
                }
                let now = fact.values["active"]?.bool
                let rest = m.awake?.report.map { String(($0.mac ? Say.awake($0) : Say.rest($0)).dropLast()) } ?? "This Mac may sleep"
                let word = now == nil ? "not confirmed lately" : now == true ? "in force" : m.awake?.mode == .off ? "saved, but Keep awake is off. \(rest)" : "saved, but not in force. \(rest)"
                return out(["Hold \(Say.id(h.id)) on \(title(m)): \(word). Ends \(Say.clock(h.until)). For \(Say.quote(h.reason)), by \(Say.tool(h.by))."], [fact], data: Wire.value([h]))
            }
            let lines = zip(macs, seen).map { m, list in
                let saved = list.values["saved"]?.double, active = list.values["active"]?.double
                let counts = saved.map { " \(Say.n(Int($0), "hold")) saved, " + (active.map { "\(Int($0)) active." } ?? "active count unknown.") } ?? ""
                return "\(title(m)): " + (list.state == .live && m.awake?.holds.contains(where: { $0.until <= at }) != true ? Say.awake(m) + (m.awake?.report?.mode == .off ? "" : counts) : "Awake: not confirmed lately." + counts)
            }
            return out(lines + rows.map { m, h, fact in
                return "\(Say.id(h.id)) on \(Text.safe(m.title, max: 30)) by \(Say.tool(h.by)) until \(Say.clock(h.until)): \(Say.quote(h.reason))." + (fact.state == .live ? Say.force(h, m.awake?.report) : " It is not confirmed.")
            }, seen + rows.map(\.2), data: Wire.value(rows.map(\.1)))
        case "vpn":
            return out(macs.map { "\(title($0)): \(Say.vpn($0.proxy))" }, macs.map { Say.vpnFact($0, me: f.me) })
        case "storage":
            let stores = try Self.only(macs.flatMap { m in (m.storage?.stores ?? []).map { (m, $0) } }, args, "store", every: true) { [$0.1.spec.id, $0.1.spec.tool.rawValue, $0.1.spec.title] }
            let lines: [String] = stores.map { m, s in Say.store(s, prefix: m.id == f.me ? "" : title(m) + ": ") }
            return out(lines.isEmpty ? ["No storage reading yet."] : lines + last, await dated("storage", macs), data: Self.storage(macs, stores))
        case "sync":
            let r = await dated("sync", [me]); guard let y = me.sync else { return out(["\(title(me)): sync state not known yet."], r) }
            return out((mine ? [] : [title(me) + ":"]) + Say.sync(y, macs: Dictionary(f.macs.map { ($0.id, Text.safe($0.title, max: 30)) }, uniquingKeysWith: { a, _ in a })) + last, r, data: Wire.value(y))
        case "backup":
            let r = await dated("backup", [me]); guard let b = me.backup else { return out(["\(title(me)): whether chats are saved is not known yet."], r) }
            return out((mine ? [] : [title(me) + ":"]) + Say.backup(b) + last, r, data: Wire.value(b))
        case "needs":
            return try await showNeeds(args, f, on: named == nil ? nil : me.id, past: past, who)
        case "history":
            let to = past ?? Date(), ev = try await ctx.db.events(from: to.addingTimeInterval(-(try args.span("since", or: 86400))), to: to, limit: 200).filter { e in args["id"] == nil || args["id"]?.string == e.id }
            let names = Dictionary(f.macs.map { ($0.id, Text.safe($0.title, max: 30)) }, uniquingKeysWith: { a, _ in a })
            return out(ev.isEmpty ? ["Nothing was recorded in that time."] : ev.map { "\(Say.clock($0.at)) \(names[$0.mac] ?? $0.mac): \(Text.safe($0.text, max: 120))" }, data: Wire.value(ev), more: "Use a shorter --since.")
        case "request": return try await request(args, who)
        case "blocked": return try await blocked(f, me, who, current: past == nil)
        default: throw Failure(.usage, "There is no topic called \(Say.quote(topic, max: 30)).", fix: "MacAgentHelper show fleet, usage, macs, apps, drives, network, setup, blocked, needs, request, storage, sync, backup, vpn, history or holds")
        }
    }

    /// The stores the words are about, and no others, each with the Mac it is on: one Mac as itself, several in a list.
    static func storage(_ macs: [MacSnapshot], _ shown: [(MacSnapshot, StoreStatus)]) -> JSONValue? {
        let read = macs.filter { $0.storage != nil }, with = read.filter { m in shown.contains { $0.0.id == m.id } }, list = with.isEmpty ? read : with
        let all: [JSONValue] = list.map { m in .object(["mac": .string(m.id), "roots": Wire.value(m.storage?.roots ?? []), "stores": Wire.value(shown.filter { $0.0.id == m.id }.map(\.1))]) }
        return all.count == 1 ? all[0] : all.isEmpty ? nil : .object(["macs": .array(all)])
    }
    private func blocked(_ f: FleetSnapshot, _ me: MacSnapshot, _ who: Who, current: Bool) async throws -> Answer {
        var lines: [String] = [], facts: [Fact] = []
        if current, me.id == f.me, let saving = Self.saveWarning(ctx.db.saving.failures, mac: me.id) {
            facts.append(saving)
            if let reason = saving.why { lines.append(reason) }
        }
        if me.state != .live { lines.append("This Mac's readings are not current. \(me.why ?? "")") }
        lines += StillWords.lines(me)
        if let d = me.drives.startupDisk, (d.knownSpare ?? 0) < 0 { lines.append("The startup disk is below its minimum by \(Text.bytes(-d.spareBytes)): \(Text.bytes(d.freeBytes)) free, minimum \(Text.bytes(d.keepFreeBytes)).") }
        for a in f.accounts where a.limits.state == .live { for w in a.limits.value ?? [] where (w.usedPercent ?? 0) >= 95 && w.isCurrent() { lines.append("\(a.provider.title) \(Say.quote(a.displayName, max: 64)) \(Say.name(w.title, max: 40)) is \(Say.pct(w.usedPercent))\(Say.read(w.readAt ?? a.limits.at))\(w.resetsAt.map { ", resets \(Say.clock($0))" } ?? "").") } }
        for x in me.storage?.stores ?? [] where x.phase == .away || x.phase == .needsAttention { lines.append("\(x.spec.title): \(Text.safe(x.message, max: 140))") }
        if me.network?.online == false { lines.append("This Mac is offline.") }
        if me.proxy?.state == .failed { lines.append(me.proxy?.vpn.map { $0.said + ($0.note.map { " " + Text.safe($0, max: 200) } ?? "") } ?? "The VPN is not working.") }
        for n in RequestList(f).pending { lines.append("\(Say.id(n.id)) waits for the owner: \(Say.quote(n.text)).") }
        let m = s.mac
        if me.id == f.me {
            do { for e in try await within(7, { await m.recentRefusals(minutes: 30) }).prefix(5) { lines.append("\(Say.clock(e.at)) macOS refused: \(Text.safe(e.text, max: 120))") } }
            catch { lines.append("macOS refusals could not be read in time, so they are unknown."); facts.append(Fact(what: "refusals", id: me.id, state: .unknown, ageSeconds: nil, src: "macos", why: "No answer in time.")) }
        }
        return Answer(req: "", outcome: facts.isEmpty ? .complete : .partial, text: Say.fit(lines.isEmpty ? ["Nothing known is blocking work on this Mac."] : lines, tokens: 400, more: ""), facts: facts)
    }

    private func series(_ args: Args) async throws -> Answer {
        let to = try args.date("to") ?? Date(), from = try args.date("from") ?? to.addingTimeInterval(-86400)
        guard from < to else { throw Failure(.usage, "from must be before to.") }
        var names = try args.list("names") ?? []
        if let p = args["prefix"]?.string { names += try await ctx.db.seriesNames(prefix: p) + (await hub.recorder.names.filter { $0.hasPrefix(p) }) }
        guard !names.isEmpty else { throw args["prefix"] == nil ? Failure(.usage, "Give names or a prefix.") : Failure(.notFound, "Nothing is recorded under that name yet.") }
        var out: [Series] = []
        let gaps = try await hub.gaps(from: from, to: to)
        for n in Array(Set(names)).sorted().prefix(60) { out.append(Series(id: n, title: n.split(separator: "/").dropFirst().joined(separator: " "), unit: n.hasPrefix("disk/") ? "GB" : ["usage/", "cpu/", "pcores/", "gpu/", "pressure/"].contains(where: n.hasPrefix) ? "%" : n.hasPrefix("swap/") ? "MB/s" : n.hasPrefix("tokens/") ? "tokens" : "", points: Self.thin(try await hub.points(n, from: from, to: to), sum: n.hasPrefix("tokens/")))) }
        if !gaps.isEmpty { for i in out.indices { let g = GapLog.about(out[i].id, mac: hub.macID, gaps); out[i].gaps = g.isEmpty ? nil : g } }
        return Answer(req: "", text: "\(out.count) series.", raw: Wire.bytes(out))
    }
    /// At most about 600 points. Gaps survive; each slot keeps its highest value, so a spike is never lost.
    static func thin(_ p: [SeriesPoint], to limit: Int = 600, sum: Bool = false) -> [SeriesPoint] {
        guard p.count > limit, let a = p.first?.at.timeIntervalSinceReferenceDate, let b = p.last?.at.timeIntervalSinceReferenceDate, b > a else { return p }
        let step = (b - a) / Double(limit / 2); var out: [SeriesPoint] = []; out.reserveCapacity(limit + 2)
        var slot = 0.0, best = -1, high = 0.0, gap = -1      // best and gap are places in p
        func flush() {
            let g = gap >= 0 ? p[gap] : nil, x = best >= 0 ? SeriesPoint(at: p[best].at, value: high) : nil
            if let g, let x, g.at < x.at { out.append(g); out.append(x) } else { if let x { out.append(x) }; if let g { out.append(g) } }
        }
        for i in p.indices {
            let s = ((p[i].at.timeIntervalSinceReferenceDate - a) / step).rounded(.down); if s != slot { flush(); slot = s; best = -1; gap = -1 }
            guard let v = p[i].value else { gap = i; continue }
            if best < 0 { best = i; high = v } else if sum { high += v } else if v > high { best = i; high = v }
        }
        flush(); return out
    }

    private func fit(_ args: Args, _ who: Who) async throws -> Answer {
        let one = args["on"] != nil || who.viaPeer != nil        // one Mac was named, so only that one may answer
        let want = try args.gigabytes("disk_gb") ?? 0, target = args["drive"] == nil || args["drive"] == .null ? nil : try args.exact("drive"), named = try args.text("for", max: 40), job = named.flatMap { Say.Job(rawValue: $0.lowercased()) }
        if job != nil, (await hub.can?.first { $0.topic == "xcode" }).map({ Date().timeIntervalSince($0.at) > Say.Job.counts }) ?? true { _ = await hub.works.recent(hub, wait: 6) }
        if target != nil { await hub.refreshDrives(); if await hub.me().drives.contains(where: { $0.kind == .network && ($0.id == target || $0.name == target || $0.label == target) }) { _ = await hub.works.recent(hub, wait: 8) } }
        if !one { await hub.askThoseHere() }; let end = try args.num("lasts_s", accepting: { $0 >= 0 && $0 <= HereUntil.longest }).map { Date().addingTimeInterval($0) }
        let f = await hub.fleet()
        func aimed(_ m: MacSnapshot) throws -> DriveInfo? {
            guard let target else { return nil }; if let d = m.drives.first(where: { $0.id == target }) { return d }
            let near = m.drives.filter { [$0.name, $0.label ?? ""].contains { $0.lowercased() == target.lowercased() } }
            guard near.count < 2 else { throw Failure(.ambiguous, "More than one drive on \(Text.safe(m.title, max: 30)) is called \(Say.quote(target, max: 40)).", fix: "Use its id from MacAgentHelper show drives.") }; return near.first
        }
        if let target, try !f.macs.contains(where: { try aimed($0) != nil }) { throw Failure(.notFound, "No drive called \(Say.quote(target, max: 40)) is known on these Macs.", fix: "MacAgentHelper show drives") }
        var rows: [(Int, String, Fact, Int)] = []
        for m in one ? [f.macs[0]] : f.macs {
            var fact = Say.fact(m, me: f.me); let d = try aimed(m); var to: (drive: DriveInfo?, name: String, bytes: Int64, answers: Bool?)?
            // What is written elsewhere does not need the room on the startup disk too. That one only has to be above its own minimum.
            if let target { to = (d, target, want, nil); if let d { to!.answers = await hub.answers(d, on: m, within: 90) } }
            let same = target == nil || d.map { $0.id == m.drives.startupDisk?.id } == true, row = Say.fitRow(m, bytes: same ? want : 0, job: job, to: to, end: end); fact.values.merge(Say.stay(m, until: end)) { _, b in b }
            if let e = to?.drive ?? (same ? m.drives.startupDisk : nil) { fact.values["drive_id"] = .string(e.id); fact.values["after_bytes"] = e.knownSpare.map { .number(Double($0.subtractingReportingOverflow(want).partialValue)) } ?? .null; if target != nil { fact.values["drive_spare_gb"] = Say.gb(e.knownSpare) } }
            fact.values["fits"] = row.2 == .yes ? true : row.2 == .no ? false : .null; fact.values["answer"] = .string(row.2.rawValue); fact.values["reasons"] = .array(row.3.map { .string($0) })
            if m.state == .live, let d = m.drives.startupDisk { fact.values["spare_gb"] = Say.gb(d.knownSpare) }
            rows.append((row.0, row.1, fact, m.state == .live ? Staying(m).rank(until: end) : 0))
        }
        rows.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.3 > $1.3 }      // of two that fit, the one that stays, on mains and with a steady connection
        if args["repo"] != nil, args["repo"] != .null { _ = try Self.githubAsked(["repo": args["repo"]!]) }
        var lines = rows.map(\.1); if !rows.contains(where: { $0.0 < 2 }) { if !one { lines.insert("No Mac is known to have room.", at: 0) } }
        if let r = try args.text("repo", max: 400) { lines += try await fitGitHub(r, one: one, &rows) }
        if job != nil { lines.append("This job needs Xcode, its licence and its set-up on the Mac that runs it.") } else if let named { lines.append("Only capacity checked. What \(Say.quote(named, max: 40)) needs is not known here. Known jobs: ios-build, xcode, ios-simulator.") }
        // Where there is room for it: the place with every reading of the first Mac, for a job this cannot judge.
        if let first = rows.first?.2.id, case let l = "All readings: MacAgentHelper show macs \(first)", lines.reduce(l.count + 1, { $0 + $1.count + 1 }) <= 1000 { lines.append(l) }
        return Answer(req: "", outcome: rows.contains { $0.0 == 2 } ? .partial : .complete, text: Say.fit(lines, tokens: 300, more: ""), facts: rows.map(\.2), data: .object((who.viaPeer == nil ? ["shell_mac": .string(f.me), "checked_mac": one ? .string(f.me) : .null] : ["checked_mac": .string(f.me)]).merging(target.map { ["drive": .string($0)] } ?? [:]) { a, _ in a }))
    }

    private func find(_ args: Args) async throws -> Answer {
        let q = try args.need("q", max: 200), limit = Int(min(50, max(1, try args.num("limit") ?? 6))), low = q.lowercased()
        let f = await hub.fleet(); var lines: [String] = [], facts: [Fact] = [], seen: Set<String> = [], next: [String] = [], partial = false
        for m in f.macs { for d in m.drives where [d.id, d.name, d.label ?? "", d.purpose ?? ""].contains(where: { $0.lowercased().contains(low) }) && (seen.insert(d.id).inserted || m.state == .live) {
            lines.append("\(Say.drive(d)): \(m.state == .live ? "on" : "last known on") \(Text.safe(m.title, max: 30)), \(Say.free(d)). Id \(Say.id(d.id))."); facts.append(Say.fact(d, on: m, me: f.me)) } }
        for d in try await hub.seenDrives() where !seen.contains(d.id) && [d.id, d.name, d.label ?? ""].contains(where: { $0.lowercased().contains(low) }) {
            lines.append("Drive \(Say.quote(d.label ?? d.name, max: 40)): not connected. Last known on \(Say.id(d.mac)) \(Say.age(d.seen)). Id \(Say.id(d.id)).")
            facts.append(Fact(what: "drive", id: d.id, state: .lastKnown, ageSeconds: Say.secs(d.seen), src: "record", values: ["on": .null, "last_on": .string(d.mac)])); next = ["MacAgentHelper wait drive <id> --up-to 90s"] }
        let h = s.history; var hits: [SearchHit] = []
        do { hits = try await within(4, ends: true) { try await h.search(q, limit: limit) } } catch { partial = true; lines.append("Past work could not be searched just now, so it is unknown.") }
        let gaps = await pastGaps(); if !gaps.isEmpty, !partial { partial = true; if hits.isEmpty { lines.append("Nothing found in the past work read so far.") } }
        lines += hits.map { "\($0.kind) \($0.at.map { Say.clock($0) } ?? "") on \(Say.id($0.mac)): \(Say.quote($0.title, max: 60)) \(Say.quote($0.snippet, max: 120)). Id \(Say.id($0.id))." }
        lines += Say.gaps(gaps); if hits.isEmpty, facts.isEmpty { if lines.isEmpty { lines = ["Nothing found in the names of drives or in past work. Files on a drive are not searched."] }; lines.append(Say.searched) }
        return Answer(req: "", outcome: partial ? .partial : .complete, text: Say.fit(lines, tokens: 500, more: "Use more exact words."), facts: facts, data: Wire.value(hits), next: facts.isEmpty && hits.isEmpty ? ["MacAgentHelper show drives"] : next)
    }
}

extension Router {
    static func providerLimits(_ macs: [MacSnapshot], now: Date) -> [(line: String, value: JSONValue)] {
        var result: [(String, JSONValue)] = []
        for mac in macs {
            for row in mac.allowances ?? [] {
                let windows = row.windows.filter { mac.state == .live && row.isCurrent($0, at: now) }
                let label = row.title + (row.slot > 1 ? " \(row.slot)" : "") + " on " + Say.quote(mac.title, max: 30)
                let amounts = windows.compactMap { w in w.usedPercent.map { "\(Say.quote(w.title, max: 20)) \(Int($0))% used" } }
                let detail = amounts.isEmpty ? "No current reading." : amounts.joined(separator: ", ")
                result.append((label + " · " + detail, .object([
                    "mac": .string(mac.id), "provider": .string(row.product), "slot": .number(Double(row.slot)),
                    "source": .string(row.source), "checkedAt": row.checkedAt.map(Wire.value) ?? .null,
                    "windows": Wire.value(windows)
                ])))
            }
        }
        return result
    }
}
