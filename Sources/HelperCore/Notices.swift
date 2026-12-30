import Foundation

// What the owner can be told about besides an agent's request. Everything is decided here from facts the helper already has: which notice is due,
// its kind, the thresholds, once only, what goes together, and which Mac tells. A notice is a code with values. A user interface turns it into words,
// hands it to macOS and has nothing else to decide. No name but the tool's and the project's is in one, and nothing anybody wrote.

public enum NoticeKind: String, Codable, Sendable, CaseIterable {
    case need, finished, expiring, limits, drive, mac, provider, awake
    /// Those with a switch of their own under `notify.`. The one of Keep awake is `awake.notify`, and it works without the others.
    public static let choices: [NoticeKind] = [.need, .finished, .expiring, .limits, .drive, .mac, .provider]
    /// On until the owner chooses. Notifications as a whole are off until then.
    public var isUsual: Bool { [.need, .finished, .expiring].contains(self) }
    /// Every Mac sees the same one, so one of them is picked to tell. The others are told by the Mac they happened on, or the one it sends to.
    public var isShared: Bool { [.expiring, .limits, .mac].contains(self) }
    public var field: String { self == .awake ? "awake.notify" : "notify." + rawValue }
}

/// One thing to tell. `kind` and `code` stay words, so that one from a newer version is passed over and nothing else is lost.
public struct Notice: Codable, Sendable, Hashable, Identifiable {
    public var id: String               // the same on every Mac for the same thing
    public var kind: String
    /// finished: finished, limit, error, stopped (how is not known) · expiring: unused · limits: used_up, reset · drive: missing, low · mac: away · provider: incident · awake: what interrupted it
    public var code: String
    public var at: Date, until: Date    // later than `until` it is no news any more
    public var tool: String? = nil, project: String? = nil, minutes: Int? = nil
    public var provider: String? = nil, window: String? = nil, seconds: Double? = nil      // the limit, and how long its period is
    public var left: Double? = nil, resetsAt: Date? = nil
    public var also: [String]? = nil    // the same thing by the names other Macs have for the account
    public init(_ kind: NoticeKind, _ code: String, id: String, at: Date, until: Date) { self.id = id; self.kind = kind.rawValue; self.code = code; self.at = at; self.until = until }
    public var known: NoticeKind? { NoticeKind(rawValue: kind) }

    /// The hour of a reset is told a little differently each time, so within an hour it is the same one.
    static func isSame(_ a: String, _ b: String) -> Bool {
        if a == b { return true }; guard let i = a.lastIndex(of: "@"), let j = b.lastIndex(of: "@"), a[..<i] == b[..<j], NoticeKind(rawValue: String(a.prefix { $0 != "/" }))?.isShared == true,
                                         let x = Double(a[a.index(after: i)...]), let y = Double(b[b.index(after: j)...]) else { return false }
        return abs(x - y) <= 3600
    }
    func isTold(in keys: [String]) -> Bool { let mine = [id] + (also ?? []); return keys.contains { k in mine.contains { Self.isSame($0, k) } } }
}
/// What goes into one notification.
public struct NoticeGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: String, notices: [Notice], sound: Bool
    public init(id: String, notices: [Notice], sound: Bool) { self.id = id; self.notices = notices; self.sound = sound }
}
/// The owner's choices on the Mac that tells.
public struct NoticeChoice: Sendable, Equatable {
    public var kinds: Set<NoticeKind>, long: Int, awake: Bool
    public static let long = 20, longOffered = [5, 10, 20, 30, 60, 120]
    public init(kinds: Set<NoticeKind> = Set(NoticeKind.choices.filter(\.isUsual)), long: Int = NoticeChoice.long, awake: Bool = false) { self.kinds = kinds; self.long = long; self.awake = awake }
}
extension Config {
    public var noticeChoice: NoticeChoice { .init(kinds: Set(NoticeKind.choices.filter { notifyKinds?[$0.rawValue] ?? $0.isUsual }), long: notifyLong ?? NoticeChoice.long, awake: awake?.settings.notify ?? false) }
}

