import Foundation

// What the owner chose about copies of agent history. The choices are set-up fields (SetupFields, group "history"); this is
// how they are read. See "Agent history" in docs/CONTRACT.md.

public enum HistoryKind: String, Codable, Sendable, CaseIterable, Comparable {
    case chats, subagents, archived, t3, fileHistory = "file-history", pictures, plans, memories, settings, skills
    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    public var title: String { switch self {
        case .chats: "Chats"; case .subagents: "Sub-agent chats"; case .archived: "Archived chats"; case .t3: "T3 Code chats"; case .fileHistory: "File history"; case .pictures: "Pictures"
        case .plans: "Plans"; case .memories: "Memories"; case .settings: "Settings"; case .skills: "Skills" } }
    public var isChat: Bool { [.chats, .subagents, .archived, .t3].contains(self) }
    /// `t3`: what was said in T3 Code with that provider, from T3 Code's own database.
    /// What each tool is known to keep. The rest is "Not available for this provider".
    public static func kept(by p: Provider) -> Set<HistoryKind> { switch p {
        case .claude: Set(allCases).subtracting([.archived])
        case .codex: Set(allCases).subtracting([.fileHistory])
        case .antigravity: Set(allCases).subtracting([.archived, .fileHistory])
        // Newer providers: their chats, and what T3 Code ran with them. Nothing else is known to be kept by them yet.
        case .grok, .gemini, .opencode, .copilot, .muse: [.chats, .t3] } }
    /// The short names an agent may use in `MacAgentHelper history set`.
    public static func named(_ s: String) -> HistoryKind? { HistoryKind(rawValue: s) ?? ["children": .subagents, "files": .fileHistory, "archive": .archived, "t3code": .t3][s] }
}

public struct HistoryPlan: Sendable, Equatable {
    /// Where chats are saved first. With `keepsHere` that is this Mac's own folder, and `backup` is the drive that gets the same from there. Without it, it is the drive itself.
    public var on = false, place: String?, keepsHere = false, backup: String?
    /// The name of this Mac's own folder for saved chats among the places. It is never on the list of drives.
    public static let here = "this-mac"
    /// The drive among the two, or nil when chats are kept on this Mac alone.
    public var drive: String? { backup ?? (keepsHere ? nil : place) }
    public var keep: [Provider: Set<HistoryKind>] = [:]
    /// The same for tools that are none of the providers. Choosing only some providers leaves them out.
    public var others = Set(HistoryPlan.firstKinds)
    public var hours: Int? = 6, from = 0            // from: minutes after midnight, local
    public var afterChat = false, power = false, quiet = false, wifi: String?
    public var days: Int?, maxBytes: Int64?, stages = true
    /// Whether anyone has said yes or no yet. Until then the older backup carries on as it was.
    public var chosen = false
    /// How much is saved. `narrows`: what to keep, or whose, was chosen after the level or with it, so it holds for the readable folders too.
    public var level = HistoryLevel.core, narrows = false
    /// The chats of Cowork. Off: none are looked for, whatever else is kept.
    public var cowork = true

