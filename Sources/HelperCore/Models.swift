import Foundation

// SHARED CONTRACT. Owned by the integrator. Builders do not edit HelperCore.

/// One reading: a value plus where and when it came from.
public struct Reading<Value: Codable & Sendable>: Codable, Sendable {
    public var value: Value?
    public var state: Freshness
    public var at: Date?
    public var source: String
    public var why: String?
    public init(_ value: Value?, state: Freshness, at: Date? = Date(), source: String, why: String? = nil) {
        self.value = value; self.state = state; self.at = at; self.source = source; self.why = why
    }
    public static func unknown(_ why: String, source: String) -> Self { .init(nil, state: .unknown, at: nil, source: source, why: why) }
    public var age: TimeInterval? { at.map { max(0, Date().timeIntervalSince($0)) } }

    /// `at` goes out in whole seconds, which is all that older versions read. `atSeconds` has the rest, so the newer of two readings from one second still wins.
    enum CodingKeys: String, CodingKey { case value, state, at, atSeconds, source, why }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); value = try c.decodeIfPresent(Value.self, forKey: .value); state = try c.decode(Freshness.self, forKey: .state)
        at = try c.decodeIfPresent(Date.self, forKey: .at); source = try c.decode(String.self, forKey: .source); why = try c.decodeIfPresent(String.self, forKey: .why)
        if let t = at, let s = try? c.decodeIfPresent(Double.self, forKey: .atSeconds), s.isFinite, (0..<1).contains(s - t.timeIntervalSince1970) { at = Date(timeIntervalSince1970: s) }
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self); try c.encodeIfPresent(value, forKey: .value); try c.encode(state, forKey: .state)
        try c.encodeIfPresent(at, forKey: .at); try c.encode(source, forKey: .source); try c.encodeIfPresent(why, forKey: .why)
        if let s = at?.timeIntervalSince1970, s.isFinite, s != s.rounded(.down) { try c.encode(s, forKey: .atSeconds) }
    }
}

// MARK: Usage
extension Reading: Equatable where Value: Equatable {}
/// Every provider is first-class: an account where it can name one, token history from its chats, limits and graphs.
/// The first three came first. The others are newer than 1.0.1, so a Mac on 1.0.1 or older never gets them (`isKnownTo`).
/// Every provider id, for messages that list them, so the list never falls behind: "claude, codex, … or muse" and "claude|codex|…|muse".
extension Provider {
    public static let idList: String = { let a = allCases.map(\.rawValue); return a.dropLast().joined(separator: ", ") + " or " + a.last! }()
    public static let idChoices: String = allCases.map(\.rawValue).joined(separator: "|")
}

public enum Provider: String, Codable, Sendable, CaseIterable { case claude, codex, antigravity, grok, gemini, opencode, copilot, muse
    public var title: String { switch self { case .claude: "Claude"; case .codex: "Codex"; case .antigravity: "Antigravity"; case .grok: "Grok Build"; case .gemini: "Gemini CLI"; case .opencode: "OpenCode"; case .copilot: "GitHub Copilot"; case .muse: "Muse Code" } }
    /// One this version does not know comes from a newer Mac. It costs only the row it is in (`NewerWord`, `Wire.decoder()`).
    public init(from d: Decoder) throws {
        let word = try d.singleValueContainer().decode(String.self)
        guard let p = Self(rawValue: word) else { throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "Provider \(word) is newer than this version.", underlyingError: NewerWord(word))) }
        self = p
    }
    /// The providers a helper of 1.0.1 or older can decode. Anything it cannot decode would make it drop a whole answer.
    public static let first: Set<Provider> = [.claude, .codex, .antigravity]
    /// A helper of `version` (as it reports it, "1.0.1") can read this provider. An unknown version is taken as old.
    public func isKnownTo(version: String?) -> Bool { Self.first.contains(self) || Self.newerThanFirst(version) }
    public static func newerThanFirst(_ version: String?) -> Bool {
        guard let v = version?.split(separator: ".").map({ Int($0) ?? 0 }), !v.isEmpty else { return false }
        let p = v + [0, 0, 0]; return (p[0], p[1], p[2]) > (1, 0, 1)
    } }
