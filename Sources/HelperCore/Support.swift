import Foundation
import CryptoKit
import SQLite3
import Synchronization

public enum Paths {
    /// AGENTHELPER_HOME moves everything, for tests and for a second copy.
    public static var base: URL { Endpoint.standard.home }
    public static var socket: URL { Endpoint(home: base).socket }
    public static var facts: URL { base.appending(path: "facts.json") }      // FleetSnapshot, for sandboxed readers. No emails, no agent text.
    public static var config: URL { base.appending(path: "config.json") }
    public static var database: URL { base.appending(path: "helper.sqlite") }
    public static var secrets: URL { base.appending(path: "secrets") }       // 0700 folder, 0600 files, never readable through any verb
    public static var logs: URL { base.appending(path: "logs") }
    public static func prepare() throws { for u in [base, secrets, logs] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } }
}

public struct ProxyConfig: Codable, Sendable, Equatable {
    public var kind: String               // none, wireguard, socks5, http, ssh
    public var title: String; public var endpoint: String?   // host:port, or a peer id for ssh
    public var secretFile: String?        // name inside Paths.secrets
    public var domains: [String]; public var blockIfDown: Bool; public var enabled: Bool; public var localPort: Int
    public var by: String? = nil          // chosen, apps or vendors. nil: apps, unless it was set up before there was a choice
    public var apps: [String]? = nil      // VPNApp ids, when by is apps
    public var through: [String]? = nil   // when by is chosen: apps that go through the VPN. VPNApp ids, or the bundle id of another app
    public var without: [String]? = nil   // when by is chosen: browsers that go direct, though `web` has sites
    public var web: [String]? = nil       // when by is chosen: websites that go through the VPN in browsers
    public var fileFrom: String? = nil    // the country the VPN file is for, as its server's name says. Two letters
    /// When by is chosen: the providers (VPNVendor ids) whose sites go through the VPN, from every chosen app. nil: from 1.0.0, when each chosen app took its own providers.
    public var providers: [String]? = nil
    /// The providers that go through, by destination. Settings from 1.0.0 have no list, and get the providers of the apps they chose, so that nothing changes for them: "Claude only" is Anthropic.
    public var chosenProviders: [VPNVendor] {
        if let p = providers { return VPNVendor.allCases.filter { p.contains($0.id) } }
        let apps = (through ?? []).compactMap(VPNApp.init); return VPNVendor.allCases.filter { v in apps.contains { $0.vendors.contains(v) } }
    }
    /// Each app and each website has its own yes or no.
    public var isChosen: Bool { by == "chosen" }
    public var routesByApp: Bool { by.map { $0 == "apps" } ?? (kind == "none") }
    public init(kind: String = "none", title: String = "", endpoint: String? = nil, secretFile: String? = nil, domains: [String] = VPNVendor.openai.sites + VPNVendor.anthropic.sites, blockIfDown: Bool = true, enabled: Bool = false, localPort: Int = 48731) { self.kind = kind; self.title = title; self.endpoint = endpoint; self.secretFile = secretFile; self.domains = domains; self.blockIfDown = blockIfDown; self.enabled = enabled; self.localPort = localPort }
}
public struct Config: Codable, Sendable {
    public var macID: String; public var macTitle: String
    public var peers: [PeerSpec] = []
    public var accountNames: [String: String] = [:]          // account id -> owner's name
    public var driveLabels: [String: DriveLabel] = [:]
    public var defaultKeepFreeGB: Double = 5
    public var roots: [StorageRoot] = []
    public var storeRoots: [String: String] = [:]            // store id -> root id; missing = original place
    public var extraClaudeConfigDirs: [String] = []          // more signed-in Claude accounts
    public var folderNames: [String: FolderNames]?           // what each of those is saved under, so it never changes. See `claudeFolders`
    public var libraryRootID: String?                        // root that holds synced chats and backups
    public var syncEnabled = true; public var syncMinutes = 5
    public var backupEnabled = true; public var backupHours = 6
    public var awakeMode: AwakeMode = .auto; public var awakeUntil: Date?
    public var awake: AwakeKept?                             // rules and limits. nil: nothing was ever changed
    public var proxy = ProxyConfig()
    public var refreshSeconds: [String: Int]?
    public var usageMinutes = 15; public var notify = false; public var setupDone = false
    public var startedNew: Bool?                             // this file was made new by a version that has levels for agents. nil: it is from before
    public var terminal: String?                             // where accounts open: a word from Terminals, nil = the one used most
    public var notifyTarget: String?                         // "local", or another installation. nil with `notify` on: local
    public var notifySound: Bool?                            // nil: off
    public var notifyKinds: [String: Bool]?                  // NoticeKind -> its switch, only those somebody chose
    public var notifyLong: Int?                              // minutes a job has to last to be told of. nil: NoticeChoice.long
    public var statusPages: Bool?                            // read a provider's public status page when it is asked for. nil: yes
    public var hiddenProviders: [String]?                    // accounts.shown, kept as what is NOT shown so a new provider shows by itself. nil: every one shown. Readings and history go on either way
    public var readsTemperature: Bool?                       // the menu bar shows the temperature, so every ordinary look reads it. nil: only while Stats is open
    public var updates: UpdateChoices?                       // nil: look once a day, install nothing by itself, and agents ask
    public var linkOn = true                                 // macs.icloud: link Macs through iCloud cards (Link.swift). On unless turned off
    public var linkExtraNames: [String] = []                 // macs.extra_names: more names this Mac is reached by, such as a VPN name. LinkKit puts them in its card
    public struct DriveLabel: Codable, Sendable, Equatable { public var label: String; public var purpose: String?; public var keepFreeGB: Double?; public var by: String; public var at: Date
        public init(label: String, purpose: String?, keepFreeGB: Double?, by: String, at: Date = Date()) { self.label = label; self.purpose = purpose; self.keepFreeGB = keepFreeGB; self.by = by; self.at = at } }
    public init(macID: String, macTitle: String) { self.macID = macID; self.macTitle = macTitle }
}
extension Config {
    /// What a saved file holds that this version does not know. It is written back as it was, so going back a version loses nothing.
    fileprivate struct Unknown { var top: [String: JSONValue] = [:], proxy: [String: JSONValue] = [:] }
    /// A setting the file does not have yet gets its first value. One that is there but wrong is refused, and so is a file without this Mac's id.
    fileprivate static func read(_ d: Data) throws -> (Config, Unknown) {
        do {
            guard case .object(var o) = try Wire.decoder().decode(JSONValue.self, from: d), case .object(let first) = Wire.value(Config(macID: "", macTitle: "")) else { throw Failure(.failed, "") }
            var new = Unknown(top: o.filter { CodingKeys(stringValue: $0.key) == nil })
            if case .object(let p)? = o["proxy"], case .object(let f)? = first["proxy"] { new.proxy = ProxyConfig.unknown(p); o["proxy"] = .object(f.merging(p) { $1 }) }
            for (k, v) in first where o[k] == nil && k != "macID" && k != "macTitle" { o[k] = v }
            var c = try Wire.decode(Config.self, from: .object(o))
            guard c.peers.allSatisfy({ !$0.hosts.isEmpty && !$0.hosts.contains("") }) else { throw Failure(.failed, "") }
            c.defaultKeepFreeGB = c.defaultKeepFreeGB.within(keepFree); for k in c.driveLabels.keys { c.driveLabels[k]!.keepFreeGB = c.driveLabels[k]!.keepFreeGB?.within(keepFree) }
            c.nameFolders(); return (c, new)
        } catch { throw Failure(.failed, "The settings file is damaged, so it was not used and not changed. Repair config.json in the Mac Agent Helper folder, or move it away to start again.") }
    }
    fileprivate func bytes(_ u: Unknown) throws -> Data {
        guard keepFreeFits else { throw Failure(.usage, "The space to keep free must be from 0 to 100,000 GB. Nothing was changed.") }
        let plain = try Wire.encoder(pretty: true).encode(self)
        guard !u.top.isEmpty || !u.proxy.isEmpty, case .object(var o) = Wire.value(self) else { return plain }
        if case .object(let p)? = o["proxy"] { o["proxy"] = .object(p.merging(u.proxy) { a, _ in a }) }
        return try Wire.encoder(pretty: true).encode(JSONValue.object(o.merging(u.top) { a, _ in a }))
    }
    /// GB. More would not fit in the count of bytes, and would stop the helper.
    public static let keepFree = 0.0...100_000.0
    var keepFreeFits: Bool { ([defaultKeepFreeGB] + driveLabels.values.compactMap(\.keepFreeGB)).allSatisfy { $0.isFinite && Self.keepFree.contains($0) } }
    /// The name other Macs and the backup folder know this Mac by. It never changes, so it is saved at once. A title with no Latin letters gives a made-up one.
    static func newID(_ title: String) -> String { let s = Text.slug(title); return (1...40).contains(s.utf8.count) ? s : "mac-" + UUID().uuidString.prefix(8).lowercased() }
}
private extension ProxyConfig { static func unknown(_ o: [String: JSONValue]) -> [String: JSONValue] { o.filter { CodingKeys(stringValue: $0.key) == nil } } }
private extension Double { func within(_ r: ClosedRange<Double>) -> Double { min(max(self, r.lowerBound), r.upperBound) } }

