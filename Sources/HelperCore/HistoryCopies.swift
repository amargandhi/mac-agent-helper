import Foundation

// What the copies are doing, as the screens and agents read it. Titles, projects and snippets are outside text: quote them.

public struct CopyProgress: Codable, Sendable, Equatable { public var step: String, done: Int, of: Int?, startedAt: Date
    public init(step: String, done: Int = 0, of: Int? = nil, startedAt: Date = Date()) { self.step = step; self.done = done; self.of = of; self.startedAt = startedAt } }
public struct CopyKind: Codable, Sendable, Equatable { public var provider: Provider, kind: HistoryKind, title: String, can: Bool, kept: Bool, found: Int?, note: String?
    public init(provider: Provider, kind: HistoryKind, can: Bool, kept: Bool, found: Int?, note: String?) { self.provider = provider; self.kind = kind; title = kind.title; self.can = can; self.kept = kept; self.found = found; self.note = note } }
public struct CopyPlace: Codable, Sendable, Equatable { public var id: String, title: String, kind: String, path: String, connected: Bool?, freeBytes: Int64?, keepFreeBytes: Int64
    public init(id: String, title: String, kind: String, path: String, connected: Bool?, freeBytes: Int64?, keepFreeBytes: Int64) { self.id = id; self.title = title; self.kind = kind; self.path = path; self.connected = connected; self.freeBytes = freeBytes; self.keepFreeBytes = keepFreeBytes } }
public struct CopyCounts: Codable, Sendable, Equatable {
    public var items = 0, versions = 0          // checked, where they belong
    public var waiting = 0                      // saved on this Mac until the drive is back
    public var uncopied = 0                     // changed, and not saved anywhere yet
    public var gone = 0                         // the original has gone, the copy stays
    public var bytes: Int64 = 0
    public init() {}
}
public struct CopyLeft: Codable, Sendable, Equatable { public var why: String, text: String, count: Int
    public init(_ why: String, _ count: Int) { self.why = why; self.count = count; let n = count == 1 ? "1 file" : "\(count) files"
        text = switch why { case "private": "Skipped \(n) that may contain private details."; case "opaque": "Skipped \(n) in a form that cannot be checked."; case "shot": count == 1 ? "Skipped 1 screenshot or recording." : "Skipped \(count) screenshots or recordings."
            case "too_big": "Skipped \(n) too large to check."; case "changing": count == 1 ? "1 chat still changing. Checking again later." : "\(count) chats still changing. Checking again later."
            case "short": count == 1 ? "Chat shortened or missing. Earlier versions are kept." : "\(count) chats shortened or missing. Earlier versions are kept."
            case "t3_text": "\(count == 1 ? "1 T3 Code chat has" : "\(count) T3 Code chats have") messages whose text could not be read. What could be read was saved."
            case "no_drive": "\(count == 1 ? "1 saved file waits" : "\(count) saved files wait") on this Mac for a drive that is not on the list. Add that drive again."
            case "older_check": "\(count == 1 ? "1 saved file was" : "\(count) saved files were") made before private details were checked more strictly, and may still hold some. They stay until you delete them."
            case "kept": "Old versions are not being deleted for now. Every version stays."; default: "Could not read \(n). Check Files and Folders." } } }
public struct CopyProblem: Codable, Sendable, Equatable { public var id: String, text: String, provider: Provider?, fix: String?
    public init(_ id: String, _ text: String, provider: Provider? = nil, fix: String? = nil) { self.id = id; self.text = text; self.provider = provider; self.fix = fix } }
/// `paused`: true while `backup --pause` holds this change of folder as well, since the move is a copy too. Missing when it is not paused.
public struct CopyMove: Codable, Sendable, Equatable { public var id: String, from: String, to: String, done: Int, of: Int, message: String, paused: Bool? = nil
    public init(id: String, from: String, to: String, done: Int, of: Int, message: String, paused: Bool? = nil) { self.id = id; self.from = from; self.to = to; self.done = done; self.of = of; self.message = message; self.paused = paused } }