/// Watches the readings the helper takes anyway. It has no clock, no file and no network of its own.
public struct NoticeWatch: Sendable {
    /// What has to outlast a restart. Written only when it changes.
    public struct Book: Codable, Sendable, Equatable {
        struct Job: Codable, Sendable, Equatable { var tool: String, project: String?, from: Date }
        struct Told: Codable, Sendable, Equatable { var id: String, at: Date }
        var jobs: [String: Job] = [:]
        var usedUp: [String: Date] = [:]        // limits that were used up when last read, and when they reset. A limit that was read and had room is there with `never`
        var drive: String?                      // the drive for saved chats, once it has been seen here
        var missing: Date?, low: Date?
        public internal(set) var list: [Notice] = []
        var told: [Told] = [], lastTold: Date?
        public init() {}
        /// Something of a job, a limit or a drive is being followed.
        public var isBusy: Bool { !jobs.isEmpty || !usedUp.isEmpty || drive != nil || missing != nil || low != nil || !list.isEmpty }
    }
    public struct Ended: Sendable, Equatable { public var id: String, tool: String, project: String?, from: Date, to: Date; public var minutes: Int { Int(to.timeIntervalSince(from) / 60) } }
    public static let gather: TimeInterval = 10, pause: TimeInterval = 120, fresh: TimeInterval = 600
    static let shortest = 1, least = 5        // minutes: a job that failed, and one that ended well. The Mac that tells has its own threshold on top
    static let never = Date(timeIntervalSince1970: 0), day: TimeInterval = 86400, lastCall: TimeInterval = 900, awayAfter: TimeInterval = 90, missingAfter: TimeInterval = 60

    public var book = Book()
    private var offers: [Notice] = []           // allowance that will go unused, worked out again from each reading
    private var pauses: [Notice] = []           // Keep awake, while it is interrupted
    private var beats: [String: (at: Date, quiet: Int)] = [:], agentsAt: Date?, macsAt: Date?, workedOn: [String: Date] = [:], goneSince: [String: Date] = [:]
    private var since: [String: Date] = [:]     // when each due one was first due here
    public init(_ b: Book = Book()) { book = b }

    // MARK: Agents
    /// Work goes on while a chat waits for an answer. It has ended when two looks that saw everything found the agent idle or gone.
    public mutating func look(agents: [AgentRun], complete: Bool, at now: Date) -> [Ended] {
        defer { agentsAt = now }; let first = agentsAt == nil
        if let t = agentsAt, now.timeIntervalSince(t) > 300 { for k in book.jobs.keys { book.jobs[k]!.from += now.timeIntervalSince(t) } }       // the Mac slept, and nobody worked
        var open: Set<String> = []
        for r in agents where r.busy {
            open.insert(r.id); guard r.needsTheMac else { beats[r.id]?.quiet = 0; continue }
            if book.jobs[r.id] == nil { book.jobs[r.id] = .init(tool: r.tool, project: r.project, from: now) }; beats[r.id] = (now, 0)
        }
        guard complete else { return [] }
        var out: [Ended] = []
        for (id, j) in book.jobs where !open.contains(id) {
            guard !first || agents.contains(where: { $0.id == id }) else { book.jobs[id] = nil; continue }        // it ended while the helper was away, and nobody knows when
            var b = beats[id] ?? (now, 0); b.quiet += 1; beats[id] = b
            if b.quiet >= 2 { out.append(.init(id: id, tool: j.tool, project: j.project, from: j.from, to: max(j.from, b.at))); book.jobs[id] = nil; beats[id] = nil }
        }
        return out.sorted { $0.id < $1.id }
    }
    /// `stop` from the chat's own record. The person stopped it: they know.
    public mutating func add(_ e: Ended, stop: RunStop, source: String, at now: Date) {
        guard stop != .interrupted, e.minutes >= (stop == .error ? Self.shortest : Self.least) else { return }
        var n = Notice(.finished, [.finished: "finished", .limit: "limit", .error: "error"][stop] ?? "stopped", id: "\(source)/finished/\(e.id)@\(Int(e.from.timeIntervalSince1970))", at: now, until: now + Self.fresh)
        n.tool = Text.safe(e.tool, max: 30); n.project = e.project.map { Text.safe($0, max: 40) }; n.minutes = e.minutes; add(n)
    }
    /// How a run of this tool and project ended, when its record leaves no doubt. nil: not written yet, or there are two that differ.
    public static func stop(of e: Ended, in runs: [RunFact], at now: Date) -> RunStop? {
        let near = runs.filter { r in r.parent == nil && r.stop != .unknown && r.stop != .open && (e.project == nil || r.project == e.project) && r.stopAt.map { $0 >= e.to - 180 && $0 <= now } == true }
        let all = Set(near.map(\.stop)); return all.count == 1 ? all.first : nil
    }