public struct LimitWindow: Codable, Sendable, Identifiable, Hashable {
    public var id: String                 // "5h", "week", "week-opus", or the provider's own meter name
    public var title: String              // "5 hours", "Week"
    public var usedPercent: Double?       // 0...100, nil = unknown. Never invent 0.
    public var resetsAt: Date?
    public var durationSeconds: Double?   // 18000, 604800
    public var readAt: Date? = nil        // set when the last answer left this one out: it is from then, not from the reading's own time
    public var extra: Bool? = nil         // true: an allowance of its own beside the ordinary one, so it says nothing about ordinary work
    public init(id: String, title: String, usedPercent: Double?, resetsAt: Date?, durationSeconds: Double?) { self.id = id; self.title = title; self.usedPercent = usedPercent; self.resetsAt = resetsAt; self.durationSeconds = durationSeconds }
    /// Share of the window already gone, 0...100.
    public func elapsedPercent(at now: Date = Date()) -> Double? {
        guard let r = resetsAt, let d = durationSeconds, d > 0 else { return nil }
        return min(100, max(0, (1 - r.timeIntervalSince(now) / d) * 100))
    }
    /// The reset time has gone by since this was read, so the figure is no longer current.
    public func resetPassed(at now: Date = Date()) -> Bool { resetsAt.map { $0 <= now } ?? false }
    /// It came with the last answer, and has not been reset since.
    public func isCurrent(at now: Date = Date()) -> Bool { readAt == nil && !resetPassed(at: now) }
}
public struct Forecast: Codable, Sendable, Hashable { // run-out range for one window
    public var windowID: String; public var earliest: Date?; public var latest: Date?; public var note: String
    public init(windowID: String, earliest: Date?, latest: Date?, note: String) { self.windowID = windowID; self.earliest = earliest; self.latest = latest; self.note = note }
}
/// Which step of its maker's colour an account has. It is given once by a Mac the account is on and goes with the account to the others, so a new name or a new account changes nobody else's colour.
public struct AccountShade: Codable, Sendable, Hashable {
    public var step: Int, at: Date
    public init(step: Int, at: Date) { self.step = step; self.at = at }
    /// The one that was given first counts, on every Mac.
    public static func first(_ a: AccountShade?, _ b: AccountShade?) -> AccountShade? { guard let a, let b else { return a ?? b }; return (a.at, a.step) <= (b.at, b.step) ? a : b }
    /// The step of every account. Two that were given the same one, by Macs that had not met: the first keeps it. Who has none takes the next free one, in the order of ids, which no name changes.
    public static func steps(_ all: [AccountUsage]) -> [String: Int] {
        var out: [String: Int] = [:]
        for (_, some) in Dictionary(grouping: all, by: \.provider) {
            var taken: Set<Int> = []
            for (a, s) in some.compactMap({ a in a.shade.map { (a, $0) } }).sorted(by: { ($0.1.at, $0.0.id) < ($1.1.at, $1.0.id) }) where s.step >= 0 && taken.insert(s.step).inserted { out[a.id] = s.step }
            var next = 0
            for a in some.sorted(by: { $0.id < $1.id }) where out[a.id] == nil { while taken.contains(next) { next += 1 }; taken.insert(next); out[a.id] = next }
        }
        return out
    }
}
public struct AccountUsage: Codable, Sendable, Identifiable, Equatable {
    public var id: String                 // stable: provider + "/" + short hash of email+org
    public var provider: Provider
    public var email: String?             // local and paired Macs only
    public var organisation: String?
    public var plan: String?
    public var displayName: String        // the owner's name for it, else a short default
    public var signedInOn: [String]       // mac ids where it is signed in now
    public var signInAgainOn: [String]?   // mac ids where this tool has a saved sign-in that stopped working; which account it was is not known
    public var limits: Reading<[LimitWindow]>
    public var forecasts: [Forecast]
    public var paidAfterLimit: Bool? = nil   // true: once a limit is used up, work goes on and is charged to paid credits. nil = not known, or an older version
    public var ordinaryUsageAllowed: Bool? = nil   // Codex says itself whether ordinary work may go on. nil = it did not say, or an older version
    public var permissionAt: Date? = nil           // when it last said so, or last left it out. Figures from a chat do not move it
    /// Percentages alone do not prove there is room: Codex can refuse work at 25 %, and asks not to have it worked out from them.
    public var mayWork: Bool { provider != .codex || ordinaryUsageAllowed == true }
    public var native: String? = nil               // a hash of the provider's own id for it. Two that differ are two accounts, whatever their names
    public var idsOn: [String: [String]]? = nil    // Mac id: what that Mac calls it, where that is not `id`. Only in a list made from several Macs
    public var shade: AccountShade? = nil          // which step of its maker's colour it was given. nil: not given yet, or an older version
    public var cases: [UseCase]? = nil             // where a choice changes what the allowance gives, most important first. Only beside `paces`
    public var paces: [LimitPace]? = nil           // how fast each limit is used. Only in an answer made for somebody who looks; nil from an older version
    /// Proved by a current reading, never by a missing one. Without a named limit, an allowance beside the ordinary one is left out.
    public func hasRoom(below most: Double, window: String? = nil, at now: Date = Date()) -> Bool {
        guard limits.state == .live, mayWork else { return false }
        let w = (limits.value ?? []).filter { window == nil ? $0.extra != true : $0.id == window }
        return !w.isEmpty && w.allSatisfy { $0.isCurrent(at: now) && ($0.usedPercent ?? 100) < most }
    }
    public init(id: String, provider: Provider, email: String? = nil, organisation: String? = nil, plan: String? = nil, displayName: String, signedInOn: [String] = [], limits: Reading<[LimitWindow]>, forecasts: [Forecast] = []) { self.id = id; self.provider = provider; self.email = email; self.organisation = organisation; self.plan = plan; self.displayName = displayName; self.signedInOn = signedInOn; self.limits = limits; self.forecasts = forecasts }
}

