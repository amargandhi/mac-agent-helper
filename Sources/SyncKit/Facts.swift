import Foundation
import HelperCore

/// What one Mac leaves for the others to read over ssh: names, labels, and which chat library it can reach. No logins.
struct SharedFacts: Codable, Sendable {
    struct Named: Codable, Sendable, Equatable { var name: String; var at: Date }
    var macID: String; var title: String; var names: [String: Named]; var labels: [String: Config.DriveLabel]
    var library: String?; var stores: [ChatStore]; var at: Date? = nil
    var catalogue: JSONValue? = nil      // read loosely here and checked by CatalogueStore, so a bad one never stops the names
    /// “ask” needs a live reply. Older readers must not treat this file as an “on”, even after a crash.
    var chats: String? = nil
    /// The hardware ids of the Macs it shares chats with, both ways. A Mac that is not named here gets none and gives none. nil: it has not said.
    var with: [String]? = nil
    var asks: Bool? = nil                // answers a full sync asked for by another Mac with a result
    /// The last time this Mac finished copying its own chats, and into which library.
    struct Copied: Codable, Sendable, Equatable { var library: String; var at: Date; var folder: String? = nil }        // folder: its own one below `chats`. nil: an earlier version
    var copied: Copied? = nil
    var unread: [String] = []            // parts of another Mac's facts that this version could not read
    static let file = PeerScripts.factsFile
    static let folder = PeerScripts.factsFolder

    init(macID: String, title: String, names: [String: Named], labels: [String: Config.DriveLabel], library: String?, stores: [ChatStore], at: Date? = nil) {
        self.macID = macID; self.title = title; self.names = names; self.labels = labels; self.library = library; self.stores = stores; self.at = at
    }
    private enum CodingKeys: String, CodingKey { case macID, title, names, labels, library, stores, at, catalogue, chats, with, asks, copied }
    /// Each part is read by itself, so that one this version does not know does not hide the rest. What could not be read is said.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); macID = try c.decode(String.self, forKey: .macID); title = ""; names = [:]; labels = [:]; stores = []
        var bad: [String] = []
        func part<T: Decodable>(_ k: CodingKeys, _ name: String) -> T? { do { return try c.decodeIfPresent(T.self, forKey: k) } catch { bad.append(name); return nil } }
        title = part(.title, "its name") ?? ""; names = part(.names, "account names") ?? [:]; labels = part(.labels, "drive labels") ?? [:]; library = part(.library, "its library")
        if c.contains(.stores) { stores = part(.stores, "its chat folders") ?? [] } else { bad.append("its chat folders") }
        at = part(.at, "its date"); catalogue = part(.catalogue, "its catalogue"); chats = part(.chats, "its chat choice"); with = part(.with, "its list of Macs"); asks = part(.asks, "its version"); copied = part(.copied, "its last copy"); unread = bad
    }

    /// Newest change wins. Times travel as whole seconds. The same second on both sides is settled by the text, so both Macs settle the same way.
    static func newer(_ a: (Date, String), than b: (Date, String)) -> Bool { let x = a.0.timeIntervalSince1970.rounded(.down), y = b.0.timeIntervalSince1970.rounded(.down); return x == y ? a.1 > b.1 : x > y }
    /// The whole label, so that two that differ only in their minimum are settled too.
    static func newer(_ a: Config.DriveLabel, than b: Config.DriveLabel) -> Bool {
        func all(_ l: Config.DriveLabel) -> String { var l = l; l.at = Date(timeIntervalSince1970: 0); return String(decoding: (try? Wire.encoder().encode(l)) ?? Data(), as: UTF8.self) }
        return newer((a.at, all(a)), than: (b.at, all(b)))
    }
}
/// What came of looking for another Mac's facts.
/// `silent`: no answer came, which says nothing about what that Mac shares. `none`: it answered that there are none.
enum FarFacts { case got(SharedFacts), none, unreadable, silent }

/// Only a reply to this request can supply the source folders. Never save them in shared facts.
struct ChatPermission: Codable, Sendable, Equatable {
    let source: String, recipient: String, macID: String, library: String?, stores: [ChatStore]
}

/// The live answer to `agentbar peer-gate` on this Mac. Never saved, and never sent to another Mac.
struct GateShares: Codable, Sendable { let stores: [ChatStore] }

protocol ChatPermissionLink: PeerTransport {
    func confirmChats(_ host: String, _ request: Request, timeout: Double) async -> LinkReply
}

extension SSHTransport: ChatPermissionLink {
    func confirmChats(_ host: String, _ request: Request, timeout: Double) async -> LinkReply {
        guard let uuid = request.args["source"]?.string, let me = request.caller.viaPeer,
              let data = try? Wire.encoder().encode(request) else { return .init(status: 1, out: "", err: "", timedOut: false) }
        let command = PeerScripts.call(only: uuid, me: me, near: false)
        return await run(host, command, input: String(decoding: data, as: UTF8.self) + "\n", timeout: timeout)
    }
}

struct FactStore: Sendable {
    let context: HelperContext; let base: URL
    private let turn = Turns(1)      // names and their times are in two places, so one reader or merge at a time
    init(context: HelperContext, base: URL) { self.context = context; self.base = base }

