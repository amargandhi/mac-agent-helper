import Foundation

// Keep awake: what is kept, what the screens and agents see, and what they can ask for. See "Keep awake" in docs/CONTRACT.md.

/// The choices that stay. Rules and limits outlive a restart of the Mac, sessions do not.
public struct AwakeSettings: Codable, Sendable, Equatable {
    public var display = false, battery: Int? = 20, lowPower = false, notify = false
    public var duration: Double = 3600              // seconds for the one click
    public var shortcuts: [String: String] = [:]    // timer, display, rules
    public var drives: [String] = []                // ids of drives that must not go to sleep while we keep the Mac awake
    public static let shortcutNames = ["timer", "display", "rules"], batteryRange = 5...95
    public var after: Double = 600, answer: Double = 3600, quiet: Double = 14400
    public var commands = true, remote = true, builds = true, strong = true, mainsOnly = false, disks = false
    var screenWork = false                          // see `screen`
    enum CodingKeys: String, CodingKey { case display, battery, lowPower = "low_power", notify, duration, shortcuts, drives, after, answer, quiet, commands, remote, builds, strong, mainsOnly = "mains_only", disks, screenWork = "screen_work" }
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        display = try c.decodeIfPresent(Bool.self, forKey: .display) ?? false; lowPower = try c.decodeIfPresent(Bool.self, forKey: .lowPower) ?? false; notify = try c.decodeIfPresent(Bool.self, forKey: .notify) ?? false
        battery = c.contains(.battery) ? try c.decodeIfPresent(Int.self, forKey: .battery) : 20      // null is a choice: no limit
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 3600; shortcuts = try c.decodeIfPresent([String: String].self, forKey: .shortcuts) ?? [:]; drives = try c.decodeIfPresent([String].self, forKey: .drives) ?? []
        after = try c.decodeIfPresent(Double.self, forKey: .after) ?? 600
        answer = try c.decodeIfPresent(Double.self, forKey: .answer) ?? 3600
        quiet = try c.decodeIfPresent(Double.self, forKey: .quiet) ?? 14400
        commands = try c.decodeIfPresent(Bool.self, forKey: .commands) ?? true
        remote = try c.decodeIfPresent(Bool.self, forKey: .remote) ?? true
        builds = try c.decodeIfPresent(Bool.self, forKey: .builds) ?? true
        strong = try c.decodeIfPresent(Bool.self, forKey: .strong) ?? true
        mainsOnly = try c.decodeIfPresent(Bool.self, forKey: .mainsOnly) ?? false
        disks = try c.decodeIfPresent(Bool.self, forKey: .disks) ?? false
        screenWork = try c.decodeIfPresent(Bool.self, forKey: .screenWork) ?? false
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(display, forKey: .display); try c.encode(battery, forKey: .battery); try c.encode(lowPower, forKey: .lowPower); try c.encode(notify, forKey: .notify); try c.encode(duration, forKey: .duration); try c.encode(shortcuts, forKey: .shortcuts); if !drives.isEmpty { try c.encode(drives, forKey: .drives) }
        if after != 600 { try c.encode(after, forKey: .after) }
        if answer != 3600 { try c.encode(answer, forKey: .answer) }
        if quiet != 14400 { try c.encode(quiet, forKey: .quiet) }
        if commands != true { try c.encode(commands, forKey: .commands) }
        if remote != true { try c.encode(remote, forKey: .remote) }
        if builds != true { try c.encode(builds, forKey: .builds) }
        if strong != true { try c.encode(strong, forKey: .strong) }
        if mainsOnly != false { try c.encode(mainsOnly, forKey: .mainsOnly) }
        if disks != false { try c.encode(disks, forKey: .disks) }
        if screenWork { try c.encode(screenWork, forKey: .screenWork) }
    }
}
public struct AwakeRuleSpec: Codable, Sendable, Equatable, Identifiable {
    public var id: String, name: String, when: [String], display: Bool?   // nil: the setting. `when` is kept as written, so a condition from a newer version is never lost
    public var by: String, who: String, person: Bool, at: Date
    public init(id: String, name: String, when: [String], display: Bool?, by: String, who: String, person: Bool, at: Date) { self.id = id; self.name = name; self.when = when; self.display = display; self.by = by; self.who = who; self.person = person; self.at = at }
}
/// The part of config.json that belongs to Keep awake.
public struct AwakeKept: Codable, Sendable, Equatable {
    public var settings = AwakeSettings(), rules: [AwakeRuleSpec] = [], rulesPaused = false
    public init() {}
}