    // MARK: Limits
    /// Only limits that all work counts for, and only what the maker said just now. The first look tells nothing.
    public mutating func look(accounts: [AccountUsage], at now: Date) {
        offers = []
        for a in accounts where a.limits.state == .live { for w in a.limits.value ?? [] {
            guard w.isShared, w.isCurrent(at: now), let used = w.usedPercent else { continue }
            let ids = [a.id] + Set((a.idsOn ?? [:]).values.joined()).subtracting([a.id]).sorted()
            func notice(_ k: NoticeKind, _ code: String, _ reset: Date, until: Date) -> Notice {
                let all = ids.map { "\(k.rawValue)/\(code)/\($0)/\(w.id)@\(Int(reset.timeIntervalSince1970))" }
                var n = Notice(k, code, id: all[0], at: now, until: until); n.also = all.count > 1 ? Array(all.dropFirst()) : nil
                n.provider = a.provider.rawValue; n.window = w.id; n.seconds = w.durationSeconds; n.left = max(0, 100 - used); n.resetsAt = w.resetsAt; return n
            }
            let k = a.id + "/" + w.id, was = book.usedUp[k], isOut = used >= 99.5
            if isOut { if was == nil || was == Self.never || abs((was ?? now).timeIntervalSince(w.resetsAt ?? was ?? now)) > 3600 { book.usedUp[k] = w.resetsAt ?? now }; if was == Self.never { add(notice(.limits, "used_up", w.resetsAt ?? now, until: min(now + Self.fresh, w.resetsAt ?? .distantFuture))) } }
            else { if was != Self.never { book.usedUp[k] = Self.never }; if let was, was != Self.never, used <= 50 { add(notice(.limits, "reset", was, until: now + Self.fresh)) } }
            // A day or longer, with its last day begun. Shorter ones come back too soon to be worth a word.
            if let d = w.durationSeconds, d >= Self.day, let r = w.resetsAt, case let rest = r.timeIntervalSince(now), rest > Self.lastCall, rest <= Self.day, rest < d, 100 - used >= 20, 100 - used - used / (d - rest) * rest >= 10 {
                offers.append(notice(.expiring, "unused", r, until: r - Self.lastCall))
            }
        } }
    }

    // MARK: Drives, Macs, providers, Keep awake
    /// The drive chosen for saved chats. nil: none is chosen, or it is a disk of this Mac.
    public mutating func look(chatDrive id: String?, in all: [DriveInfo], source: String, at now: Date) {
        if id != book.drive { book.missing = nil; book.low = nil; drop(kind: "drive"); if id == nil { book.drive = nil } }
        guard let id else { return }
        func tell(_ code: String, _ at: Date) { add(Notice(.drive, code, id: "\(source)/drive/\(code)@\(Int(at.timeIntervalSince1970))", at: now, until: now + Self.fresh)) }
        guard let d = all.first(where: { $0.id == id }), d.mountPath != nil else {
            // One that was never here is a choice being made, not a loss.
            guard book.drive == id else { return }; let was = book.missing ?? now; if book.missing == nil { book.missing = now }
            if now.timeIntervalSince(was) >= Self.missingAfter, now.timeIntervalSince(was) < Self.fresh { tell("missing", was) }; return
        }
        if book.drive != id { book.drive = id }; if book.missing != nil { book.missing = nil; drop(kind: "drive", "missing") }
        guard let spare = d.knownSpare else { return }
        if spare < 0 { if book.low == nil { book.low = now; tell("low", now) } } else if book.low != nil, spare > 2_000_000_000 { book.low = nil; drop(kind: "drive", "low") }
    }
    /// The other Macs as they were just asked. `isOnline` false: it is this Mac that has no network.
    public mutating func look(macs: [MacSnapshot], isOnline: Bool, at now: Date) {
        defer { macsAt = now }
        guard isOnline, macsAt.map({ now.timeIntervalSince($0) <= 300 }) ?? true else { workedOn = [:]; goneSince = [:]; return }
        for m in macs { guard let s = m.desk?.source, !s.isEmpty else { continue }
            if m.state == .live { goneSince[s] = nil; workedOn[s] = m.agents.contains(where: \.needsTheMac) ? now : nil; drop("mac/away/" + s + "@") }
            else if let last = workedOn[s] {
                let gone = goneSince[s] ?? now; goneSince[s] = gone
                if now.timeIntervalSince(gone) >= Self.awayAfter { workedOn[s] = nil; goneSince[s] = nil; add(Notice(.mac, "away", id: "mac/away/\(s)@\(Int(last.timeIntervalSince1970))", at: now, until: now + Self.fresh)) }
            }
        }
    }
    /// Found by a look the owner asked for. The same incident is told once, whatever its page calls it today.
    public mutating func look(provider: String, incident: String?, source: String, at now: Date) {
        let start = "\(source)/provider/\(provider)/"; guard let incident else { return drop(start) }
        var n = Notice(.provider, "incident", id: start + incident, at: now, until: now + Self.fresh); n.provider = provider; add(n)
    }
    public mutating func look(interruption i: AwakeInterruption?, source: String) {
        pauses = i.map { [Notice(.awake, $0.why, id: "\(source)/awake/\($0.id)", at: $0.at, until: .distantFuture)] } ?? []
    }