/// `count`: older versions that will go one day. `from`: when the first of them may, said at least a day before, with how many (`due`) and how much space (`bytes`).
public struct CopyExpiry: Codable, Sendable, Equatable { public var days: Int, next: Date?, count: Int, from: Date?, due: Int?, bytes: Int64?
    public init(days: Int, next: Date?, count: Int, from: Date? = nil, due: Int? = nil, bytes: Int64? = nil) { self.days = days; self.next = next; self.count = count; self.from = from; self.due = due; self.bytes = bytes } }
/// One time that old versions were deleted. Every version of it is in the database table `copies_gone`.
public struct CopyRemoval: Codable, Sendable, Equatable { public var at: Date?, count: Int, bytes: Int64
    public init(at: Date? = nil, count: Int, bytes: Int64) { self.at = at; self.count = count; self.bytes = bytes }
    public var words: String { "\(count == 1 ? "1 older version" : "\(count) older versions"), \(bytes.formatted(.byteCount(style: .file)))" } }

/// One copy run. The ID is written down before the run is said to have started, so a lost reply or a restart can be looked up.
public struct CopyJob: Codable, Sendable, Equatable, Identifiable {
    /// accepted, running, checked, waiting, incomplete, stopped, or interrupted: the helper went away half way.
    public var id: String, state: String, why: String, startedAt: Date, finishedAt: Date?
    public var checked: Int, waiting: Int, skipped: Int, uncopied: Int, problem: String?
    public init(id: String, state: String, why: String, startedAt: Date, finishedAt: Date? = nil, checked: Int = 0, waiting: Int = 0, skipped: Int = 0, uncopied: Int = 0, problem: String? = nil) {
        self.id = id; self.state = state; self.why = why; self.startedAt = startedAt; self.finishedAt = finishedAt; self.checked = checked; self.waiting = waiting; self.skipped = skipped; self.uncopied = uncopied; self.problem = problem }
}

/// What the kit knows. The server adds the choices, the times and who changed what.
public struct CopiesStatus: Codable, Sendable {
    public var place: CopyPlace?, kinds: [CopyKind] = [], progress: CopyProgress?
    public var lastStarted: Date?, lastChecked: Date?, failed = false       // failed: the last run did not finish everything
    public var waitingFor: HistoryWait?
    public var counts = CopyCounts(), leftOut: [CopyLeft] = [], problems: [CopyProblem] = []
    public var move: CopyMove?, expiry: CopyExpiry?, removed: CopyRemoval?        // removed: the last time
    /// Chats by provider: checked, and still waiting or not copied.
    public struct Tally: Codable, Sendable, Equatable { public var saved: Int, left: Int; public init(saved: Int, left: Int) { self.saved = saved; self.left = left } }
    public var byProvider: [String: Tally] = [:]
    public var originals: OriginalsStatus?                  // the readable folders. Nil at the level light
    public var backup: BackupState?                         // the back-up of what is kept on this Mac. Nil: there is none, or `place` is the only one
    public var job: CopyJob?, gap: HistoryWeek.Gap?         // the latest run, and since when something has not been copied
    public init() {}
}
public struct HistoryReport: Codable, Sendable {
    public var mac: String, on: Bool, state: String, message: String, place: CopyPlace?, fields: [SetupField], kinds: [CopyKind], progress: CopyProgress?
    public var lastChecked: Date?, next: Date?, waitingFor: HistoryWait?, counts: CopyCounts, leftOut: [CopyLeft], problems: [CopyProblem]
    public var move: CopyMove?, expiry: CopyExpiry?, endSignals: [String: Date], earlier: String?, changes: [SetupChange]
    public var paused: Bool, job: CopyJob?, gap: HistoryWeek.Gap?, removed: CopyRemoval?
    public var offer: HistoryOffer?
    public var backup: BackupState?                         // the back-up of what is kept on this Mac
    public var level: HistoryLevel?, originals: OriginalsStatus?         // nil from a helper that has no levels
    public init(mac: String, on: Bool, state: String, message: String, status s: CopiesStatus, fields: [SetupField], next: Date?, waitingFor: HistoryWait?, endSignals: [String: Date], earlier: String?, changes: [SetupChange], paused: Bool = false) {
        backup = s.backup; originals = s.originals; self.paused = paused; job = s.job; gap = s.gap; removed = s.removed
        self.mac = mac; self.on = on; self.state = state; self.message = message; place = s.place; self.fields = fields; kinds = s.kinds; progress = s.progress; lastChecked = s.lastChecked; self.next = next; self.waitingFor = waitingFor
        counts = s.counts; leftOut = s.leftOut; problems = s.problems; move = s.move; expiry = s.expiry; self.endSignals = endSignals; self.earlier = earlier; self.changes = changes
    }
}