// MARK: This Mac
/// A folder that holds `.git`, as the disk numbers it and not by name: two clones with one name differ, and two folders inside one checkout do not.
public struct Checkout: Sendable, Hashable { public var device: Int32; public var file: UInt64; public init(device: Int32, file: UInt64) { self.device = device; self.file = file } }
public struct AgentRun: Codable, Sendable, Identifiable, Hashable {
    public var id: String; public var pid: Int32; public var tool: String   // claude, codex, antigravity
    public var host: String               // "T3 Code", "Terminal", "Claude", "SSH", "unknown"
    public var project: String?; public var startedAt: Date?; public var cpuPercent: Double
    public var busy: Bool                 // working, not just an open process
    public var load: AgentLoad? = nil     // nil from an older version, or when it cannot be split from another chat
    public var product: String? = nil     // how it is being run: "Claude Code", "Codex CLI", "Codex app", "Antigravity". nil from an older version
    /// The checkout it was seen working in. Only inside the helper that saw it: it is never saved or sent, so no other Mac or program learns of it.
    public var checkout: Checkout? = nil
    enum CodingKeys: String, CodingKey, CaseIterable { case id, pid, tool, host, project, startedAt, cpuPercent, busy, load, product }      // all but `checkout`
    public init(id: String, pid: Int32, tool: String, host: String, project: String?, startedAt: Date?, cpuPercent: Double, busy: Bool) { self.id = id; self.pid = pid; self.tool = tool; self.host = host; self.project = project; self.startedAt = startedAt; self.cpuPercent = cpuPercent; self.busy = busy }
}
public struct DriveInfo: Codable, Sendable, Identifiable, Hashable {
    public enum Kind: String, Codable, Sendable { case `internal`, external, network }
    public var id: String                 // volume UUID, or "net:<server>/<share>" for network shares
    public var name: String; public var label: String?; public var purpose: String?; public var labelBy: String?
    public var kind: Kind; public var mountPath: String?; public var totalBytes: Int64; public var freeBytes: Int64
    public var keepFreeBytes: Int64       // the floor
    public var spaceKnown: Bool? = nil    // false: the drive is here but did not say how full it is, so the figures above are old or empty. nil from an older version
    public var readOnly: Bool? = nil      // nil from an older version
    /// What it is made of. nil: macOS does not say, as for many USB cases, or it came from an older version. Never guessed. On the network it is not known.
    public enum Medium: String, Codable, Sendable { case ssd, hdd }
    public var medium: Medium? { get { mediumWord.flatMap(Medium.init) } set { mediumWord = newValue?.rawValue } }
    private var mediumWord: String? = nil // as it was sent, so a word from a newer version is not known here and loses nothing else
    enum CodingKeys: String, CodingKey { case id, name, label, purpose, labelBy, kind, mountPath, totalBytes, freeBytes, keepFreeBytes, spaceKnown, readOnly, mediumWord = "medium" }
    public var spareBytes: Int64 { freeBytes - keepFreeBytes }
    public var knownFree: Int64? { spaceKnown == false ? nil : freeBytes }
    public var knownSpare: Int64? { spaceKnown == false ? nil : spareBytes }
    public init(id: String, name: String, label: String? = nil, purpose: String? = nil, labelBy: String? = nil, kind: Kind, mountPath: String?, totalBytes: Int64, freeBytes: Int64, keepFreeBytes: Int64) { self.id = id; self.name = name; self.label = label; self.purpose = purpose; self.labelBy = labelBy; self.kind = kind; self.mountPath = mountPath; self.totalBytes = totalBytes; self.freeBytes = freeBytes; self.keepFreeBytes = keepFreeBytes }
}
public extension Collection where Element == DriveInfo {
    /// The disk macOS runs from, where jobs and chats are written unless told otherwise. A second internal disk is never taken for it: nil when it is not there, or not certain.
    var startupDisk: DriveInfo? { let d = filter { $0.kind == .internal && $0.mountPath == "/" }; return d.count == 1 ? d[0] : nil }
}
public struct NetworkInfo: Codable, Sendable, Hashable {
    public var online: Bool; public var interface: String; public var vpnActive: Bool; public var unasReachable: Bool?
    public var connection: Connection? = nil // Wi-Fi or a cable, and how good. nil: not read yet, or an older version
    public init(online: Bool, interface: String, vpnActive: Bool, unasReachable: Bool?) { self.online = online; self.interface = interface; self.vpnActive = vpnActive; self.unasReachable = unasReachable }
}
public struct HostStats: Codable, Sendable, Hashable {
    public var cpuPercent: Double; public var load1: Double; public var cores: Int; public var memoryUsedPercent: Double; public var memoryPressure: String // normal, warning, critical
    public var onBattery: Bool; public var batteryPercent: Int?; public var ownerIdleSeconds: Double?
    public var readings: MacReadings? = nil   // nil from an older version
    public var unread: [String]? = nil        // processor, load, memory, battery: not read this time, so the figure above only fills the space. Use the ones below.
    public var knownCPU: Double? { has("processor") ? cpuPercent : nil }
    public var knownLoad: Double? { has("load") ? load1 : nil }
    public var knownMemoryUsed: Double? { has("memory") ? memoryUsedPercent : nil }
    public var knownOnBattery: Bool? { has("battery") ? onBattery : nil }
    private func has(_ what: String) -> Bool { unread?.contains(what) != true }
    public init(cpuPercent: Double, load1: Double, cores: Int, memoryUsedPercent: Double, memoryPressure: String, onBattery: Bool, batteryPercent: Int?, ownerIdleSeconds: Double?) { self.cpuPercent = cpuPercent; self.load1 = load1; self.cores = cores; self.memoryUsedPercent = memoryUsedPercent; self.memoryPressure = memoryPressure; self.onBattery = onBattery; self.batteryPercent = batteryPercent; self.ownerIdleSeconds = ownerIdleSeconds }
}