    // MARK: Telling
    private mutating func add(_ n: Notice) { guard !n.isTold(in: book.told.map(\.id)), !book.list.contains(where: { n.isTold(in: [$0.id]) }) else { return }; book.list.append(n) }
    private mutating func drop(_ start: String) { if book.list.contains(where: { $0.id.hasPrefix(start) }) { book.list.removeAll { $0.id.hasPrefix(start) } } }
    private mutating func drop(kind: String, _ code: String? = nil) { if book.list.contains(where: { $0.kind == kind && (code == nil || $0.code == code) }) { book.list.removeAll { $0.kind == kind && (code == nil || $0.code == code) } } }
    private mutating func tidy(at now: Date) {
        if book.list.contains(where: { $0.until <= now }) { book.list.removeAll { $0.until <= now } }
        let old = now - 45 * Self.day; if book.told.contains(where: { $0.at < old }) || book.told.count > 300 { book.told = Array(book.told.filter { $0.at >= old }.suffix(300)) }
    }
    /// What goes to the other Macs with this Mac's list: what happened here, and what this Mac has told.
    public func news(at now: Date) -> [Notice]? { let l = book.list.filter { $0.known?.isShared == false && $0.until > now }; return l.isEmpty ? nil : l }
    public var told: [String]? { let l = book.told.suffix(60).map(\.id); return l.isEmpty ? nil : l }

    /// What this Mac should tell now. `others`: the Macs that answer.
    public mutating func due(me: NeedDesk, others: [NeedDesk], choice: NoticeChoice, at now: Date) -> [Notice] {
        tidy(at: now); var out = choice.awake ? pauses : []
        if me.receives {
            let all = ([me] + others).filter(\.receives), live = all.filter { $0.state == .live }, teller = live.isEmpty ? [me] : live       // one whose list is old may be gone, so it is not waited for
            func isMine(_ k: NoticeKind) -> Bool { teller.filter { $0.source == me.source || $0.kinds?.contains(k.rawValue) == true }.map(\.source).min() == me.source }
            var seen: Set<String> = []
            out += (book.list.filter { $0.known?.isShared == false } + others.filter { $0.sendsTo == me.source }.flatMap { $0.news ?? [] }.filter { $0.known?.isShared == false && $0.known != .awake } + (book.list + offers).filter { $0.known?.isShared == true && isMine($0.known!) })
                .filter { n in n.known.map(choice.kinds.contains) == true && n.until > now && (n.kind != "finished" || n.code == "error" || (n.minutes ?? 0) >= choice.long) && seen.insert(n.id).inserted }
        }
        let told = book.told.map(\.id) + others.flatMap { $0.told ?? [] }; out = out.filter { !$0.isTold(in: told) }
        let ids = Set(out.map(\.id)); since = since.filter { ids.contains($0.key) }; for i in ids where since[i] == nil { since[i] = now }
        return out
    }
    /// When these can go out: ten seconds after the first, so that several become one, and two minutes after the last ones. A pause of Keep awake does not wait.
    public func ready(_ due: [Notice], at now: Date) -> Date? {
        if due.contains(where: { $0.known == .awake }) { return now }; guard let first = due.compactMap({ since[$0.id] }).min() else { return nil }
        return max(first + Self.gather, book.lastTold.map { $0 <= now ? $0 + Self.pause : now } ?? .distantPast)
    }
    /// Takes them: written down as told before anybody shows them, so that a crash can only lose one and never tell it twice.
    /// `early`: a notification goes out anyway, and these go with it.
    public mutating func take(_ due: [Notice], early: Bool, sound: Bool, at now: Date) -> [NoticeGroup] {
        let pause = due.filter { $0.known == .awake }, rest = due.filter { $0.known != .awake }
        let isReady = early || ready(rest, at: now).map { $0 <= now } ?? false, all = pause + (isReady ? rest : []); guard !all.isEmpty else { return [] }
        note(all, at: now); if isReady, !rest.isEmpty { book.lastTold = now }
        return pause.map { .init(id: "awake", notices: [$0], sound: sound) } + (isReady && !rest.isEmpty ? [.init(id: "news-\(Int(now.timeIntervalSince1970))", notices: rest, sound: sound)] : [])
    }
    /// The owner is looking at the app, so these are no news.
    public mutating func seen(_ due: [Notice], at now: Date) { note(due.filter { $0.known != .awake }, at: now) }
    private mutating func note(_ all: [Notice], at now: Date) { let ids = Set(all.map(\.id)); book.told += all.map { .init(id: $0.id, at: now) }; book.list.removeAll { ids.contains($0.id) } }
    /// Nobody wants to be told: nothing is kept but what was told.
    public mutating func rest() { let t = book.told, l = book.lastTold; self = NoticeWatch(); book.told = t; book.lastTold = l }
}
