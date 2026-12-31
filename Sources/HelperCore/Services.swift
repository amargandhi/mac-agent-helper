import Foundation

// Each kit supplies one actor. Background jobs take only the part they use. The router handles commands.

public protocol UsageReading: Sendable {
    /// Accounts signed in on this Mac plus every account ever seen here (last known). fresh: ask now, but respect back-off.
    func accounts(fresh: Bool) async -> [AccountUsage]
    func allowances(fresh: Bool) async -> [ProviderAllowance]
    /// Figures other Macs read for the same accounts, so one Mac asking is enough.
    func heard(_ macs: [MacSnapshot]) async
    /// Told after each check that asked a provider or changed something, also one that outlasted the question that started it.
    func whenChecked(_ tell: @escaping @Sendable () async -> Void) async
}
public extension UsageReading {
    func allowances(fresh: Bool) async -> [ProviderAllowance] { [] }
}
public protocol UsageService: UsageReading { // UsageKit.UsageEngine
    func importOldReadings() async throws -> [OldReadingCount]
    /// Graph readings from an earlier copy of this helper's own database, only from before this Mac's own readings of each limit.
    func importOldCopy(from path: String) async throws -> OldCopyCount
    func rename(_ accountID: String, to name: String) async throws
}
public extension UsageService {
    func heard(_ macs: [MacSnapshot]) async {}
    func importOldReadings() async throws -> [OldReadingCount] { throw Failure(.failed, OldReadingText.unavailable) }
    func importOldCopy(from path: String) async throws -> OldCopyCount { throw Failure(.failed, OldReadingText.unavailable) }
    func whenChecked(_ tell: @escaping @Sendable () async -> Void) async {} }
/// complete: false when some chats could not be read, so an agent that looks idle, or is not here, may still be working.
public struct AgentScan: Sendable { public var runs: [AgentRun]; public var complete: Bool, work: [AwakeWork]
    public init(runs: [AgentRun], complete: Bool = true, work: [AwakeWork] = []) { self.work = work; self.runs = runs; self.complete = complete } }
public protocol MacService: Sendable {              // MacKit.MacEngine
    func host() async -> HostStats
    /// nil when macOS did not give the list, which is not the same as no agents.
    func agents() async -> AgentScan?
    /// nil when macOS did not give the list, which is not the same as no drives.
    func drives() async -> [DriveInfo]?
    func network() async -> NetworkInfo
    func identity() async -> (model: String, os: String)
    func recentRefusals(minutes: Int) async -> [EventItem]
    func modelCode() async -> String?                 // "Mac16,10"
    /// Agent apps, commands and developer tools with their versions. Cheap to ask: read again only after a change or a day. nil when they could not be read.
    func tools() async -> [ToolVersion]?
    /// The chip, cores, memory and macOS, read from macOS itself. nil: not read.
    func hardware() async -> (chip: String?, cores: Int?, memoryBytes: Int64?, os: String?)?
}
extension MacService { public func modelCode() async -> String? { nil }; public func tools() async -> [ToolVersion]? { nil }; public func hardware() async -> (chip: String?, cores: Int?, memoryBytes: Int64?, os: String?)? { nil } }
public protocol PowerMaintenance: Sendable {
    func status() async -> AwakeStatus
    /// Called about every 15 s: ends expired holds and holds whose process has gone. Returns what ended.
    func tick(agentsBusy: Bool) async -> [Hold]
}
public protocol PowerService: PowerMaintenance { // PowerKit.PowerEngine
    func setMode(_ m: AwakeMode, until: Date?) async throws
    /// `who` is the caller's key, saved with the hold in one step, so there is never one without the other. The same caller asking again for the same reason renews its hold: the answer then has that id.
    /// `agent`: the process that asks. Without a job, the hold ends with it.
    func hold(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date, agent: Int32?) async throws -> Hold
    func holdOwner(_ id: String) async -> String?                          // the key of whoever took it. nil: no such hold
    func release(_ id: String) async throws -> Hold
}
public protocol StorageMaintenance: Sendable {
    func status() async -> StorageStatus
    /// Called about every 20 s: notices a missing drive, points tools at a local stand-in, and merges it back later.
    func tick() async -> [EventItem]
}
public protocol StorageService: StorageMaintenance { // StorageKit.StorageEngine
    func addRoot(_ r: StorageRoot) async throws -> StorageRoot
    func removeRoot(_ id: String) async throws
    /// Dry run: what would be copied, space needed, files open now, and any reason not to.
    func plan(store: String, to rootID: String?) async throws -> StorePlan
    /// Copy, verify, switch. Keeps the original aside. rootID nil moves back to the original place.
    func move(store: String, to rootID: String?, progress: @escaping @Sendable (StoreStatus) -> Void) async throws -> StoreStatus
    /// Owner only. Deletes the set-aside original at `path`, the one the owner was shown, after checking again that every file in it is in the new place.
    /// If another one is next by then, nothing is deleted: one yes is for one original.
    func deleteKeptOriginal(store: String, path: String) async throws -> Int64
}
public struct StorePlan: Codable, Sendable { public var store: String; public var from: String; public var to: String; public var bytes: Int64; public var files: Int; public var freeAtTarget: Int64; public var openFiles: Int; public var blockers: [String]; public var warnings: [String]
    public init(store: String, from: String, to: String, bytes: Int64, files: Int, freeAtTarget: Int64, openFiles: Int, blockers: [String], warnings: [String]) { self.store = store; self.from = from; self.to = to; self.bytes = bytes; self.files = files; self.freeAtTarget = freeAtTarget; self.openFiles = openFiles; self.blockers = blockers; self.warnings = warnings } }