    /// config.json holds names without times, so the time a change was first noticed is kept beside it.
    func names() async throws -> [String: SharedFacts.Named] { await turn.enter(); defer { turn.leave() }; return try await kept(context.config.value) }
    private func kept(_ c: Config) async throws -> [String: SharedFacts.Named] {
        var o: [String: SharedFacts.Named] = [:]
        for r in try await context.db.run("SELECT * FROM sync_name") { if let i = r["id"]?.string, let n = r["name"]?.string { o[i] = .init(name: n, at: Date(timeIntervalSince1970: r["at"]?.double ?? 0)) } }
        // When a name was given before anybody kept the time is not known, and any change to the settings moves the date of their file.
        // So on the very first look it counts as old, and never beats a name another Mac knows the time of.
        let at = o.isEmpty ? Date(timeIntervalSince1970: 0) : Date()
        for (id, n) in c.accountNames where o[id]?.name != n { o[id] = .init(name: n, at: at); try await save(id, o[id]!) }
        return o
    }
    private func save(_ id: String, _ n: SharedFacts.Named) async throws { try await context.db.run("INSERT OR REPLACE INTO sync_name VALUES(?,?,?)", [.text(id), .text(n.name), .real(n.at.timeIntervalSince1970)]) }

    func publish(library: String?, chats: String = "off", with: [String] = [], copied: SharedFacts.Copied? = nil) async throws {
        let c = await context.config.value
        var f = SharedFacts(macID: c.macID, title: c.macTitle, names: try await names(), labels: c.driveLabels, library: library, stores: [], at: Date()); f.chats = chats == "on" ? "ask" : chats; f.with = with; f.asks = true; f.copied = copied; f.catalogue = await context.catalogue.shared()
        let u = base.appending(path: SharedFacts.file)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Wire.encoder().encode(f).write(to: u, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }
    /// Takes in what is newer from another Mac. The other Mac does the same with ours when it syncs.
    func merge(_ f: SharedFacts) async throws {
        try await mergeNames(f)
        if let c = f.catalogue { try await context.catalogue.merge(c, from: f.macID) }
    }
    private func mergeNames(_ f: SharedFacts) async throws {
        await turn.enter(); defer { turn.leave() }
        let c = await context.config.value, now = Date(); let mine = try await kept(c)
        var names: [String: SharedFacts.Named] = [:], labels: [String: Config.DriveLabel] = [:], refused: [String] = []
        for (id, n) in Self.few(f.names, known: mine, \.at) {
            let t = SharedFacts.Named(name: Text.safe(n.name), at: min(n.at, now))      // a fast clock must not win for ever
            guard !t.name.isEmpty, t.name != mine[id]?.name else { continue }
            if let m = mine[id], !SharedFacts.newer((t.at, t.name), than: (m.at, m.name)) { continue }
            names[id] = t
        }
        for (id, l) in Self.few(f.labels, known: c.driveLabels, \.at) {
            var t = l; t.at = min(l.at, now); t.label = Text.safe(l.label); t.by = Text.safe(l.by, max: 60); t.purpose = l.purpose.map { Text.safe($0) }
            // A minimum outside the range would stop every copy to that drive, on every Mac.
            if let gb = l.keepFreeGB, !Config.keepFree.contains(gb) { refused.append(t.label); continue }
            if Self.wins(t, over: c.driveLabels[id]) { labels[id] = t }
        }
        if !names.isEmpty || !labels.isEmpty {
        // The owner may have changed one while this was working it out, so each is compared again as it is saved.
        let n = names, l = labels, before = c.accountNames
        let took = try await context.config.edit { c in
            for (id, x) in l where Self.wins(x, over: c.driveLabels[id]) { c.driveLabels[id] = x }
            let ok = n.filter { c.accountNames[$0.key] == before[$0.key] }; for (id, x) in ok { c.accountNames[id] = x.name }; return ok
        }
        for (id, x) in took { try await save(id, x) }
        }
        if !refused.isEmpty { throw SyncProblem("The minimum free space it gives for \(refused.prefix(3).map { Text.safe($0) }.joined(separator: ", ")) is not from 0 to 100,000 GB, so it was not used.") }
    }
    /// They are kept for good, so another Mac cannot fill this one with them. What is known here is always looked at, and the newest of the rest while there is room.
    static let mostKept = 1000
    private static func few<T>(_ all: [String: T], known: [String: T], _ at: KeyPath<T, Date>) -> [(String, T)] {
        let good = all.filter { !$0.key.isEmpty && $0.key.utf8.count <= 1024 && !$0.key.unicodeScalars.contains { $0.properties.generalCategory == .control } }
        let new = good.filter { known[$0.key] == nil }.sorted { ($0.value[keyPath: at], $1.key) > ($1.value[keyPath: at], $0.key) }.prefix(max(0, mostKept - known.count))
        return good.filter { known[$0.key] != nil }.map { ($0.key, $0.value) } + new.map { ($0.key, $0.value) }
    }
    private static func wins(_ t: Config.DriveLabel, over m: Config.DriveLabel?) -> Bool { m.map { $0 != t && SharedFacts.newer(t, than: $0) } ?? true }
}