/// The only writer of config.json. Atomic, 0600.
public actor ConfigStore {
    public private(set) var value: Config; let url: URL
    private let unknown: Config.Unknown; private var saved: Data      // exactly what the file holds, as far as we know
    /// A saved copy can predate a refusal. Explicit values also take priority over config.later.json.
    public static func recoveredSettings(_ data: Data) throws -> Data {
        let (old, unknown) = try Config.read(data)
        var recovered = old
        recovered.updates = UpdateChoices(check: false, auto: false, agents: false)
        recovered.syncEnabled = false
        for i in recovered.peers.indices { recovered.peers[i].syncChats = false }
        recovered.notify = false
        return try recovered.bytes(unknown)
    }
    /// New settings only when there is certainly no file. One that is damaged or cannot be read just now throws, or the next save would wipe it.
    public init(url: URL = Paths.config, title: String? = nil, read: (URL) throws -> Data = { try Data(contentsOf: $0) }) throws {
        self.url = url; let d: Data
        do { d = try read(url) } catch {
            var st = stat(); guard (error as? CocoaError)?.code == .fileReadNoSuchFile, lstat(url.path, &st) == -1, errno == ENOENT else { throw Failure(.failed, "The settings could not be read, so nothing was changed. Check that this account may read config.json in the Mac Agent Helper folder.") }
            let n = title ?? Host.current().localizedName ?? "This Mac"; var c = Config(macID: Config.newID(n), macTitle: n)
            c.syncEnabled = false; c.backupEnabled = false; c.notify = false; c.startedNew = true      // a new Mac copies nothing and says nothing until somebody chooses it. A file from before keeps what it had
            value = c; unknown = .init(); saved = try LaterSettings.save(c.bytes(.init()), to: url, over: nil); return
        }
        // The version before kept no place for the newer settings, so when it has saved the file they are put back from beside it.
        var (c, u) = try Config.read(d), back = false
        if let whole = LaterSettings.putBack(in: d, of: url), let r = try? Config.read(whole) { (c, u) = r; back = true }
        let lost = c.macID.isEmpty; if lost { c.macID = Config.newID(c.macTitle) }
        value = c; unknown = u; saved = lost || back ? try LaterSettings.save(c.bytes(u), to: url, over: d) : d
    }
    /// Check inside `f` whatever must still be true when it is saved: other requests run while a caller waits. Throwing saves nothing.
    @discardableResult public func update(_ f: @Sendable (inout Config) throws -> Void) throws -> Config { try edit(f); return value }
    /// The same, for a caller that needs what it read or decided inside `f`.
    @discardableResult public func edit<T: Sendable>(_ f: @Sendable (inout Config) throws -> T) throws -> T {
        var v = value; let out = try f(&v); v.nameFolders(); let d = try v.bytes(unknown)
        if d == saved { value = v; return out }
        do { _ = try LaterSettings.save(d, to: url, over: saved) } catch is WholeFile.Changed {
            throw Failure(.failed, "The settings file was changed outside the app. It was kept, and nothing was saved.", fix: "Restart the helper so it reads that file: launchctl kickstart -k gui/$(id -u)/com.agenthelper.helper")
        } catch { throw Failure(.failed, "The settings could not be saved.", fix: "Check the space on this Mac.") }
        value = v; saved = d; return out
    }
}
public enum Text {
    public static func slug(_ s: String) -> String { String(s.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }).split(separator: "-").joined(separator: "-") }
    /// Outside text (drive names, reasons): one line, no control or direction characters, 80 characters at most.
    public static func safe(_ s: String, max: Int = 80) -> String {
        if isSafe(s, max) { return s }
        let one = String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) ? " " : $0 }))
        return String(one.split(separator: " ").joined(separator: " ").prefix(max))
    }
    /// Nearly every name is short, in plain letters and with single spaces between its words. Such a text is already what `safe` would make of it.
    private static func isSafe(_ s: String, _ max: Int) -> Bool {
        let u = s.utf8; guard u.count <= max else { return false }; var before: UInt8 = 32
        for c in u { guard c >= 32, c < 127, c != 32 || before != 32 else { return false }; before = c }
        return before != 32 || u.isEmpty
    }
    /// "12.5" GB in bytes, counted in its digits: a fraction of a byte rounds up. nil when it is no such number, or too large to count.
    public static func gigabytes(_ s: String) -> Int64? {
        let p = s.split(separator: ".", omittingEmptySubsequences: false); guard (1...2).contains(p.count), s.utf8.contains(where: { $0 != 46 }), s.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }), let whole = p[0].isEmpty ? 0 : Int64(p[0]) else { return nil }
        let after = p.count == 2 ? p[1] : "", nine = Int64((after.prefix(9) + "000000000").prefix(9)) ?? 0, (a, over) = whole.multipliedReportingOverflow(by: 1_000_000_000)
        let (b, more) = a.addingReportingOverflow(nine + (after.dropFirst(9).contains { $0 != "0" } ? 1 : 0)); return over || more ? nil : b
    }
    public static func shortHash(_ s: String) -> String { SHA256.hash(data: Data(s.lowercased().utf8)).prefix(5).map { String(format: "%02x", $0) }.joined() }
    /// Memory, counted as macOS does: 32 GB is 32 x 1024 x 1024 x 1024 bytes. Never for a drive.
    public static func memory(_ b: Int64) -> String { let g = Double(b) / 1_073_741_824; return g < 1 ? "\(b / 1_048_576) MB" : g == g.rounded() ? "\(Int(g)) GB" : String(format: "%.1f GB", g) }
    public static func bytes(_ b: Int64) -> String { let g = Double(b) / 1e9; return abs(g) >= 1000 ? String(format: "%.1f TB", g / 1000) : abs(g) >= 10 ? "\(Int(g.rounded())) GB" : abs(g) >= 1 ? String(format: "%.1f GB", g) : "\(b / 1_000_000) MB" }
    public static func age(_ s: TimeInterval) -> String { s < 90 ? "just now" : s < 5400 ? "\(Int(s / 60)) min ago" : s < 172800 ? "\(Int(s / 3600)) h ago" : "\(Int(s / 86400)) days ago" }
}

