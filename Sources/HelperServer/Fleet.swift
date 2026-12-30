import Foundation
import HelperCore

/// `MacAgentHelper show fleet`: every Mac and account in a few dated lines, for an agent that has to choose where to work.
struct FleetAnswer: Codable, Sendable {
    struct Mac: Codable, Sendable { var id: String, title: String, state: Freshness, at: Date?, room: String, why: [String], working: Int?, agents: [String: Int]?, freeBytes: Int64?, spareBytes: Int64?, connection: String?, vpn: Bool?, os: String?, app: String?, life: String?, because: String?, lifeAt: Date? }
    struct Account: Codable, Sendable { var id: String, name: String, provider: String, on: [String], state: Freshness, window: String?, usedPct: Double?, resets: Date?, readAt: Date? = nil }
    struct Version: Codable, Sendable, Equatable { var id: String, title: String, macs: [String: String] }
    /// How two Macs reach each other, as the last test between them found it. A pair that was never tested is not here.
    struct Link: Codable, Sendable { var from: String, to: String, on: String?, receiveBytesS: Double?, sendBytesS: Double?, at: Date }
    var links: [Link] = [], me: String, macs: [Mac], accounts: [Account], versions: [Version], noReply: [String]

    init(_ f: FleetSnapshot, now: Date = Date()) {
        me = f.me
        macs = f.macs.map { m in
            let life = m.life?.state == .here ? nil : m.life
            let v = Say.verdict(m), live = m.state == .live, d = m.drives.startupDisk, busy = m.agents.filter(\.isWorking), n = m.network
            return Mac(id: m.id, title: Plain.mac(m.title, m.id), state: m.state, at: m.takenAt.timeIntervalSince1970 > 0 ? m.takenAt : nil, room: v.answer.rawValue, why: v.why, working: live ? busy.count : nil, agents: live ? Dictionary(busy.map { ($0.tool, 1) }, uniquingKeysWith: +) : nil,
                       freeBytes: d?.knownFree, spareBytes: d?.knownSpare, connection: live ? n.map { $0.online ? Text.safe($0.interface, max: 20) : "offline" } : nil, vpn: live ? n?.vpnActive : nil, os: m.osVersion.isEmpty ? nil : Text.safe(m.osVersion, max: 20), app: m.state == .unknown || m.appVersion.isEmpty ? nil : Text.safe(m.appVersion, max: 20),
                       life: life?.state.rawValue, because: life?.because?.rawValue, lifeAt: life?.at)
        }
        accounts = f.accounts.filter { !Accounts.isBlank($0) && !$0.signedInOn.isEmpty }.map { a in
            // The one that stops it first. A window that has reset since it was read says nothing about now.
            let w = a.limits.state == .unknown ? nil : a.limits.value?.filter { $0.isCurrent(at: now) && $0.extra != true && $0.usedPercent != nil }.max { $0.usedPercent! < $1.usedPercent! }
            return Account(id: a.id, name: Plain.account(a), provider: a.provider.rawValue, on: a.signedInOn, state: a.limits.state, window: w?.title, usedPct: w?.usedPercent, resets: w?.resetsAt, readAt: w == nil ? nil : a.limits.at)
        }.sorted { ($0.usedPct ?? 101, $0.name) < ($1.usedPct ?? 101, $1.name) }
        links = Self.links(f)
        noReply = f.macs.filter { $0.state != .live }.map(\.id); versions = Self.differences(f.macs.filter { $0.state == .live })
    }
    static func links(_ f: FleetSnapshot) -> [Link] {
        let ids = Set(f.macs.map(\.id)); var pairs: Set<Set<String>> = [], all: [Link] = []
        for r in f.macs.flatMap({ $0.speeds ?? [] }).sorted(by: { $0.at > $1.at }) where r.kind == .mac {
            guard let to = r.to, ids.contains(to), ids.contains(r.from), pairs.insert([r.from, to]).inserted else { continue }
            var on = r.here?.kind.title; if let h = on, let t = r.there?.kind.title, t != h { on = "\(h) to \(t)" }
            all.append(Link(from: r.from, to: to, on: on, receiveBytesS: r.figures.down, sendBytesS: r.figures.up, at: r.at))
        }
        return all
    }
    /// Only Macs that reply are compared. A version that was not read is not a difference. An app that some Macs do not have is in `show apps`.
    static func differences(_ macs: [MacSnapshot]) -> [Version] {
        func plain(_ id: String, _ title: String, _ v: (MacSnapshot) -> String) -> Version? { let all = Dictionary(macs.map { ($0.id, Text.safe(v($0), max: 30)) }) { a, _ in a }.filter { !$0.value.isEmpty }; return Set(all.values).count > 1 ? Version(id: id, title: title, macs: all) : nil }
        return [plain("agent-helper", "Mac Agent Helper", \.appVersion), plain("macos", "macOS", \.osVersion)].compactMap { $0 }
            + ToolDifferences.compare(macs).filter { $0.result == .differs }.map { d in Version(id: d.id, title: Text.safe(d.title, max: 30), macs: Dictionary(d.macs.filter { $0.state == .installed }.map { ($0.mac, Text.safe(d.words($0), max: 40)) }) { a, _ in a }) }
    }
}
extension Say {
    static func lastWord(_ life: MacLife?, now: Date) -> String? {
        guard let life else { return nil }
        let time = clock(life.at, now: now)
        switch life.state {
        case .asleep: return "went to sleep at \(time)"
        case .off: return life.because == .restart ? "began a restart at \(time)" : "was shutting down at \(time)"
        case .signedOut: return "its user was logging out at \(time)"
        case .here, .unknown: return nil
        }
    }