    /// Every chat, and what a provider deletes by itself: Claude Code clears its chats, file history, pictures and plans after 30 days.
    public static let firstKinds: [HistoryKind] = [.chats, .subagents, .archived, .t3, .fileHistory, .pictures, .plans]
    /// The first list was shorter once, and a drive that was away was waited for. A Mac that saved chats then keeps to that until somebody chooses, and is asked (`HistoryOffer`).
    /// `first`: what `SetupStore.prepare` noted down under this key, once.
    static let firstKey = "history.first", older: [String: JSONValue] = ["history.data": .array(["chats", "subagents"]), "history.away": "wait"]
    /// A Mac that saved chats before there were levels stays at `light` until somebody chooses. Noted down once, under this key.
    static let levelKey = "history.first_level"
    static func levelled(_ v: [String: JSONValue], first: String?) -> [String: JSONValue] { first == "light" && v["history.level"] == nil ? v.merging(["history.level": "light"]) { mine, _ in mine } : v }
    /// Fields that say what is kept, and whose.
    public static let narrowing = ["history.data", "history.data_claude", "history.data_codex", "history.data_antigravity", "history.providers"]
    public mutating func narrow(_ marks: [String: SetupStore.Mark]) { let level = marks["history.level"]?.at ?? .distantPast; narrows = Self.narrowing.contains { (marks[$0]?.at).map { $0 >= level } == true } }
    static func filled(_ v: [String: JSONValue], first: String?) -> [String: JSONValue] { first == "older" ? v.merging(older) { mine, _ in mine } : v }
    /// What Claude Code clears by itself (cleanupPeriodDays, 30 days unless changed). What was not touched for this long is copied before anything else.
    public static let cleared: Set<HistoryKind> = [.chats, .subagents, .fileHistory, .pictures, .plans], soon: TimeInterval = 14 * 86_400
    public init() { for p in Provider.allCases { keep[p] = Set(Self.firstKinds).intersection(HistoryKind.kept(by: p)) } }
    /// From the table `setup_choice`. A value this version does not know is left out, so it copies less, never more.
    public init(_ v: [String: JSONValue]) {
        func list(_ v: JSONValue?) -> [String]? { switch v { case .array(let a)?: a.compactMap(\.string); case .string("none")?: []; default: nil } }
        func kinds(_ v: JSONValue?) -> Set<HistoryKind>? { list(v).map { Set($0.compactMap(HistoryKind.named)) } }
        let isBackup = v["history.on"]?.bool ?? false, drive = v["history.place"]?.string; keepsHere = v["history.keep"]?.bool ?? false
        on = isBackup || keepsHere; chosen = v["history.on"] != nil || v["history.keep"] != nil; place = keepsHere ? Self.here : drive; backup = keepsHere && isBackup ? drive : nil
        let all = kinds(v["history.data"]) ?? Set(Self.firstKinds), who = list(v["history.providers"]).map(Set.init)
        for p in Provider.allCases { keep[p] = who?.contains(p.rawValue) == false ? [] : (kinds(v["history.data_" + p.rawValue]) ?? all).intersection(HistoryKind.kept(by: p)) }
        others = who.map { !$0.isSuperset(of: Provider.allCases.map(\.rawValue)) } == true ? [] : all
        if let h = v["history.every_h"]?.double { hours = h < 1 ? nil : Int(h) }              // 0: only when asked
        from = v["history.from"]?.string.flatMap(Self.minutes) ?? 0
        afterChat = v["history.after_chat"]?.bool ?? false
        let when = list(v["history.when"]) ?? []; power = when.contains("power"); quiet = when.contains("quiet")
        wifi = v["history.wifi"]?.string; days = v["history.keep_days"]?.double.map { Int($0) }; maxBytes = v["history.max_gb"]?.double.map { Int64($0 * 1e9) }
        level = v["history.level"].map { $0.string.flatMap(HistoryLevel.init) ?? .light } ?? .core          // a word this version does not know saves the least
        cowork = SavedPart.cowork.isOn(v)
        stages = v["history.away"]?.string != "wait"             // waiting for a drive could last longer than Claude Code keeps a chat
    }
    /// Nothing starts by itself. What was asked for and could not be done still follows.
    public var onlyWhenAsked: Bool { hours == nil && !afterChat }
    public func keeps(_ p: Provider, _ k: HistoryKind) -> Bool { keep[p]?.contains(k) == true }
    /// Whether the readable folders would get the same from both.
    public func savesSame(as p: HistoryPlan) -> Bool { on == p.on && place == p.place && level == p.level && cowork == p.cowork && narrows == p.narrows && (!narrows || keep == p.keep && others == p.others) }
    public static func minutes(_ s: String) -> Int? {
        let p = s.split(separator: ":", omittingEmptySubsequences: false); guard p.count == 2, p.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isASCII) }), p[1].count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }
    public static func clock(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }

    // MARK: Times
    /// The set times: from `from` on each local day, every `hours`. Longer than a day is counted from one fixed day.
    public func slot(before now: Date, _ cal: Calendar = .current) -> Date? { hours == nil ? nil : around(now, cal).last { $0 <= now } }
    public func slot(after now: Date, _ cal: Calendar = .current) -> Date? { hours == nil ? nil : around(now, cal).first { $0 > now } }
    private func around(_ now: Date, _ cal: Calendar) -> [Date] {
        guard let hours, hours > 0 else { return [] }
        func at(_ day: Date) -> Date { cal.date(bySettingHour: from / 60, minute: from % 60, second: 0, of: day) ?? day }
        let today = cal.startOfDay(for: now)
        if hours <= 24 { return [-1, 0, 1].compactMap { cal.date(byAdding: .day, value: $0, to: today) }.flatMap { d in stride(from: 0, to: 24, by: hours).map { at(d).addingTimeInterval(Double($0) * 3600) } }.sorted() }
        let first = at(cal.startOfDay(for: Date(timeIntervalSince1970: 1_767_225_600))), step = Double(hours) * 3600, n = ((now.timeIntervalSince(first)) / step).rounded(.down)   // 1 January 2026
        return (-1...2).map { first.addingTimeInterval((n + Double($0)) * step) }
    }
}