/// What one agent and everything it started is using. nil = could not be read, never zero.
extension AgentRun {
    /// Real work that sleep would stop. One that waits for a person has nothing to lose.
    public var needsTheMac: Bool { busy && load?.waiting != true }
    /// What is counted and shown as working. Each agent is one of waiting, quiet for ten minutes, or working, in that order.
    public var isWorking: Bool { needsTheMac && load?.quietSeconds == nil }
}
public struct AgentLoad: Codable, Sendable, Hashable {
    public var memoryBytes: Int64?; public var gpuPercent: Double?; public var diskBytesPerSecond: Double?
    public var processes: Int             // the agent itself and everything it started that still runs
    public var mostly: String?            // the program it started that uses most, by name only
    public var waiting: Bool?             // the tool says it waits for an answer from a person
    public var quietSeconds: Double?      // mid-turn, but nothing written and nothing it started is working. Set after 10 minutes. A sign, not proof.
    public var unread: Int? = nil         // programs it started that macOS keeps closed to us, such as one run with sudo: left out of the figures above, which are then partial. Never quiet while one runs. nil: none
    public init(memoryBytes: Int64? = nil, gpuPercent: Double? = nil, diskBytesPerSecond: Double? = nil, processes: Int = 1, mostly: String? = nil, waiting: Bool? = nil, quietSeconds: Double? = nil, unread: Int? = nil) { self.memoryBytes = memoryBytes; self.gpuPercent = gpuPercent; self.diskBytesPerSecond = diskBytesPerSecond; self.processes = processes; self.mostly = mostly; self.waiting = waiting; self.quietSeconds = quietSeconds; self.unread = unread }
}
/// Can this Mac take another agent?
public struct Room: Codable, Sendable, Hashable {
    public enum Answer: String, Codable, Sendable { case yes, tight, no, unknown
        public init(from d: Decoder) throws { self = Answer(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
        /// What agents read after "room for another agent". People read Ready, Limited, Unavailable or Unknown for the same four, under "Ready for agents". In data it stays the raw value.
        public var word: String { switch self { case .yes: "Yes"; case .tight: "Limited"; case .no: "No"; case .unknown: "Unknown" } }
    }
    public struct Reason: Codable, Sendable, Hashable { public var what: String; public var text: String; public var said: Said?   // `said`: the text as a code, nil from an older version. what: memory, swap, heat, processor, simulator, battery, power, disk, limits
        public var severe: Bool? = nil        // true: this alone makes the answer no. nil from an older version, or when it only limits
        public init(what: String, text: String, said: Said? = nil, severe: Bool? = nil) { self.what = what; self.text = text; self.said = said; self.severe = severe } }
    public var answer: Answer; public var reasons: [Reason]; public var since: Date   // the deciding reasons, worst first, two at most
    public var more: [Reason]? = nil          // the others that hold too. nil: none, or an older version
    public init(answer: Answer, reasons: [Reason], since: Date) { self.answer = answer; self.reasons = reasons; self.since = since }
}
/// The readings that decide whether a Mac can take another agent, or explain why it is slow. nil = could not be read. Never draw nil as 0.
public struct MacReadings: Codable, Sendable, Hashable {
    public var at: Date
    public var performanceCorePercent: Double?; public var efficiencyCorePercent: Double?
    public var gpuPercent: Double?; public var gpuMemoryBytes: Int64?
    public var memoryFreePercent: Double?     // the kernel's own level. It counts memory that apps are using, so it is not what a new job can have, and no longer decides anything
    public var memoryAvailableBytes: Int64? = nil   // an estimate of what a new job can have without swapping: free, purgeable and file-backed pages. nil from an older version
    public var performanceCores: Int? = nil; public var efficiencyCores: Int? = nil   // how many of each kind. nil: not known, or an older version
    public var everySeconds: Double? = nil    // since the look before this one, whole seconds. nil at the first look, or an older version
    public var warming: Bool? = nil           // true: the first look, or the first after a sleep, so nothing that needs two looks is there yet
    public var diskWatched: Bool? = nil       // true: the startup disk was watched long enough to say whether it is filling, so no `diskFullAt` means that it is not
    public var swapBytesPerSecond: Double?    // in and out together: this is what makes a Mac slow, not swap in use
    public var swapUsedBytes: Int64?; public var compressedBytes: Int64?
    public var heat: String?                  // normal, warm, hot, critical
    public var temperatureC: Double? = nil    // the hottest part of the processor, whole degrees. nil = nobody watches it, not known, or an older version
    public var lowPower: Bool?
    public var diskWaitMS: Double?            // average wait for one read or write on the busiest local drive
    public var diskBytesPerSecond: Double?
    public var diskFullAt: Date?              // when the internal disk reaches its floor at the present rate. nil = not falling, or not known yet
    public var openFilesPercent: Double?; public var processesPercent: Double?   // of what macOS allows
    public var simulators: Int?
    public var simulatorStartedAt: Date?      // the newest one still running. nil = none, or an older version
    /// A simulator takes most of the Mac while it starts, before the other readings show it.
    public func isSimulatorStarting(at now: Date) -> Bool { simulatorStartedAt.map { (0..<180).contains(now.timeIntervalSince($0)) } ?? false }
    public var leftBehind: [LeftBehind]?; public var others: [ProgramUse]?       // others: the biggest programs that are not agents
    public var unread: [String]               // readings that failed this time
    public var room: Room?
    public init(at: Date = Date(), unread: [String] = [], room: Room? = nil) { self.at = at; self.unread = unread; self.room = room }
}
/// Still running after the agent that started it ended.
public struct LeftBehind: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(pid)-\(Int(startedAt.timeIntervalSince1970))" }
    public var pid: Int32; public var name: String; public var kind: String   // simulator, server, build, program
    public var tool: String; public var project: String?; public var startedAt: Date; public var agentEndedAt: Date
    public var memoryBytes: Int64?; public var cpuPercent: Double?; public var ports: [Int]
    public init(pid: Int32, name: String, kind: String, tool: String, project: String?, startedAt: Date, agentEndedAt: Date, memoryBytes: Int64?, cpuPercent: Double?, ports: [Int]) { self.pid = pid; self.name = name; self.kind = kind; self.tool = tool; self.project = project; self.startedAt = startedAt; self.agentEndedAt = agentEndedAt; self.memoryBytes = memoryBytes; self.cpuPercent = cpuPercent; self.ports = ports }
}
public struct ProgramUse: Codable, Sendable, Hashable { public var name: String; public var cpuPercent: Double; public var memoryBytes: Int64?; public var gpuPercent: Double?
    public var processes: Int? = nil      // how many programs are counted under this name. nil from an older version
    public var startedAt: Date? = nil     // when the newest simulator in it was started
    public var cpuKnown: Bool? = nil      // false: only counted, its processor use could not be read
    /// A simulator that began lately and still works hard. Starting one runs hundreds of programs.
    public func isStarting(at now: Date) -> Bool { startedAt.map { (0..<600).contains(now.timeIntervalSince($0)) } == true && (cpuKnown == false || cpuPercent >= 100) }
    public init(name: String, cpuPercent: Double, memoryBytes: Int64?, gpuPercent: Double?) { self.name = name; self.cpuPercent = cpuPercent; self.memoryBytes = memoryBytes; self.gpuPercent = gpuPercent } }

extension MacSnapshot {
    /// What uses most of the processor while this Mac is overloaded: "iOS Simulator, starting". nil when it is not overloaded, or nothing stands out.
    /// Goes by the time of the readings, so an old answer says what was true then.
    public var overloadedBy: String? {
        guard let h = host, h.isOverloaded, let r = h.readings else { return nil }
        // When the programs could not be read closely, the agents listed are from before.
        var users: [(name: String, cpu: Double)] = r.unread.contains("programs") ? [] : agents.map { (($0.product ?? $0.tool) + ($0.load?.mostly.map { ", mostly \($0)" } ?? ""), $0.cpuPercent) }
        users += (r.others ?? []).map { ($0.name + ($0.isStarting(at: r.at) ? ", starting" : ""), $0.cpuPercent) }
        users += (r.leftBehind ?? []).map { ($0.name, $0.cpuPercent ?? 0) }
        if let top = users.max(by: { $0.cpu < $1.cpu }), top.cpu >= 100 { return Text.safe(top.name, max: 60) }
        return r.others?.first { $0.cpuKnown == false && $0.isStarting(at: r.at) }.map { Text.safe($0.name, max: 40) + ", starting" }
    }
}

// MARK: Keep awake
public enum AwakeMode: String, Codable, Sendable, CaseIterable { case auto, on, timed, off }
public struct Hold: Codable, Sendable, Identifiable, Hashable {
    public var id: String; public var reason: String; public var by: String   // "claude", "codex", "owner"
    public var proof: String              // process, claimed, owner
    public var pid: Int32?; public var startedAt: Date; public var until: Date
    public init(id: String, reason: String, by: String, proof: String, pid: Int32?, startedAt: Date, until: Date) { self.id = id; self.reason = reason; self.by = by; self.proof = proof; self.pid = pid; self.startedAt = startedAt; self.until = until }
}
public struct AwakeStatus: Codable, Sendable, Equatable {
    public var mode: AwakeMode; public var modeUntil: Date?; public var holds: [Hold]
    public var otherHolders: [String]     // other apps really keeping it awake
    public var awake: Bool; public var note: String?   // e.g. lid closed on battery cannot be guaranteed
    public var report: AwakeReport? = nil   // sessions, rules, limits and every reason. nil from an older version
    public init(mode: AwakeMode, modeUntil: Date?, holds: [Hold], otherHolders: [String], awake: Bool, note: String?) { self.mode = mode; self.modeUntil = modeUntil; self.holds = holds; self.otherHolders = otherHolders; self.awake = awake; self.note = note }
}

// MARK: Storage: where each tool's files live
public struct StoreSpec: Codable, Sendable, Identifiable, Hashable {
    public var id: String                 // "claude-projects", "codex-sessions", "codex-archive", "antigravity-conversations"
    public var tool: Provider; public var title: String
    public var path: String               // absolute, the path the tool itself uses
    public init(id: String, tool: Provider, title: String, path: String) { self.id = id; self.tool = tool; self.title = title; self.path = path }
}
public struct StorageRoot: Codable, Sendable, Identifiable, Hashable { // a place the owner chose
    public enum Kind: String, Codable, Sendable { case local, external, network }
    public var id: String; public var title: String; public var kind: Kind
    public var driveID: String?           // DriveInfo.id, so a changed mount path still matches
    public var path: String               // folder on this Mac, e.g. /Volumes/Archive/AgentHelper
    public init(id: String, title: String, kind: Kind, driveID: String?, path: String) { self.id = id; self.title = title; self.kind = kind; self.driveID = driveID; self.path = path }
}
public enum StorePhase: String, Codable, Sendable { case original, copying, verifying, switched, away, needsAttention = "needs_attention" }
public struct StoreStatus: Codable, Sendable, Identifiable, Equatable {
    public var id: String { spec.id }
    public var spec: StoreSpec; public var phase: StorePhase
    public var rootID: String?            // nil = original place
    public var resolvedPath: String; public var bytes: Int64; public var files: Int
    /// Numeric fields stay on the wire for older clients. False means neither total is confirmed.
    public var sizeKnown: Bool?
    public var countedAt: Date?           // last complete count, retained if a later attempt failed
    public var countAttempt: Date?        // latest attempt, successful or not
    public var keptOriginal: String?      // set-aside original, still on disk until the owner deletes it
    public var progress: Double?          // 0...1 while copying or verifying
    public var health: Health; public var message: String
    public init(spec: StoreSpec, phase: StorePhase, rootID: String?, resolvedPath: String, bytes: Int64, files: Int, keptOriginal: String?, progress: Double?, health: Health, message: String, sizeKnown: Bool? = nil, countedAt: Date? = nil, countAttempt: Date? = nil) {
        self.spec = spec; self.phase = phase; self.rootID = rootID; self.resolvedPath = resolvedPath; self.bytes = bytes; self.files = files; self.keptOriginal = keptOriginal; self.progress = progress; self.health = health; self.message = message
        self.sizeKnown = sizeKnown; self.countedAt = countedAt; self.countAttempt = countAttempt
    }