// MARK: Finding and restoring
public struct CopyVersionLine: Codable, Sendable, Equatable { public var id: String, checkedAt: Date?, lastAt: Date?, bytes: Int64, waiting: Bool, here: Bool
    public init(id: String, checkedAt: Date?, lastAt: Date?, bytes: Int64, waiting: Bool, here: Bool) { self.id = id; self.checkedAt = checkedAt; self.lastAt = lastAt; self.bytes = bytes; self.waiting = waiting; self.here = here } }
public struct FoundCopy: Codable, Sendable, Equatable, Identifiable {
    public var id: String, chat: String, provider: String, kind: String, title: String, project: String?, mac: String, startedAt: Date?, lastAt: Date?, snippet: String?, here: Bool, place: String?, versions: [CopyVersionLine]
    public init(id: String, chat: String, provider: String, kind: String, title: String, project: String?, mac: String, startedAt: Date?, lastAt: Date?, snippet: String?, here: Bool, place: String?, versions: [CopyVersionLine]) { self.id = id; self.chat = chat; self.provider = provider; self.kind = kind; self.title = title; self.project = project; self.mac = mac; self.startedAt = startedAt; self.lastAt = lastAt; self.snippet = snippet; self.here = here; self.place = place; self.versions = versions }
}
public struct HistoryFound: Codable, Sendable { public var items: [FoundCopy], complete: Bool, note: String?
    public init(items: [FoundCopy] = [], complete: Bool = true, note: String? = nil) { self.items = items; self.complete = complete; self.note = note } }
public struct CopySearch: Sendable { public var words: String?, provider: String?, mac: String?, day: DateInterval?, limit: Int
    public init(words: String? = nil, provider: String? = nil, mac: String? = nil, day: DateInterval? = nil, limit: Int = 20) { self.words = words; self.provider = provider; self.mac = mac; self.day = day; self.limit = limit } }

public struct HistoryWeek: Codable, Sendable {
    public struct Row: Codable, Sendable, Equatable { public var provider: String, chats: Int, waiting: Int, why: String?
        public init(provider: String, chats: Int, waiting: Int, why: String?) { self.provider = provider; self.chats = chats; self.waiting = waiting; self.why = why } }
    public struct Gap: Codable, Sendable, Equatable { public var from: Date, to: Date?, why: String
        public init(from: Date, to: Date?, why: String) { self.from = from; self.to = to; self.why = why } }
    public struct Change: Codable, Sendable, Equatable { public var at: Date, text: String; public init(at: Date, text: String) { self.at = at; self.text = text } }
    public var from: Date, to: Date, chats: Int, waiting: Int, byProvider: [Row], gap: Gap?, changes: [Change]
    public init(from: Date, to: Date, chats: Int, waiting: Int, byProvider: [Row], gap: Gap?, changes: [Change]) { self.from = from; self.to = to; self.chats = chats; self.waiting = waiting; self.byProvider = byProvider; self.gap = gap; self.changes = changes }
}