/// Receipt time belongs to the Mac doing the asking, before waiting for the rest of the fleet.
public struct PeerArrival: Sendable {
    public let mac: MacSnapshot, at: Date
    public init(_ mac: MacSnapshot, at: Date = Date()) { self.mac = mac; self.at = at }
}
public protocol PeerMonitoring: Sendable {
    func moved() async                             // forget every route once
    /// Tailscale on this Mac. Read again at most once a minute, or at once with `fresh`. nil: this service cannot tell.
    func tailnet(fresh: Bool) async -> Tailnet?
    func tell(_ w: LifeWord, within seconds: Double) async -> Set<String>   // ids of the Macs that took it
    func rest(_ id: String, _ resting: Bool) async  // leave it alone for 15 minutes, or ask again at once
    func status() async -> SyncStatus
    /// Newest snapshot per peer: asks live, falls back to the last one kept, marked last_known.
    func snapshots(live: Bool, deadline: TimeInterval) async -> [MacSnapshot]
    /// Scheduled round. A fast Mac can answer before a slower one finishes. Skipped peers keep their original reply time.
    func round(excluding: Set<PeerSpec>, deadline: TimeInterval, early: @escaping @Sendable (PeerArrival) async -> Void) async -> [PeerArrival]
    /// One Mac, asked at this moment whatever was heard of it before. When it does not answer, its last reading with why.
    func snapshot(of id: String, deadline: TimeInterval) async -> MacSnapshot?
}
public extension PeerMonitoring {
    func round(excluding: Set<PeerSpec>, deadline: TimeInterval, early: @escaping @Sendable (PeerArrival) async -> Void) async -> [PeerArrival] {
        await snapshots(live: true, deadline: deadline).map { PeerArrival($0) }
    }
}
public protocol SyncService: PeerMonitoring { // SyncKit.SyncEngine
    func addPeer(_ p: PeerSpec, _ how: PeerAdd) async throws -> PeerCheck       // checks which Mac answers first
    func removePeer(_ id: String) async throws
    /// Puts a whole list in place at once and asks no Mac. A reading of one that is no longer there stays until `forgetRemoved`, so this can be taken back.
    func replacePeers(_ list: [PeerSpec]) async throws
    func settling(_ change: String, _ on: Bool) async                                // on: choices about Macs and chats are being saved, and may still be taken back. No sync reads them until it is off
    func forgetRemoved() async throws
    /// Runs one MacAgentHelper verb on another Mac.
    func call(peer: String, verb: String, args: [String: JSONValue], caller: Caller, timeout: TimeInterval) async throws -> Answer
    /// Whether the owner turned on sharing chats on this Mac. Which Macs they chose is `PeerSpec.syncChats`, see `ChatConsent`.
    func copiesChats() async -> Bool
    /// Only after a yes from a person. Off is told to the other Macs at once.
    func setCopiesChats(_ on: Bool) async throws
    /// Live, peer-only permission for this Mac's chat folders. A saved reading cannot authorise copying.
    func chatPermission(_ args: [String: JSONValue]) async throws -> JSONValue
    /// Live, for `agentbar peer-gate` on this Mac only: the chat folders it may pass on to the Mac named by `mac`. Throws when none.
    func gateShares(_ args: [String: JSONValue]) async throws -> JSONValue
    /// force: every reachable Mac now, full check, no waiting for the schedule. Throws only if nothing could start.
    func sync(force: Bool, progress: @escaping @Sendable (String) -> Void) async throws -> SyncStatus
    /// Another Mac waits for this one to sync. It gets its answer even where sync is off.
    func isAskedToSync() async -> Bool
    func discover() async -> [PeerSpec]                           // ssh config, Bonjour
}
extension SyncService { public func snapshot(of id: String, deadline: TimeInterval) async -> MacSnapshot? { await snapshots(live: true, deadline: deadline).first { $0.id == id } } }
extension SyncService {
    public func copiesChats() async -> Bool { false }
    public func setCopiesChats(_ on: Bool) async throws { if on { throw Failure(.notMet, "Chat sharing is unavailable. Nothing was changed.") } }
    public func chatPermission(_ args: [String: JSONValue]) async throws -> JSONValue {
        throw Failure(.notMet, "Chat sharing is unavailable.")
    }
    public func gateShares(_ args: [String: JSONValue]) async throws -> JSONValue {
        throw Failure(.notMet, "Chat sharing is unavailable.")
    }
    public func isAskedToSync() async -> Bool { false }
    public func moved() async {}
    public func tell(_ w: LifeWord, within seconds: Double) async -> Set<String> { [] }
    public func rest(_ id: String, _ resting: Bool) async {}
}
extension SyncService { public func addPeer(_ p: PeerSpec) async throws -> PeerSpec { try await addPeer(p, PeerAdd(chats: p.syncChats)).peer } }
public extension SyncService { func tailnet(fresh: Bool) async -> Tailnet? { nil } }
public protocol BackupReading: Sendable {
    func status() async -> BackupStatus
}
public protocol BackupService: BackupReading { // BackupKit.BackupEngine
    func backup(progress: @escaping @Sendable (String) -> Void) async throws -> BackupStatus
    /// Copies one saved chat out to a new folder. Never writes over anything.
    func restore(_ id: String, to folder: URL) async throws -> URL
    /// `mac`: another Mac's folder, named by a person. Nil: only this Mac's own.
    func restore(_ id: String, to folder: URL, mac: String?) async throws -> URL
}
extension BackupService {
    public func restore(_ id: String, to folder: URL, mac: String?) async throws -> URL { guard mac == nil else { throw Failure(.notMet, "This helper reads only what this Mac saved. Nothing was restored.") }; return try await restore(id, to: folder) }
}
public protocol HistoryIndexing: Sendable {
    func index(deadline: TimeInterval) async -> Int               // incremental; returns runs changed
}
public protocol HistoryService: HistoryIndexing { // HistoryKit.HistoryEngine
    func search(_ q: String, limit: Int) async throws -> [SearchHit]
    func runs(from: Date, limit: Int) async throws -> [RunRecord]
    func claim(run: String, outcome: String, text: String) async throws
    func week(ending: Date) async throws -> WeekReview
}
public protocol ProxyReading: Sendable {
    func status(check: Bool) async -> ProxyStatus
}
public protocol ProxyService: ProxyReading { // ProxyKit.ProxyEngine
    /// The change is made to the settings as they are when its turn comes. Never takes a secret; names one already added.
    func configure(_ change: @escaping @Sendable (inout ProxyConfig) throws -> Void) async throws -> ProxyStatus
    func importSecret(from file: URL) async throws -> String      // owner only, from the command line: the helper opens the file itself
    /// Owner only, from the app: the bytes of the file the person chose. macOS gives that choice to the app, not to the helper. `kind`: the extension of its name.
    func importSecret(_ data: Data, kind: String) async throws -> String
    func set(on: Bool) async throws -> ProxyStatus
    /// A yes or no for apps and websites. `browsers` are the ones found here.
    func choose(_ change: VPNChange) async throws -> ProxyStatus
    /// Every app found on this Mac, each with its yes or no. `all`: also the ones that are neither an AI app nor a browser.
    func choices(all: Bool) async -> VPNChoices
    /// Looks which way each chosen app and website leaves this Mac, and that the rest goes direct.
    func test() async -> VPNTest
    /// Reads the file, keeps its key, and tries its server once, without sending any app that way.
    func tryFile(_ name: String) async -> VPNFileCheck
    /// macOS asks for an administrator, once, so that browsers ask us about the chosen websites. `false`: puts the old setting back.
    func allowSites(_ yes: Bool) async throws -> ProxyStatus
}
public extension ProxyService {
    func importSecret(_ data: Data, kind: String) async throws -> String { throw Failure(.usage, "That file could not be opened. Nothing was added.", fix: "Choose the .conf file from your VPN provider.") }
    func choose(_ change: VPNChange) async throws -> ProxyStatus { try await configure { change.apply(to: &$0, browsers: []) } }
    func choices(all: Bool) async -> VPNChoices { VPNChoices(active: false, apps: [], sites: [], setting: .off, more: 0) }
    func test() async -> VPNTest { VPNTest(ok: false, rows: [], here: nil, vpn: nil) }
    func tryFile(_ name: String) async -> VPNFileCheck { VPNFileCheck(name: name, file: .init(provider: "WireGuard", code: nil), answer: .unchecked, exit: nil, text: "The file was not tried.") }
    func allowSites(_ yes: Bool) async throws -> ProxyStatus { await status(check: false) }
}
/// Owner acts an agent may pass on with the owner's own words. Each one is logged with those words.
/// Deleting an original, importing keys are never on this list.
public enum OwnerWords {
    public static func mayRelay(_ verb: String, _ args: [String: JSONValue]) -> Bool {
        guard let said = args["owner_said"]?.string, !Text.safe(said).isEmpty else { return false }
        if ["storage-move", "storage-root-add", "peer-add", "peer-discover", "install", "review-answer", "link-remove", "link-readd"].contains(verb) { return true }
        if verb == "mailbox" { return args["action"]?.string == "on" }
        return verb == "set" && Set(args.keys).subtracting(["owner_said", "require_live", "request_id", "timeout_s"]) == ["libraryRootID"]
    }
}
public struct Services: Sendable {
    public var usage: UsageService, mac: MacService, power: PowerService, storage: StorageService, sync: SyncService, backup: BackupService, history: HistoryService, proxy: ProxyService
    public var copies: CopyService?         // BackupKit.CopiesEngine: copies of agent history
    public var records: RecordsService?     // HelperServer.RecordsStore: clears what this app noted itself
    public var mailbox: MailboxService? = nil    // SyncKit.Mailbox: sealed notes in iCloud Drive
    public var carry: CarryService?         // BackupKit.CarryEngine: copies on their way home through another Mac
    public var shared: SharedChatSearching? = nil        // HistoryKit.SharedSearch: chats of a Mac that does not answer, in their shared copy
    public var link: LinkService?           // LinkKit.LinkEngine: linking Macs through iCloud. nil: an older set of services, or tests that leave it out
    public init(usage: UsageService, mac: MacService, power: PowerService, storage: StorageService, sync: SyncService, backup: BackupService, history: HistoryService, proxy: ProxyService, copies: CopyService? = nil, mailbox: MailboxService? = nil, carry: CarryService? = nil, link: LinkService? = nil) { self.copies = copies; self.mailbox = mailbox; self.carry = carry; self.link = link; self.usage = usage; self.mac = mac; self.power = power; self.storage = storage; self.sync = sync; self.backup = backup; self.history = history; self.proxy = proxy }
}