    public var isUncounted: Bool {
        if let sizeKnown { return !sizeKnown }
        // Older helpers marked missing counts in the message. An empty folder can also have two zeroes.
        return (files == 0 && bytes == 0 && message.contains("not been counted")) || message.contains("The previous size is unconfirmed.")
    }

    /// A partial sum includes only measured folders. Without a single count even the subtotal is unknown.
    public static func countedSize(of stores: [StoreStatus]) -> (bytes: Int64, complete: Bool)? {
        var total: Int64 = 0, measured = 0
        for store in stores where !store.isUncounted {
            let (next, overflow) = total.addingReportingOverflow(store.bytes)
            guard !overflow, store.bytes >= 0 else { return nil }
            total = next; measured += 1
        }
        guard measured > 0 else { return nil }
        return (total, measured == stores.count)
    }
}
public struct StorageStatus: Codable, Sendable, Equatable { public var roots: [StorageRoot]; public var stores: [StoreStatus]
    public init(roots: [StorageRoot], stores: [StoreStatus]) { self.roots = roots; self.stores = stores } }

// MARK: Sync and peers
public struct PeerSpec: Codable, Sendable, Identifiable, Hashable {
    public var id: String                 // "mini"
    public var title: String; public var hosts: [String]   // ssh names in the order to try: LAN first, then VPN
    public var syncChats: Bool
    public var uuid: String?              // the hardware id of the Mac that answered. Every SSH name must lead to it. nil: added before this was kept
    public var modelCode: String? = nil   // Apple's code for the exact model, as a search found it. Not kept in the list: there the Mac's own reading says it
    public init(id: String, title: String, hosts: [String], syncChats: Bool = false, uuid: String? = nil, modelCode: String? = nil) { self.id = id; self.title = title; self.hosts = hosts; self.syncChats = syncChats; self.uuid = uuid; self.modelCode = modelCode }
}
/// How to add a Mac: as a new one, or in place of what the list says about it now.
public struct PeerAdd: Sendable {
    public var replacing: String?, chats: Bool?, saves: Bool       // chats nil: as it was, or off for a new Mac. saves false: only look
    public var expectedUUID: String?
    public init(replacing: String? = nil, chats: Bool? = nil, saves: Bool = true, expectedUUID: String? = nil) {
        self.replacing = replacing; self.chats = chats; self.saves = saves; self.expectedUUID = expectedUUID
    }
    /// Nearby setup confirms a new machine only. A changed address must never edit an existing Mac.
    public func accepts(uuid: String, isNew: Bool) -> Bool {
        guard let expectedUUID else { return true }
        return isNew && !expectedUUID.isEmpty && uuid == expectedUUID
    }
}
public struct PeerCheck: Codable, Sendable { public var peer: PeerSpec; public var isNew: Bool; public var silent: [String]       // SSH names that did not answer
    public init(peer: PeerSpec, isNew: Bool, silent: [String] = []) { self.peer = peer; self.isNew = isNew; self.silent = silent } }
public struct SyncStatus: Codable, Sendable, Equatable {
    public var running: Bool; public var lastStarted: Date?; public var lastFinished: Date?; public var lastForced: Date?
    public var perPeer: [PeerSync]; public var message: String
    public var asked: [String]? = nil     // the other Macs the last finished round was for. A row of any other Mac is from an earlier one. nil from an older version
    public struct PeerSync: Codable, Sendable, Identifiable, Equatable { public var id: String; public var reachable: Bool; public var route: String?; public var lastSynced: Date?; public var filesMoved: Int; public var bytesMoved: Int64; public var conflicts: Int; public var error: String?
        public init(id: String, reachable: Bool, route: String?, lastSynced: Date?, filesMoved: Int, bytesMoved: Int64, conflicts: Int, error: String?) { self.id = id; self.reachable = reachable; self.route = route; self.lastSynced = lastSynced; self.filesMoved = filesMoved; self.bytesMoved = bytesMoved; self.conflicts = conflicts; self.error = error } }
    public init(running: Bool, lastStarted: Date?, lastFinished: Date?, lastForced: Date?, perPeer: [PeerSync], message: String) { self.running = running; self.lastStarted = lastStarted; self.lastFinished = lastFinished; self.lastForced = lastForced; self.perPeer = perPeer; self.message = message }
}

// MARK: Backup
public struct BackupSource: Codable, Sendable, Identifiable, Equatable { public var id: String; public var title: String; public var found: Int; public var saved: Int; public var skipped: Int; public var oldestUnprotected: Date?; public var verifiedTo: Date?; public var error: String?
    public init(id: String, title: String, found: Int, saved: Int, skipped: Int, oldestUnprotected: Date?, verifiedTo: Date?, error: String?) { self.id = id; self.title = title; self.found = found; self.saved = saved; self.skipped = skipped; self.oldestUnprotected = oldestUnprotected; self.verifiedTo = verifiedTo; self.error = error } }
public struct BackupStatus: Codable, Sendable, Equatable { public var running: Bool; public var destination: String?; public var lastFinished: Date?; public var sources: [BackupSource]; public var health: Health; public var message: String
    /// A change of folder for saved chats that is under way, as in `history`. `move.paused` says that the backup pause holds it too.
    public var move: CopyMove? = nil
    public init(running: Bool, destination: String?, lastFinished: Date?, sources: [BackupSource], health: Health, message: String) { self.running = running; self.destination = destination; self.lastFinished = lastFinished; self.sources = sources; self.health = health; self.message = message } }

extension BackupStatus {
    /// What the message is when the owner has not chosen backups, or has stopped or paused them. Said here once, so a reader can tell it from a fault.
    public static let stoppedWords = "Backups stopped.", pausedWords = "Backups paused."
    public var isPaused: Bool { message == Self.pausedWords }
    /// Nothing is being saved, because nobody asked for it. A place that was chosen and cannot be reached is a fault, not this.
    public var isOff: Bool { message == Self.stoppedWords || destination == nil && lastFinished == nil }
}

// MARK: VPN for Claude and OpenAI traffic only
public struct ProxyStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case off, starting, on, failed, notConfigured = "not_configured" }
    public var state: State; public var provider: String?      // "Surfshark (WireGuard)", "SOCKS5", "Through mini"
    public var domains: [String]; public var exitIP: String?; public var checkedAt: Date?
    public var blockIfDown: Bool; public var covers: [String]  // "Claude Code", "Codex", "Desktop apps"
    public var message: String
    public var vpn: VPNReport? = nil                           // the whole picture. nil: an older version
    public var takenAt: Date? = nil                            // when this was read, which can be earlier than the rest of the Mac
    public init(state: State, provider: String?, domains: [String], exitIP: String?, checkedAt: Date?, blockIfDown: Bool, covers: [String], message: String) { self.state = state; self.provider = provider; self.domains = domains; self.exitIP = exitIP; self.checkedAt = checkedAt; self.blockIfDown = blockIfDown; self.covers = covers; self.message = message }
}