    static func fleet(_ f: FleetSnapshot, now: Date = Date(), answer: FleetAnswer? = nil) -> [String] {
        let a = answer ?? FleetAnswer(f, now: now); func title(_ id: String) -> String { a.macs.first { $0.id == id }?.title ?? Text.safe(id, max: 30) }
        var lines: [String] = [], away = 0, partly = 0
        for m in a.macs where m.state == .live {
            let who = (m.agents ?? [:]).sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\(tool($0.key)) \($0.value)" }.joined(separator: ", ")
            lines.append("\(m.title)\(m.id == a.me ? " (this Mac)" : ""): room for another agent: \(words(.init(answer: Room.Answer(rawValue: m.room) ?? .unknown, why: m.why))). \(m.working == 0 ? "No agent working" : "\(n(m.working ?? 0, "agent")) working: \(who)"). \(m.freeBytes.map { Text.bytes($0) + " free" } ?? "Space not known")\(m.spareBytes.flatMap { $0 < 0 ? nil : ", \(Text.bytes($0)) above its minimum" } ?? ""). \(m.connection.map { $0 == "offline" ? "Offline" : "On \($0)" } ?? "Connection not known")\(m.vpn == true ? ", system VPN on" : "").")
        }
        for (m, snapshot) in zip(a.macs, f.macs) where m.state != .live {
            guard let word = lastWord(snapshot.life, now: now) else {
                // It did answer, with one part that is older than the rest. A Mac that did not answer has another reason here.
                if snapshot.isPartlyOld, let why = snapshot.why {
                    partly += 1
                    lines.append("\(m.title)\(m.id == a.me ? " (this Mac)" : ""): \(Text.safe(why, max: 200))" + (m.at.map { " Last known \(age($0, now))." } ?? "")); continue
                }
                lines.append("\(m.title): did not reply. " + (m.at.map { "Last known \(age($0, now))." } ?? "Nothing is known of it."))
                continue
            }
            away += 1
            let lid = snapshot.life?.state == .asleep && snapshot.life?.because == .lid ? ", lid closed" : ""
            let open = snapshot.needs.filter { $0.clearedAt == nil }.count
            let questions = open == 0 ? "" : open == 1 ? " 1 question was waiting for you." : " \(open) questions were waiting for you."
            lines.append("\(m.title): \(word)\(lid). Not heard from since.\(questions)")
        }
        let missing = a.noReply.count - away - partly
        var summary = [n(a.macs.count, "Mac")]
        if a.noReply.count == partly { summary.append("all replied") }
        if away > 0 { summary.append("\(away) away") }
        if missing > 0 { summary.append("\(missing) did not reply") }
        lines.insert("\(clock(now, now: now)). \(summary.joined(separator: ", ")).", at: 0)
        for l in a.links { func rate(_ v: Double?) -> String { v.map { SpeedResult.rate($0, .mac) } ?? "not measured" }; lines.append("\(title(l.from)) to \(title(l.to)): \(l.on ?? "connection not known"), sends \(rate(l.sendBytesS)), receives \(rate(l.receiveBytesS)), tested \(clock(l.at, now: now)).") }
        for x in a.accounts {
            let old: String = x.readAt.map { " " + age($0, now) } ?? "", when: String = x.state == .live ? (x.readAt == nil ? "" : read(x.readAt, now)) : ", last known" + old
            let limit = x.usedPct.map { "\(x.window.map { name($0, max: 40) } ?? "limit") \(pct($0))" + (x.resets.map { ", resets \(clock($0, now: now))" } ?? "") + when } ?? "limits not known"
            lines.append("\(quote(x.name, max: 40)) on \(x.on.map(title).joined(separator: ", ")): \(limit).")
        }
        if a.accounts.isEmpty { lines.append("No signed-in account is known.") }
        if !a.versions.isEmpty { lines.append("Different versions: " + a.versions.prefix(6).map { v in "\(v.title) " + v.macs.sorted { $0.key < $1.key }.map { "\($0.value.hasPrefix(v.title + " ") ? String($0.value.dropFirst(v.title.count + 1)) : $0.value) on \(title($0.key))" }.joined(separator: ", ") }.joined(separator: "; ") + (a.versions.count > 6 ? "; and \(a.versions.count - 6) more" : "") + ". All: MacAgentHelper show apps") }
        return lines
    }
}
extension Router {
    // MARK: runs --all-macs
    /// What the program around a chat wrote down of it. Nothing is said where nobody wrote anything down.
    static func around(_ r: RunFact, _ macs: [String: String]) -> String {
        var s = ""
        if let b = r.startedBy {
            let tool = b.provider.map { Say.tool($0.rawValue) + " chat " } ?? "chat "
            s += b.run.map { ", started by \(tool)\(Say.id($0))" + (b.mac == nil || b.mac == r.mac ? "" : " on \(macs[b.mac!] ?? Say.id(b.mac!))") } ?? ", started by an unknown chat"
        }
        if let n = r.startedOthers { s += ", started \(Say.n(n, "chat"))" }
        if let h = r.halts, h.waits > 0 { s += ", waited for an answer \(Say.n(h.waits, "time"))" + (h.waitSeconds >= 60 ? ", \(Self.worked(h.waitSeconds)) in total" : "") }
        return s
    }
    static let chatFilters = ["account", "provider", "model", "app", "project", "stop", "parent", "started_by", "subagents", "range", "from"]
    static func allMacs(_ a: Args) -> Bool { a["all"]?.bool == true || chatFilters.contains { a[$0] != nil && a[$0] != .null } }
    /// The filters `runs`, `review` and `export` share.
    func chatQuery(_ args: Args, _ who: Who) async throws -> RunQuery {
        var a = args; a["limit"] = .number(min(500, max(1, try args.num("limit") ?? 100)))
        if args["days"] == nil { let p = try period(args); a["from"] = Wire.value(p.from); a["to"] = Wire.value(p.to) }
        return try await runQuery(a).0
    }
    func chats(_ args: Args, _ who: Who) async throws -> Answer {
        let q = try await chatQuery(args, who), wanted = try args.flag("titles") ?? true, titles = wanted && who.mayReadTitles, now = Date()
        var p = try await within(12, ends: true) { [self] in try await source.runs(q, titles: titles) }; p.coverage = await whole(p.coverage); if !titles { p.titles = nil }
        let names = Dictionary(await hub.mergedAccounts().map { ($0.id, Text.safe($0.displayName, max: 60)) }) { a, _ in a }, macs = Dictionary(p.coverage.macs.map { ($0.mac, $0.title) }) { a, _ in a }
        var lines = ["\(p.total.map { n in Say.n(n, "chat") } ?? "Chats")\(p.next == nil && q.after == nil ? "" : ", \(p.runs.count) on this page"), \(Say.clock(q.from, now: now)) to \(Say.clock(q.to, now: now)), newest first."]
        // Before the rows: a long list is cut at the end, and the count above is only right with this.
        let behind = p.coverage.macs.filter { !$0.complete }.map(\.title); if !behind.isEmpty { lines.append("Not complete for \(behind.joined(separator: ", ")).") }
        if wanted, !titles { lines.append(Who.noTitles) }
        if p.runs.isEmpty, q.after == nil, let unknown = await noProject(q.project) { lines.insert(unknown, at: 0) }
        lines += p.runs.prefix(14).map { r in
            let title = p.titles?[r.run].map { " " + Say.quote($0, max: 50) } ?? "", account = r.accountProof == .unknown ? r.accounts == nil ? "account not known" : "account known for only a part" : r.accountProof == .mixed ? "more than one account" : r.account.map { Say.quote(names[$0] ?? "An account no longer listed", max: 40) } ?? "account not known"
            return "\(r.started.map { Say.clock($0, now: now) } ?? "time not known")\(title) on \(r.mac.map { macs[$0] ?? Say.id($0) } ?? "a Mac not known"), \(Plain.name(r.app, max: 30).map { Say.name($0, max: 30) } ?? Say.tool(r.provider.rawValue)), \(account), \(Plain.name(r.models.first?.id ?? r.chosenModel, max: 40).map { Say.name($0, max: 40) } ?? "model not known"): \(r.tokens.map { UsageWords.tokens($0.total) + " tokens" } ?? "tokens not known"), \(r.stop == .unknown ? "end not known" : r.stop == .limit ? "stopped by a limit" : r.stop.rawValue)\(r.parent == nil ? "" : ", sub-agent of \(Say.id(r.parent!))")\(Self.around(r, macs))."
        }
        if p.runs.count > 14 { lines.append("+\(p.runs.count - 14) more on this page. Use --json.") }
        // Only a cursor goes in the next command, never words from a chat.
        let safe = p.next.flatMap { n in n.utf8.count <= 200 && n.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95, 47, 58].contains($0) } ? n : nil }
        for i in p.runs.indices { p.runs[i].project = Plain.word(p.runs[i].project, max: 80) }
        return Answer(req: "", outcome: p.next == nil && behind.isEmpty ? .complete : .partial, text: Say.fit(lines, tokens: 500, more: "Use --json."), raw: Wire.bytes(p), next: safe.map { ["Repeat the same command with --after \($0)"] } ?? [])
    }
}