// MARK: What is going on now
public struct AwakeMatch: Codable, Sendable, Hashable, Identifiable {
    public enum Answer: String, Codable, Sendable { case yes, no, unknown }
    public var id: String, kind: String, title: String, match: Answer, note: String?
    public init(id: String, kind: String, title: String, match: Answer, note: String? = nil) { self.id = id; self.kind = kind; self.title = title; self.match = match; self.note = note }
}
public struct AwakeReason: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable { case active, paused, waiting, limited, off, unconfirmed }
    public var id: String, kind: String, title: String, by: String, proof: String, startedAt: Date?, until: Date?, `while`: AwakeMatch?, display: Bool, state: State, can: [String]
    public var said: Said? = nil
    public var quoted: Bool                         // somebody else wrote the title
    public init(id: String, kind: String, title: String, quoted: Bool = false, by: String, proof: String, startedAt: Date? = nil, until: Date? = nil, while w: AwakeMatch? = nil, display: Bool, state: State, can: [String] = [], said: Said? = nil) { self.said = said; self.id = id; self.kind = kind; self.title = title; self.quoted = quoted; self.by = by; self.proof = proof; self.startedAt = startedAt; self.until = until; self.while = w; self.display = display; self.state = state; self.can = can }
}
public struct AwakeRule: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable { case active, waiting, unknown, paused, limited, off }
    public var id: String, name: String, when: [AwakeMatch], display: Bool?, state: State, by: String, at: Date
    public init(id: String, name: String, when: [AwakeMatch], display: Bool?, state: State, by: String, at: Date) { self.id = id; self.name = name; self.when = when; self.display = display; self.state = state; self.by = by; self.at = at }
}
/// Another app's claim. Only that app can end it.
public struct AwakeOther: Codable, Sendable, Hashable, Identifiable { public var id: String, name: String, pid: Int32, display: Bool
    public init(name: String, pid: Int32, display: Bool) { id = "\(pid)/\(display ? "display" : "mac")"; self.name = name; self.pid = pid; self.display = display } }
/// A limit that stops everything of ours: heat, battery, battery_unknown, mains, low_power.
public struct AwakePause: Codable, Sendable, Hashable { public var why: String, word: String, since: Date, clears: String
    public init(why: String, word: String, since: Date, clears: String) { self.why = why; self.word = word; self.since = since; self.clears = clears } }
public struct AwakeInterruption: Codable, Sendable, Hashable { public var id: String, at: Date, why: String
    public init(id: String, at: Date, why: String) { self.id = id; self.at = at; self.why = why } }
public struct AwakeChange: Codable, Sendable, Hashable, Identifiable { public var id: String, at: Date, by: String, person: Bool, what: String, undone: Bool
    public init(id: String, at: Date, by: String, person: Bool, what: String, undone: Bool) { self.id = id; self.at = at; self.by = by; self.person = person; self.what = what; self.undone = undone } }
public struct AwakeChoice: Codable, Sendable, Hashable, Identifiable { public var id: String, kind: String, title: String, now: AwakeMatch.Answer, note: String?, asks: String?
    public init(id: String, kind: String, title: String, now: AwakeMatch.Answer, note: String? = nil, asks: String? = nil) { self.id = id; self.kind = kind; self.title = title; self.now = now; self.note = note; self.asks = asks }
    /// Stands for a whole list, so that one that is known already need not be sent again. It means something only to the helper that gave it, while that runs.
    public static func mark(_ all: [AwakeChoice]) -> String { var h = Hasher(); h.combine(all); return String(UInt(bitPattern: h.finalize()), radix: 16) } }