// MARK: Needs you, reports, history
public struct NeedItem: Codable, Sendable, Identifiable, Hashable { public var id: String; public var mac: String; public var text: String; public var by: String; public var ref: String?; public var createdAt: Date; public var clearedAt: Date?; public var snoozedUntil: Date?
    public var kind: String? = nil        // "request": an agent asked for input. nil: shown in the menu only
    public var source: String? = nil      // the installation it was raised on, whatever that Mac is called here
    public var to: String? = nil          // the installation that may notify for it. nil: none
    public var agentRun: String? = nil    // the `AgentRun.id` that asked, when this helper saw the process itself. Its own wait is the same matter
    public var cause: String? = nil       // the checked condition it waits for, the same for every request that waits for it
    public init(id: String, mac: String, text: String, by: String, ref: String?, createdAt: Date, clearedAt: Date? = nil, snoozedUntil: Date? = nil) { self.id = id; self.mac = mac; self.text = text; self.by = by; self.ref = ref; self.createdAt = createdAt; self.clearedAt = clearedAt; self.snoozedUntil = snoozedUntil } }
public struct EventItem: Codable, Sendable, Identifiable, Hashable { public var id: String; public var at: Date; public var mac: String; public var kind: String; public var text: String
    /// What happened as a code and its facts, for the app to say in its own language and with its own names. nil: an older helper, or a line that only has words.
    public var said: Said?
    public init(id: String = UUID().uuidString, at: Date = Date(), mac: String, kind: String, text: String, said: Said? = nil) { self.id = id; self.at = at; self.mac = mac; self.kind = kind; self.text = text; self.said = said } }