/// The longer list, for a Mac that saves with the shorter one because nobody chose. One question, and nothing changes until it is answered.
public struct HistoryOffer: Codable, Sendable, Equatable {
    public var text: String, data: [HistoryKind]
    /// `chosen`: somebody chose the list. Then it is not asked.
    public init?(_ v: [String: JSONValue], chosen: Bool) {
        var wide = v; wide["history.data"] = .array(HistoryPlan.firstKinds.map { .string($0.rawValue) }); let now = HistoryPlan(v), then = HistoryPlan(wide)
        guard now.on, !chosen, v["history.data"] != nil, then.keeps(.claude, .plans), !now.keeps(.claude, .plans) else { return nil }
        text = "Claude also deletes plans and file history. Save them too? Pictures, archived chats and T3 Code chats are then saved as well."; data = HistoryPlan.firstKinds
    }
}

/// What must be known before a copy starts by itself. Nil means it could not be read, and then it waits.
public struct HistoryMoment: Sendable {
    public enum Wifi: Sendable, Equatable { case unknown, none, name(String) }
    public var now: Date, onPower: Bool?, wifi: Wifi, quiet: Bool?
    public var lastStarted: Date?, lastTry: Date?, failed: Bool     // lastStarted: the last one that ran at all
    public var chatEnded: Date?, driveBack: Bool      // driveBack: copies wait for a drive that is here
    public init(now: Date = Date(), onPower: Bool? = nil, wifi: Wifi = .unknown, quiet: Bool? = nil, lastStarted: Date? = nil, lastTry: Date? = nil, failed: Bool = false, chatEnded: Date? = nil, driveBack: Bool = false) {
        self.now = now; self.onPower = onPower; self.wifi = wifi; self.quiet = quiet; self.lastStarted = lastStarted; self.lastTry = lastTry; self.failed = failed; self.chatEnded = chatEnded; self.driveBack = driveBack
    }
}
public struct HistoryWait: Codable, Sendable, Equatable { public var what: String, text: String; public init(_ what: String, _ text: String) { self.what = what; self.text = text } }
public enum HistoryStep: Sendable, Equatable { case nothing, wait(HistoryWait), run(String) }

extension HistoryPlan {
    /// One answer, however long the Mac slept: due once, or not.
    public func step(_ m: HistoryMoment, _ cal: Calendar = .current) -> HistoryStep {
        guard on, place != nil else { return .nothing }
        let last = m.lastStarted ?? .distantPast; var why: String?
        if let s = slot(before: m.now, cal), last < s { why = "schedule" }
        if afterChat, let e = m.chatEnded, e > last, m.now.timeIntervalSince(e) >= 15 { why = why ?? "chat" }
        if m.driveBack { why = why ?? "drive" }
        if m.failed, m.now.timeIntervalSince(last) >= 1800 { why = why ?? "retry" }
        guard let why else { return .nothing }
        if let w = waits(m) { return .wait(w) }
        if let t = m.lastTry, m.now.timeIntervalSince(t) < (why == "chat" || why == "schedule" && !m.failed ? 60 : 300) { return .nothing }
        return .run(why)
    }
    /// The first thing in the way. Every way of starting by itself respects these.
    public func waits(_ m: HistoryMoment) -> HistoryWait? {
        if power { if m.onPower == nil { return HistoryWait("power_unknown", "Power source unknown. Check again later.") }; if m.onPower == false { return HistoryWait("power", "Waiting for mains power.") } }
        if let wifi { switch m.wifi {
            case .unknown: return HistoryWait("wifi_unknown", "Wi-Fi name unavailable. Check Location Services.")
            case .name(wifi): break
            default: return HistoryWait("wifi", "Waiting for “\(Text.safe(wifi, max: 40))”.") } }
        if quiet, m.quiet != true { return HistoryWait("quiet", m.quiet == nil ? "How busy this Mac is, is not known yet." : "Waiting until this Mac is quiet.") }
        return nil
    }
}