/// BackupKit.CopiesEngine. It reads the choices itself, from the set-up fields.
public protocol CopyStatusReading: Sendable {
    /// From what is already known. Never waits for a drive.
    func status() async -> CopiesStatus
}
public protocol CopyService: CopyStatusReading {
    /// Writes a run down before it starts. While one is going, that one is given back: asking twice is one copy.
    func accept(_ why: String) async throws -> CopyJob
    /// One at a time. `why`: schedule, chat, drive, retry or asked. Returns when it has done what it can.
    func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus
    /// Stops after the current part. What has been checked stays.
    func stop() async
    /// The choices were changed. A run that saves whole files goes on by the new ones, from the next file.
    func choicesChanged() async
    /// Ends a run that was accepted and may not start now. `why` is said in the list of runs.
    func withdraw(_ why: String) async
    /// Looks whether the drive is here, for a few seconds at most.
    func look() async -> Bool
    /// Before a folder is chosen: right drive, not inside a working folder, and a test file reads back.
    func check(_ place: StorageRoot) async throws
    /// Use the chosen folder now. Earlier saved chats stay where they are.
    func leave() async throws -> CopiesStatus
    /// To a new folder, never over anything. Returns that folder.
    func restore(_ version: String, to folder: URL) async throws -> URL
    /// `mac`: the folder of another Mac, one that is gone for example. Nil: only what this Mac saved. A person's choice.
    func restore(_ version: String, to folder: URL, mac: String?) async throws -> URL
    /// The same, and what the restored chat lacks.
    func restored(_ version: String, to folder: URL, mac: String?) async throws -> RestoredChat
    /// Whether copies still wait here for a place, or it cannot be found out.
    func waits(for place: String) async -> Bool
    /// Every line of a saved chat, checked, in order.
    func lines(_ version: String, _ line: @escaping @Sendable (Data) -> Void) async throws
    /// A person's own request: what is past its days, now. Returns how many versions went. `deleteExpired(_:)` deletes only when it is still that many.
    func deleteExpired() async throws -> Int
    func deleteExpired(_ count: Int) async throws -> Int
    /// What `deleteExpired` would delete now.
    func expired() async throws -> CopyRemoval
    /// Older versions saved so far that are past this many days already. A new choice leaves them alone.
    func older(than days: Int) async throws -> CopyRemoval
    func week(_ span: DateInterval) async throws -> HistoryWeek
}
/// A saved chat in its new folder. `missing`: what is not in it. tools: what tools returned. pictures. private: details that looked like a login. other: lines or files that could not be read.
public struct RestoredChat: Sendable, Equatable {
    public enum Part: String, Codable, Sendable, CaseIterable { case tools, pictures, `private`, other }
    public var folder: URL, missing: [Part]
    public init(folder: URL, missing: [Part] = []) { self.folder = folder; self.missing = missing }
    /// One sentence, or nil when nothing is missing.
    public var words: String? {
        guard !missing.isEmpty else { return nil }
        let w = missing.map { switch $0 { case .tools: "what tools returned"; case .pictures: "pictures"; case .private: "private details"; case .other: "lines that could not be read" } }
        return "Not in it: " + w.formatted(.list(type: .and).locale(Locale(identifier: "en_GB"))) + "."
    }
}
extension CopyService {
    public func restored(_ version: String, to folder: URL, mac: String?) async throws -> RestoredChat { RestoredChat(folder: try await restore(version, to: folder, mac: mac)) }
    public func restore(_ version: String, to folder: URL, mac: String?) async throws -> URL {
        guard mac == nil else { throw Failure(.notMet, "This helper reads only what this Mac saved. Nothing was restored.") }; return try await restore(version, to: folder)
    }
    public func waits(for place: String) async -> Bool { false }
    public func withdraw(_ why: String) async {}
    public func choicesChanged() async {}
    public func deleteExpired(_ count: Int) async throws -> Int { try await deleteExpired() }
    public func expired() async throws -> CopyRemoval { CopyRemoval(count: 0, bytes: 0) }
    public func older(than days: Int) async throws -> CopyRemoval { CopyRemoval(count: 0, bytes: 0) }
}
/// HistoryKit.HistoryEngine: finding saved chats, also when the original or the drive is away.
public protocol CopyIndexing: Sendable {
    /// Reads chats that are only in the copies. True when nothing is left to read.
    func index(copies: CopyService, deadline: TimeInterval) async -> Bool
    /// `here`: the places that can be read now. `titles`: their names.
    func find(copies: CopySearch, here: Set<String>, titles: [String: String]) async throws -> HistoryFound
}