public struct RunRecord: Codable, Sendable, Identifiable, Hashable { public var id: String; public var tool: String; public var project: String?; public var title: String; public var startedAt: Date?; public var endedAt: Date?; public var model: String?; public var effort: String?; public var inputTokens: Int; public var outputTokens: Int; public var promptBy: String; public var claim: String?; public var verdict: String?; public var path: String
    public var chosenModel: String?      // what was asked for; `model` is what answered. nil: the files do not say
    public var toolVersion: String?      // the version of Claude Code or Codex that wrote it
    public var counted: Bool?            // false: nothing in its file says how many tokens it used, so 0 is not a figure
    public var startedFrom: String?      // the tool's own word for how it was started, such as "claude-desktop" or "codex_cli_rs"; nil: not said
    public init(id: String, tool: String, project: String?, title: String, startedAt: Date?, endedAt: Date?, model: String?, effort: String?, inputTokens: Int, outputTokens: Int, promptBy: String, claim: String?, verdict: String?, path: String, chosenModel: String? = nil, toolVersion: String? = nil, startedFrom: String? = nil) { self.chosenModel = chosenModel; self.toolVersion = toolVersion; self.startedFrom = startedFrom; self.id = id; self.tool = tool; self.project = project; self.title = title; self.startedAt = startedAt; self.endedAt = endedAt; self.model = model; self.effort = effort; self.inputTokens = inputTokens; self.outputTokens = outputTokens; self.promptBy = promptBy; self.claim = claim; self.verdict = verdict; self.path = path } }
public struct SearchHit: Codable, Sendable, Identifiable, Hashable { public var id: String; public var kind: String; public var title: String; public var snippet: String; public var at: Date?; public var mac: String
    public var run: String? = nil         // the chat it was found in, as in `RunFact.run`. nil from an older version
    public init(id: String, kind: String, title: String, snippet: String, at: Date?, mac: String, run: String? = nil) { self.id = id; self.kind = kind; self.title = title; self.snippet = snippet; self.at = at; self.mac = mac; self.run = run } }
public struct WeekReview: Codable, Sendable { public var from: Date; public var to: Date; public var runs: Int; public var ownerPrompts: Int; public var tokensOut: Int; public var byModel: [String: Int]; public var byProject: [String: Int]; public var verdicts: [String: Int]; public var notes: [String]
    public init(from: Date, to: Date, runs: Int, ownerPrompts: Int, tokensOut: Int, byModel: [String: Int], byProject: [String: Int], verdicts: [String: Int], notes: [String]) { self.from = from; self.to = to; self.runs = runs; self.ownerPrompts = ownerPrompts; self.tokensOut = tokensOut; self.byModel = byModel; self.byProject = byProject; self.verdicts = verdicts; self.notes = notes } }