/// A drive that must not go to sleep. on: touched a moment ago · waiting: nothing of ours keeps the Mac awake now, or the drive is away · unavailable: it can still sleep, and `note` says why.
public struct AwakeDrive: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable { case on, waiting, unavailable }
    public var id: String, title: String, state: State, note: String?
    public init(id: String, title: String, state: State, note: String? = nil) { self.id = id; self.title = title; self.state = state; self.note = note }
}

public struct AwakeReport: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable { case active, other, idle, off, paused, unknown }
    public var at: Date, state: State, word: String, until: Date?, mac: Bool, display: Bool, mode: AwakeMode, pause: AwakePause?, rulesPaused: Bool
    public var reasons: [AwakeReason], others: [AwakeOther]?, rules: [AwakeRule], settings: AwakeSettings, preset: String?, hasBattery: Bool
    public var note: String?, problem: String?, interruption: AwakeInterruption?, changes: [AwakeChange], choices: [AwakeChoice]?
    public init(at: Date, state: State, word: String, until: Date?, mac: Bool, display: Bool, mode: AwakeMode, pause: AwakePause?, rulesPaused: Bool, reasons: [AwakeReason], others: [AwakeOther]?, rules: [AwakeRule], settings: AwakeSettings, preset: String?, hasBattery: Bool, note: String? = nil, problem: String? = nil, interruption: AwakeInterruption? = nil, changes: [AwakeChange] = [], choices: [AwakeChoice]? = nil, work: [AwakeWork]? = nil, slept: [AwakeSlept]? = nil, lid: AwakeLid? = nil, risks: [String]? = nil) {
        self.at = at; self.state = state; self.word = word; self.until = until; self.mac = mac; self.display = display; self.mode = mode; self.pause = pause; self.rulesPaused = rulesPaused; self.reasons = reasons; self.others = others; self.rules = rules; self.settings = settings; self.preset = preset; self.hasBattery = hasBattery; self.note = note; self.problem = problem; self.interruption = interruption; self.changes = changes; self.choices = choices
        self.work = work; self.slept = slept; self.lid = lid; self.risks = risks
    }
    /// False when the saved requests could not be read: a list without a request does not mean that it ended. nil when they were.
    public var listRead: Bool? = nil
    /// `problem` as a code, for a reader in another language. nil when macOS or another part gave the words.
    public var problemSaid: Said? = nil
    /// The sentences of `note` as codes, without the pause, which has its own. nil when a sentence came from another part.
    public var noteSaid: [Said]? = nil
    /// The mark of the list of choices now. `choices` is left out when the one who asks already `have`s it. nil from an earlier version, and when nobody asked for them.
    public var choicesMark: String? = nil
    /// One for each drive in `settings.drives`. nil when none is chosen.
    public var drives: [AwakeDrive]? = nil
    public var work: [AwakeWork]?, slept: [AwakeSlept]?, lid: AwakeLid?, risks: [String]?, screen: AwakeScreen?
    /// For readers in a sandbox: what is held and until when, without anything somebody wrote or the names of the owner's apps, drives and networks.
    public var redacted: AwakeReport {
        var r = self
        r.work = work?.map(\.bare)
        r.slept = slept?.map { var s = $0; s.work = s.work.map(\.bare); return s }
        func bare(_ m: AwakeMatch) -> AwakeMatch { var m = m; m.id = m.kind; m.title = ""; return m }
        r.reasons = reasons.map { var x = $0; if x.quoted || x.while != nil { x.title = "" }      // without a reason of its own it is called after its condition
            x.while = x.while.map(bare); return x }
        r.rules = rules.map { var x = $0; x.name = ""; x.when = x.when.map(bare); return x }
        if state == .active { let n = reasons.filter { $0.state == .active }.count; r.word = n > 1 ? "\(n) reasons" : "Awake" } else if word.contains("“") { r.word = "Awake" }
        r.others = others.map { $0.map { AwakeOther(name: "", pid: $0.pid, display: $0.display) } }; r.changes = []; r.choices = nil; r.choicesMark = nil; r.settings.shortcuts = [:]; r.settings.drives = []; r.drives = nil; return r
    }
}
extension AwakeSettings: Hashable {}