/// A small file that this program makes anew again and again, such as facts.json. The caller renames it into place, so a reader has the old one or the new one.
public enum PlainFile {
    /// `FileManager.createFile` makes a folder for each file, has the drive write at once and takes the folder away again. That is too much for what is written every minute and,
    /// after a power cut, is made anew by the next beat.
    public static func write(_ d: Data, to path: String, mode: mode_t = 0o600) throws {
        let f = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode); guard f >= 0 else { throw wrong() }; defer { close(f) }
        guard fchmod(f, mode) == 0 else { throw wrong() }
        try d.withUnsafeBytes { b in
            var at = 0
            while at < b.count { let n = Darwin.write(f, b.baseAddress! + at, b.count - at); if n > 0 { at += n } else if n == 0 || errno != EINTR { throw wrong() } }
        }
    }
    private static func wrong() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
public struct ShellResult: Sendable { public var status: Int32; public var out: String; public var err: String; public var timedOut: Bool; public var ok: Bool { status == 0 && !timedOut } }
public enum Shell {
    /// Short, read-only requests may put a single budget on every command, including nested SSH probes.
    @TaskLocal public static var deadline: ContinuousClock.Instant?
    /// Only for a question that changes nothing: when whoever asked has gone, its program is stopped, or never started.
    @TaskLocal public static var endsWithCaller = false
    public static func remaining(_ timeout: TimeInterval) -> TimeInterval {
        guard let deadline else { return timeout }
        if Task.isCancelled { return 0 }
        let left = (deadline - ContinuousClock.now).components
        return max(0, min(timeout, Double(left.seconds) + Double(left.attoseconds) / 1e18))
    }
    private final class Active: Sendable { let child = Mutex<Child?>(nil) }
    /// Never goes through a shell. Drains both pipes. Kills the process at the deadline.
    /// A child that exits before reading its input must not take this process with it.
    private static let quietPipes: Void = { signal(SIGPIPE, SIG_IGN) }()
    public static func run(_ tool: String, _ args: [String], input: String? = nil, env: [String: String]? = nil, cwd: String? = nil, timeout: TimeInterval = 20, most: Int = 256_000_000) async -> ShellResult {
        _ = quietPipes
        let isQuiet = ChildRank.isQuiet, active = deadline == nil && !endsWithCaller ? nil : Active(), over = ShellResult(status: 1, out: "", err: "", timedOut: true)
        if active == nil { await room.enter() } else if await !room.enterUnlessCancelled() { return over }
        defer { room.leave() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; ChildRank.set(p, isQuiet: isQuiet)
                var e = ProcessInfo.processInfo.environment; let home = NSHomeDirectory()
                e["PATH"] = "/opt/homebrew/bin:\(home)/.local/bin:\(home)/.npm-global/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"; for (k, v) in env ?? [:] { e[k] = v }
                if p.executableURL?.lastPathComponent == "ssh" || tool == "/usr/bin/curl" { e["AGENTHELPER_CHILD"] = nil; p.environment = e } else { p.environment = Orphans.with(e) }
                if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
                let child = Child(p, most: most) { c.resume(returning: $0) }
                let data = input.map { Data($0.utf8) }
                if let active {
                    active.child.withLock { slot in
                        if Task.isCancelled { return c.resume(returning: over) }
                        slot = child
                        child.start(data, timeout: remaining(timeout), deadline: deadline)
                    }
                } else { child.start(data, timeout: timeout) }
            }
        } onCancel: { active?.child.withLock { $0?.cancelRead() } }
    }
    /// At most this many programs at once. Others wait their turn without holding a thread, and their own time limit starts when they do.
    static let room = Turns(24)
    public static func find(_ name: String) -> String? { let h = NSHomeDirectory(); return ["\(h)/.local/bin", "/opt/homebrew/bin", "\(h)/.npm-global/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) } }
}

/// Small SQLite wrapper. WAL, busy timeout, one connection per actor.
public actor Database {
    private var db: OpaquePointer?
    private struct Main { weak var db: Database? }
    private static let main = Mutex(Main())
    public static var mainConnection: Database? { main.withLock { $0.db } }
    public struct SQLError: Error, CustomStringConvertible { public var description: String; public var code: Int32 = 0; public init(description: String, code: Int32 = 0) { self.description = description; self.code = code } }      // `code` is SQLite's own: full, busy and a failing disk are not the same trouble
    public nonisolated let damage: DatabaseDamage
    public nonisolated let saving = SaveHealth()

    private static func failure(_ db: OpaquePointer?, _ damage: DatabaseDamage, _ description: String) -> SQLError {
        let code = sqlite3_extended_errcode(db)
        if code & 0xff == SQLITE_CORRUPT || code & 0xff == SQLITE_NOTADB { damage.found(code) }
        return SQLError(description: description, code: code)
    }
    public enum Value: Sendable { case text(String), real(Double), int(Int64), blob(Data), null
        public var string: String? { if case .text(let s) = self { s } else { nil } }
        public var double: Double? { switch self { case .real(let d): d; case .int(let i): Double(i); default: nil } }
        public var int: Int64? { if case .int(let i) = self { i } else { nil } } }
    public init(path: String) throws {
        damage = DatabaseDamage()
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw Self.failure(db, damage, "Cannot open \(path)") }
        sqlite3_busy_timeout(db, 5000)          // before anything else: whoever holds the file at this moment is waited for
        guard SearchText.register(db) else { throw Self.failure(db, damage, "Cannot prepare the search of \(path)") }
        for s in ["PRAGMA journal_mode=WAL", "PRAGMA synchronous=NORMAL"] + Database.calmer + ["PRAGMA secure_delete=FAST"] + [Database.base] { guard sqlite3_exec(db, s, nil, nil, nil) == SQLITE_OK else { throw Self.failure(db, damage, String(cString: sqlite3_errmsg(db))) } }
        if path != ":memory:" { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        if path == Paths.database.path { Self.main.withLock { $0.db = self } }
    }
    deinit { for x in reusable.values { sqlite3_finalize(x) }; sqlite3_close_v2(db) }
    /// Changed pages go from the side file into the database every 32 MB instead of every 4: a page that changes again and again is then moved once.
    /// The side file is cut back to 64 MB.
    static let calmer = ["PRAGMA wal_autocheckpoint=8000", "PRAGMA journal_size_limit=67108864"]
    public func shrink() { if let db { forget(); sqlite3_db_release_memory(db) } }
    /// Shared tables. A kit may create its own tables too, prefixed with its own name.
    static let base = """
    CREATE TABLE IF NOT EXISTS sample(at REAL NOT NULL, series TEXT NOT NULL, value REAL, src TEXT NOT NULL DEFAULT '');
    CREATE INDEX IF NOT EXISTS sample_i ON sample(series, at);
    CREATE TABLE IF NOT EXISTS event(id TEXT PRIMARY KEY, at REAL NOT NULL, mac TEXT NOT NULL, kind TEXT NOT NULL, text TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS event_i ON event(at);
    CREATE TABLE IF NOT EXISTS event_said(id TEXT PRIMARY KEY, said TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT NOT NULL);
    """
    @discardableResult public func run(_ sql: String, _ a: [Value] = []) throws -> [[String: Value]] {
        let words = Words(text: sql); var s = reusable[words], keep = false; let kept = s != nil
        if s == nil { guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { throw Self.failure(db, damage, String(cString: sqlite3_errmsg(db)) + " in " + sql) }; prepared += 1 }
        defer { if !keep { sqlite3_finalize(s); if kept { reusable[words] = nil } } }; let T = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, v) in a.enumerated() {
            let n = Int32(i + 1), rc = switch v { case .text(let t): sqlite3_bind_text(s, n, t, -1, T); case .real(let d): sqlite3_bind_double(s, n, d); case .int(let x): sqlite3_bind_int64(s, n, x); case .null: sqlite3_bind_null(s, n); case .blob(let d): d.withUnsafeBytes { sqlite3_bind_blob(s, n, $0.baseAddress, Int32(d.count), T) } }
            guard rc == SQLITE_OK else { throw Self.failure(db, damage, String(cString: sqlite3_errmsg(db)) + " in " + sql) }
        }
        // A read ends with whoever asked for it: at the deadline, or when the caller has gone. Nothing that writes is ever cut short, nor a read among writes.
        let mayEnd = sqlite3_column_count(s) > 0 && sqlite3_stmt_readonly(s) != 0 && sqlite3_txn_state(db, nil) != SQLITE_TXN_WRITE
        if mayEnd { try Task.checkCancellation(); sqlite3_progress_handler(db, 20_000, { _ in Task.isCancelled ? 1 : 0 }, nil) }
        defer { if mayEnd { sqlite3_progress_handler(db, 0, nil, nil) } }
        var rows: [[String: Value]] = [], names: [String] = []       // the columns have the same names in every row
        while true { let rc = sqlite3_step(s); if rc == SQLITE_DONE { break }; if rc == SQLITE_INTERRUPT { throw CancellationError() }; guard rc == SQLITE_ROW else { throw Self.failure(db, damage, String(cString: sqlite3_errmsg(db))) }
            if rows.isEmpty { names = (0..<sqlite3_column_count(s)).map { String(cString: sqlite3_column_name(s, $0)) } }
            var r = [String: Value](minimumCapacity: names.count); for (i, k) in names.enumerated() { let c = Int32(i); switch sqlite3_column_type(s, c) { case SQLITE_INTEGER: r[k] = .int(sqlite3_column_int64(s, c)); case SQLITE_FLOAT: r[k] = .real(sqlite3_column_double(s, c)); case SQLITE_TEXT: r[k] = .text(String(cString: sqlite3_column_text(s, c))); case SQLITE_BLOB: r[k] = .blob(sqlite3_column_blob(s, c).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(s, c))) } ?? Data()); default: r[k] = .null } }; rows.append(r) }
        visits?.add(s)
        if kept || batching && reusable.count < 64, sqlite3_reset(s) == SQLITE_OK, sqlite3_clear_bindings(s) == SQLITE_OK { if !kept { reusable[words] = s }; keep = true }
        return rows
    }
    /// The same, and how many rows of its table a statement that writes has added, changed or removed. RETURNING would say it too, but
    /// SQLite makes a table of its own for that answer every time.
    @discardableResult public func changes(_ sql: String, _ a: [Value] = []) throws -> Int { try run(sql, a); return Int(sqlite3_changes(db)) }
    /// Inside a transaction the same words use one statement again, and so does the next transaction: a new line in a chat is saved by some
    /// twenty statements, and making them took longer than running them. An error ends the one it was in. More than 48 are not kept for later.
    /// They are found by their length: nearly all have one of their own, and reading a page of words for every row takes longer than the row.
    private struct Words: Hashable { let text: String; func hash(into h: inout Hasher) { h.combine(text.utf8.count) } }
    private var reusable: [Words: OpaquePointer] = [:], batching = false
    private(set) var prepared = 0
    private var visits: StatementVisits?
    /// For tests: says which rows the statements from now on look at.
    package func watch(_ v: StatementVisits?) { visits = v }
    private func batch(_ f: (isolated Database) throws -> Void) throws { batching = true; defer { batching = false; if reusable.count > 48 { forget() } }; try f(self) }
    private func forget() { for x in reusable.values { sqlite3_finalize(x) }; reusable = [:] }
    public func transaction(_ f: (isolated Database) throws -> Void) throws { try run("BEGIN IMMEDIATE"); do { try batch(f); try run("COMMIT") } catch { _ = try? run("ROLLBACK"); throw error } }
    /// The same, with an answer: everything in `f` happens at one moment or not at all.
    public func atomically<T: Sendable>(_ f: @Sendable (isolated Database) throws -> T) throws -> T { var out: T?; try transaction { out = try f($0) }; return out! }
    /// Everything `f` reads is from one moment. Nothing may be written in it, and other connections go on writing meanwhile.
    public func reading<T: Sendable>(_ f: @Sendable (isolated Database) throws -> T) throws -> T { var out: T?; try Task.checkCancellation(); try run("BEGIN"); do { try batch { out = try f($0) }; try run("COMMIT") } catch { _ = try? run("ROLLBACK"); throw error }; return out! }
    /// A second connection to the same file that only reads, so a long answer waits for no writer and holds up nobody. nil when there is no file.
    public func reader() throws -> Database? {
        guard let path = try run("PRAGMA database_list").first(where: { $0["name"]?.string == "main" })?["file"]?.string, !path.isEmpty else { return nil }; return try Database(reading: path, damage: damage)
    }
    private init(reading path: String, damage: DatabaseDamage) throws {
        self.damage = damage
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw Self.failure(db, damage, "Cannot open \(path)") }
        sqlite3_busy_timeout(db, 1000); guard SearchText.register(db) else { throw Self.failure(db, damage, "Cannot prepare the search of \(path)") }
        guard sqlite3_exec(db, "PRAGMA secure_delete=FAST; PRAGMA query_only=1", nil, nil, nil) == SQLITE_OK else { throw Self.failure(db, damage, String(cString: sqlite3_errmsg(db))) }
    }
    // Samples: record what was seen, including nil for "could not read". Series names: see docs/CONTRACT.md.
    public func record(_ series: String, _ v: Double?, at: Date = Date(), src: String = "") throws { try run("INSERT INTO sample VALUES(?,?,?,?)", [.real(at.timeIntervalSince1970), .text(series), v.map { .real($0) } ?? .null, .text(src)]) }
    public func points(_ series: String, from: Date, to: Date = Date()) throws -> [SeriesPoint] {
        var s: OpaquePointer?; defer { sqlite3_finalize(s) }
        guard sqlite3_prepare_v2(db, "SELECT at,value FROM sample WHERE series=? AND at BETWEEN ? AND ? ORDER BY at", -1, &s, nil) == SQLITE_OK, sqlite3_bind_text(s, 1, series, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_bind_double(s, 2, from.timeIntervalSince1970) == SQLITE_OK, sqlite3_bind_double(s, 3, to.timeIntervalSince1970) == SQLITE_OK else { throw Self.failure(db, damage, String(cString: sqlite3_errmsg(db))) }
        var out: [SeriesPoint] = []
        while true { let rc = sqlite3_step(s); if rc == SQLITE_DONE { return out }; guard rc == SQLITE_ROW else { throw Self.failure(db, damage, String(cString: sqlite3_errmsg(db))) }
            let t = sqlite3_column_type(s, 1); out.append(.init(at: Date(timeIntervalSince1970: sqlite3_column_double(s, 0)), value: t == SQLITE_FLOAT || t == SQLITE_INTEGER ? sqlite3_column_double(s, 1) + 0 : nil)) }   // + 0: a minus zero would be written as -0
    }
    /// A prefix that ends in a slash goes from one name to the next through the index. "0" is the character after "/". Any other prefix reads every row.
    public func seriesNames(prefix: String) throws -> [String] {
        guard prefix.utf8.last == 47 else { return try run("SELECT DISTINCT series FROM sample WHERE substr(series,1,length(?1))=?1", [.text(prefix)]).compactMap { $0["series"]?.string } }
        let end = Value.text(prefix.dropLast() + "0")
        return try run("WITH RECURSIVE n(s) AS (SELECT MIN(series) FROM sample WHERE series>=? AND series<? UNION ALL SELECT (SELECT MIN(series) FROM sample WHERE series>n.s AND series<?) FROM n WHERE n.s IS NOT NULL) SELECT s FROM n WHERE s IS NOT NULL", [.text(prefix), end, end]).compactMap { $0["s"]?.string }
    }
    /// The facts have a table of their own: a helper that was put back writes events as it always did.
    public func log(_ e: EventItem) throws {
        if let s = e.said { try run("INSERT OR IGNORE INTO event_said VALUES(?,?)", [.text(e.id), .text(String(decoding: try Wire.encoder().encode(s), as: UTF8.self))]) }
        try run("INSERT OR IGNORE INTO event VALUES(?,?,?,?,?)", [.text(e.id), .real(e.at.timeIntervalSince1970), .text(e.mac), .text(e.kind), .text(Text.safe(e.text, max: 160))])
    }
    public func events(from: Date, to: Date = Date(), limit: Int = 200) throws -> [EventItem] { try run("SELECT event.*, event_said.said AS said FROM event LEFT JOIN event_said ON event_said.id = event.id WHERE at BETWEEN ? AND ? ORDER BY at DESC LIMIT ?", [.real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970), .int(Int64(limit))]).map { .init(id: $0["id"]?.string ?? "", at: Date(timeIntervalSince1970: $0["at"]?.double ?? 0), mac: $0["mac"]?.string ?? "", kind: $0["kind"]?.string ?? "", text: $0["text"]?.string ?? "", said: $0["said"]?.string.flatMap { try? Wire.decoder().decode(Said.self, from: Data($0.utf8)) }) } }
    /// Nil: it is only in memory.
    public func file() -> URL? { (try? run("PRAGMA database_list"))?.first { $0["name"]?.string == "main" }?["file"]?.string.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }
    public func get(_ k: String) throws -> String? { try run("SELECT v FROM kv WHERE k=?", [.text(k)]).first?["v"]?.string }
    public func set(_ k: String, _ v: String) throws { try run("INSERT INTO kv VALUES(?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", [.text(k), .text(v)]) }
}
/// Handed to every kit.
public struct HelperContext: Sendable { public let config: ConfigStore; public let db: Database
    public init(config: ConfigStore, db: Database) { self.config = config; self.db = db } }

extension Config {
    /// Whether the app and its answers show this provider. Hiding it changes only what is shown: its limits and chats are still read and kept.
    public func shows(_ p: Provider) -> Bool { !(hiddenProviders ?? []).contains(p.rawValue) }
}