// MARK: Whole picture
/// A part that does not move on while the rest works: what it is known up to, since when, and `off` when it was left off after crashes.
public struct StandsStill: Codable, Sendable, Hashable {
    public var part: String; public var upTo: Date?; public var since: Date?; public var off: Bool?
    public init(part: String, upTo: Date? = nil, since: Date? = nil, off: Bool? = nil) { self.part = part; self.upTo = upTo; self.since = since; self.off = off }
}

/// Everything one Mac knows about itself. This is what crosses between Macs and what the UI draws.
public struct MacSnapshot: Codable, Sendable, Identifiable, Equatable {
    public var still: [StandsStill]? = nil // parts that stand still or are off. nil = an older version
    public var id: String; public var title: String; public var model: String; public var osVersion: String; public var appVersion: String
    /// How `why` begins on a Mac that did answer, but with one part that is older than the rest.
    public static let notLately = "Not read lately: "
    public var isPartlyOld: Bool { state == .lastKnown && why?.hasPrefix(Self.notLately) == true }
    public var takenAt: Date; public var state: Freshness; public var why: String?   // state is set by the receiver
    public var host: HostStats?; public var agents: [AgentRun]; public var drives: [DriveInfo]; public var network: NetworkInfo?
    public var awake: AwakeStatus?; public var storage: StorageStatus?; public var backup: BackupStatus?; public var proxy: ProxyStatus?; public var sync: SyncStatus?
    public var accounts: [AccountUsage]; public var needs: [NeedItem]
    public var can: [CanCheck]? = nil; public var blocked: [BlockedGroup]? = nil   // what works here, and what stopped agents in the last 7 days. nil = not read yet, or an older version
    public var desk: NeedDesk? = nil       // whose `needs` these are and when they were last read. nil = an older version
    public var setup: SetupGlance? = nil   // what is chosen, what is left, and what an agent is setting up now. nil = an older version
    public var modelCode: String? = nil    // Apple's code for the exact model, such as "Mac16,10". nil = not read, or an older version
    public var spec: MacSpec? = nil        // chip, cores, memory and macOS. `from` is when it was read. nil = not read, or an older version
    public var allowances: [ProviderAllowance]? = nil // Optional on earlier helpers. No account identifiers.
    public var tools: [ToolVersion]? = nil // agent apps, commands and Xcode with their versions. nil = not read, or an older version
    public var speeds: [SpeedResult]? = nil // the last speed test of each kind and target, newest first. nil = none, or an older version
    public var life: MacLife? = nil       // the last word from this Mac about leaving. nil when not known
    public var condition: MacCondition? = nil // the screen, the lid, the charger and what is installed. nil = not read, or an older version
    public var tailnet: Tailnet? = nil    // Tailscale on that Mac. nil = not read, or an older version
    public var way: MacWay? = nil         // how this Mac reaches that one. nil for this Mac, and when it did not answer
    public var here: HereUntil? = nil     // somebody said that it stays until then. nil = nobody did, or an older version
    public var mail: MailSeen? = nil      // its newest note from iCloud Drive, only while it does not answer directly and the note is newer than `takenAt`. Set by the Mac that shows it
    public var update: UpdateGlance? = nil // which build of the helper answers, and newer ones. nil = an older version
    public var accountsUnread: Bool? = nil // true from the helper's start until it has looked for accounts once: an empty `accounts` then says nothing. nil = it has looked, or an older version
    public init(id: String, title: String, model: String = "", osVersion: String = "", appVersion: String = "1", takenAt: Date = Date(), state: Freshness = .live, why: String? = nil, host: HostStats? = nil, agents: [AgentRun] = [], drives: [DriveInfo] = [], network: NetworkInfo? = nil, awake: AwakeStatus? = nil, storage: StorageStatus? = nil, backup: BackupStatus? = nil, proxy: ProxyStatus? = nil, sync: SyncStatus? = nil, accounts: [AccountUsage] = [], needs: [NeedItem] = []) { self.id = id; self.title = title; self.model = model; self.osVersion = osVersion; self.appVersion = appVersion; self.takenAt = takenAt; self.state = state; self.why = why; self.host = host; self.agents = agents; self.drives = drives; self.network = network; self.awake = awake; self.storage = storage; self.backup = backup; self.proxy = proxy; self.sync = sync; self.accounts = accounts; self.needs = needs }
}
public struct FleetSnapshot: Codable, Sendable, Equatable {
    public var me: String; public var macs: [MacSnapshot]   // this Mac first
    public var accounts: [AccountUsage]                     // merged: newest reading per account wins, never added up
    public var needs: [NeedItem]; public var events: [EventItem]
    public var cases: [UseCase]? = nil                      // those of several accounts or Macs together. Only beside `accounts[].paces`
    /// Nobody can say yet that there are no accounts: this Mac, or one that answers, has not looked.
    public var isLookingForAccounts: Bool { accounts.isEmpty && macs.contains { $0.accountsUnread == true && ($0.id == me || $0.state == .live) } }
    public init(me: String, macs: [MacSnapshot], accounts: [AccountUsage], needs: [NeedItem], events: [EventItem]) { self.me = me; self.macs = macs; self.accounts = accounts; self.needs = needs; self.events = events }
}
/// Graph data. A nil value is a real gap and must be drawn as a gap.
public struct SeriesPoint: Codable, Sendable, Hashable { public var at: Date; public var value: Double?
    public init(at: Date, value: Double?) { self.at = at; self.value = value } }
public struct Series: Codable, Sendable, Identifiable { public var id: String; public var title: String; public var unit: String; public var points: [SeriesPoint]
    public var gaps: [ReadingGap]? = nil      // times nothing is known of, and why. nil from an older version, or when there is none
    public init(id: String, title: String, unit: String, points: [SeriesPoint]) { self.id = id; self.title = title; self.unit = unit; self.points = points } }