// MARK: What can be asked
public struct AwakeStart: Sendable, Equatable {
    public enum Display: Sendable, Equatable { case asSet, on, off }
    public var seconds: Double?, until: Date?, indefinite = false, condition: String?, preset = false, reason: String?, display: Display?   // nil: leave as it is when editing
    public init() {}
}
public enum AwakeAct: Sendable {
    case start(AwakeStart), edit(String, AwakeStart), extend(String, seconds: Double), end(String), pause(String), resume(String), mode(AwakeMode)
    case ruleAdd(name: String, when: [String], display: Bool?), ruleEdit(String, name: String?, when: [String]?, display: AwakeStart.Display?), ruleRemove(String)
    case saver, lock
    case set(String, JSONValue), shortcut(String, String?), toggle(String), undo(String?)
}
/// Who is asking, already checked by the server. `manage`: may change what somebody else made, and the settings.
public struct AwakeWho: Sendable { public var key: String, by: String, proof: String, person: Bool, manage: Bool, pid: Int32?      // pid: the agent's own process on this Mac. What it asked for ends with it
    public init(key: String, by: String, proof: String, person: Bool, manage: Bool, pid: Int32? = nil) { self.pid = pid; self.key = key; self.by = by; self.proof = proof; self.person = person; self.manage = manage } }
/// `partial`: saved, but this Mac is not being kept awake by it now.
public struct AwakeDone: Sendable { public var text: String, id: String?, change: String?, partial: Bool, undid: String?     // undid: the change that was put back
    public init(_ text: String, id: String? = nil, change: String? = nil, partial: Bool = false, undid: String? = nil) { self.text = text; self.id = id; self.change = change; self.partial = partial; self.undid = undid } }
/// What other parts of the helper have read. nil: not known.
public struct AwakeFeed: Sendable {
    public struct Job: Sendable, Equatable { public var id: String, title: String; public init(id: String, title: String) { self.id = id; self.title = title } }
    public var complete = true    // a missing chat on an incomplete look says nothing about its work
    public var work: [AwakeWork]
    public var working: Set<String>?, readAt: Date?, drives: [DriveInfo]?, drivesAt: Date?, jobs: [Job], driveNames: [String: String]     // jobs: our own moves, backups and syncs. driveNames: also drives that are away
    public init(working: Set<String>?, readAt: Date?, drives: [DriveInfo]?, drivesAt: Date? = nil, jobs: [Job], driveNames: [String: String] = [:], work: [AwakeWork] = []) { self.work = work; self.drivesAt = drivesAt; self.driveNames = driveNames; self.working = working; self.readAt = readAt; self.drives = drives; self.jobs = jobs }
}
/// PowerKit.PowerEngine. Kept apart from PowerService, so older callers need nothing new.
public protocol AwakeService: Sendable {
    func report() async -> AwakeReport
    func feed(_ f: AwakeFeed) async
    func act(_ a: AwakeAct, by who: AwakeWho) async throws -> AwakeDone
    func choices() async -> [AwakeChoice]
    /// `fresh: false`: the list as it was made last, as long as nothing it is about has said that it changed. For a page that asks every few seconds.
    func choices(fresh: Bool) async -> [AwakeChoice]
    func processes(named q: String) async -> [AwakeChoice]
    func transfers(in folder: URL) async -> [AwakeChoice]
    /// One value each time what we hold may have changed.
    func changes() async -> AsyncStream<Void>
}
/// Also PowerKit.PowerEngine. What the helper needs in every beat, from one look at the Mac instead of two.
public protocol AwakeBeating: Sendable {
    /// `ended`: the holds that ended since the last tick, each told once.
    func beat(agentsBusy: Bool) async -> (ended: [Hold], status: AwakeStatus)
}
public extension AwakeService { func choices(fresh: Bool) async -> [AwakeChoice] { await choices() } }
