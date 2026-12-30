import Foundation
import HelperCore

/// Why copying stopped before the end. What was checked until then stays.
enum CopyStop: Error, Equatable { case stopped, away, full(Int64), limit, thisMacFull(Int64), hot }

/// A folder the owner chose, on the drive it was chosen on.
struct CopyDrive: Sendable {
    let root: StorageRoot, mac: String, folder: CopyFolder, floor: Int64       // mac: the name of its folder
    init(_ r: StorageRoot, mac: String, config c: Config) {
        root = r; self.mac = mac; folder = CopyFolder(url: URL(fileURLWithPath: r.path).appending(path: "history").appending(path: mac))
        floor = Int64((r.driveID.flatMap { c.driveLabels[$0]?.keepFreeGB } ?? c.defaultKeepFreeGB) * 1e9)
    }
    /// The right drive, connected, with the folder on it. A mount folder left empty by a drive that went is not the drive.
    static func identify(_ r: StorageRoot) throws {
        let base = URL(fileURLWithPath: r.path); try directory(base)
        let v = try base.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey, .volumeIsInternalKey, .volumeURLForRemountingKey])
        if r.kind == .network, v.volumeIsLocal != false { throw ArchiveError.unavailable }
        if r.kind == .external, v.volumeIsInternal == true { throw ArchiveError.unavailable }
        guard let id = r.driveID else { return }
        if id.hasPrefix("net:") {
            guard let u = v.volumeURLForRemounting, let host = u.host, let share = u.pathComponents.dropFirst().first, id.lowercased() == "net:\(host)/\(share)".lowercased() else { throw ArchiveError.unavailable }
        } else if v.volumeUUIDString?.lowercased() != id.lowercased() { throw ArchiveError.unavailable }
    }
    /// The lasting name of the drive a folder is on, in the form of `driveID`. Nil: nothing about it would tell it from another one.
    /// A folder on this Mac's own drive that is not there now is on the drive of the one above it.
    static func volume(_ path: String) -> String? {
        var path = path; if !path.hasPrefix("/Volumes/") { while path.count > 1, absent(URL(fileURLWithPath: path)) { path = (path as NSString).deletingLastPathComponent } }
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey, .volumeURLForRemountingKey]) else { return nil }
        if v.volumeIsLocal == false { guard let u = v.volumeURLForRemounting, let host = u.host, let share = u.pathComponents.dropFirst().first else { return nil }; return "net:\(host)/\(share)" }
        return v.volumeUUIDString
    }
    /// A network drive that went away can hold a question for minutes. Then it is left behind, and everyone else who asks meanwhile gets its answer, when there is one.
    static func answers(_ r: StorageRoot, within seconds: Double = 5, on clock: Deadlines = .shared, check: (@Sendable () -> Bool)? = nil) async -> Bool {
        let key = r.path + "|" + (r.driveID ?? "")
        return await withCheckedContinuation { c in
            let once = Once(c, clock: clock)
            once.arm(clock.after(seconds) { once.say(false) })
            if Asked.shared.join(key, once) { OwnThread.run { let ok = check?() ?? ((try? identify(r)) != nil); Asked.shared.answer(key, ok) } }
        }
    }
    private final class Once: @unchecked Sendable {
        let lock = NSLock(); let clock: Deadlines; var c: CheckedContinuation<Bool, Never>?; var token: UInt64?
        init(_ c: CheckedContinuation<Bool, Never>, clock: Deadlines) { self.c = c; self.clock = clock }
        func arm(_ id: UInt64) { lock.lock(); let done = c == nil; if !done { token = id }; lock.unlock(); if done { clock.cancel(id) } }
        func say(_ b: Bool) { lock.lock(); let k = c; c = nil; let id = token; token = nil; lock.unlock(); if let id { clock.cancel(id) }; k?.resume(returning: b) }
    }
    private final class Asked: @unchecked Sendable { static let shared = Asked(); let lock = NSLock(); var open: [String: [Once]] = [:]
        /// True for the first to ask.
        func join(_ k: String, _ o: Once) -> Bool { lock.lock(); defer { lock.unlock() }; let first = open[k] == nil; open[k, default: []].append(o); return first }
        func answer(_ k: String, _ b: Bool) { lock.lock(); let all = open.removeValue(forKey: k) ?? []; lock.unlock(); for o in all { o.say(b) } } }

    /// The folder this Mac writes to. When another Mac of the same name has it already, this one takes a name of its own.
    static func claim(_ r: StorageRoot, _ names: [String], writer: String) throws -> String {
        guard !writer.isEmpty else { throw ArchiveError.unavailable }
        let base = URL(fileURLWithPath: r.path).appending(path: "history"); try directory(base, create: true); var tried = Set<String>()
        for n in names where component(n) && !n.hasPrefix(".") && tried.insert(n).inserted {
            let f = CopyFolder(url: base.appending(path: n)); try directory(f.url, create: true); let held = try HeldFolder(f.url)
            if !held.has("owner") { if [f.parts, f.lists].contains(where: { ((try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? []).isEmpty == false }) { continue }; try? held.create("owner", Data(writer.utf8)) }
            if (try? held.read("owner", limit: 200)) == Data(writer.utf8) { return n }
        }
        throw ArchiveError.unavailable
    }
    /// Whether this Mac made a folder. Its name says nothing: two Macs can have one name.
    static func isMine(_ u: URL, _ writer: String) -> Bool { (try? HeldFolder(u).read("owner", limit: 200)) == Data(writer.utf8) }
    static func working(home: URL, config c: Config) -> [URL] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []).filter { $0 == ".claude" || $0.hasPrefix(".claude-") || $0 == ".codex" || $0.hasPrefix(".codex-") || [".gemini", ".agents", ".t3"].contains($0) }
        return names.map { home.appending(path: $0) } + c.extraClaudeConfigDirs.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    }
    static func real(_ u: URL) -> String { u.resolvingSymlinksInPath().standardizedFileURL.path + "/" }
    /// Working folders, and the real places their parts lead to.
    static func touches(_ u: URL, _ working: [URL], inside only: Bool = false) -> Bool {
        let t = real(u).lowercased(); return working.flatMap { w in [w] + ["projects", "sessions", "archived_sessions", "antigravity/brain", "antigravity/conversations"].map { w.appending(path: $0) } }.map { real($0).lowercased() }.contains { t.hasPrefix($0) || !only && $0.hasPrefix(t) }
    }
}
/// Set from anywhere, read before every part.
final class CopyFlag: @unchecked Sendable { private let lock = NSLock(); private var on = false
    var isSet: Bool { get { lock.lock(); defer { lock.unlock() }; return on } set { lock.lock(); on = newValue; lock.unlock() } } }

/// Which drive and folder each place was when it was chosen. A place is only a word on a list: taken off and added again, it can mean another drive.
extension CopyLedger {
    struct Bound: Sendable, Equatable { var drive: String, path: String }
    func bound(_ place: String) async throws -> Bound? {
        try await db.run("SELECT drive,path FROM copies_place WHERE place=?", [.text(place)]).first.flatMap { r in r["drive"]?.string.flatMap { d in r["path"]?.string.map { Bound(drive: d, path: $0) } } }
    }
    /// The same, written next to what waits: when the helper's own database is lost, what waits still knows its drive.
    static func noted(_ place: String, _ base: URL) -> Bound? {
        let l = ((try? HeldFolder(CopyRun.waiting(place, base).deletingLastPathComponent()).read("drive", limit: 4096)).map { String(decoding: $0, as: UTF8.self) } ?? "").split(separator: "\n", maxSplits: 1).map(String.init)
        return l.count == 2 ? Bound(drive: l[0], path: l[1]) : nil
    }
    static func note(_ b: Bound, _ place: String, _ base: URL) throws { if noted(place, base) != b { try HeldFolder(CopyRun.waiting(place, base).deletingLastPathComponent()).create("drive", Data((b.drive + "\n" + b.path).utf8)) } }
    /// Somebody chose this folder, and it is here. What still waits for another drive of the same name is put aside under a name of its own.
    func bind(_ r: StorageRoot, _ drive: String, base: URL) async throws {
        let new = Bound(drive: drive, path: r.path), here = CopyRun.waiting(r.id, base).deletingLastPathComponent()
        // What waits without a word about its drive is never given to one that merely has the name now.
        if let old = try await bound(r.id) ?? Self.noted(r.id, base) ?? (absent(here) ? nil : Bound(drive: "unknown", path: "")), old != new {
            guard old.drive.lowercased() != drive.lowercased() || old.path != r.path else { return }
            let aside = r.id + "~" + Text.shortHash(old.drive.lowercased() + old.path)
            try await db.transaction { d in
                try d.run("DELETE FROM copies_place WHERE place=?", [.text(r.id)]); try d.run("INSERT OR REPLACE INTO copies_place VALUES(?,?,?,?)", [.text(aside), .text(old.drive), .text(old.path), .text(r.id)])
                for t in ["copies_version", "copies_part", "copies_list"] { try d.run("UPDATE OR REPLACE \(t) SET place=? WHERE place=?", [.text(aside), .text(r.id)]) }; try d.run("DELETE FROM copies_seen")
            }
        }
        try await settle(base: base)
        // The drive that was put aside is back under some name.
        if let a = try await db.run("SELECT place FROM copies_place WHERE place<>? AND LOWER(drive)=LOWER(?) AND path=? AND place LIKE '%~%'", [.text(r.id), .text(drive), .text(r.path)]).first?["place"]?.string, try await bound(r.id) == nil {
            try await db.transaction { d in
                try d.run("DELETE FROM copies_place WHERE place=?", [.text(a)]); try d.run("INSERT OR REPLACE INTO copies_place VALUES(?,?,?,?)", [.text(r.id), .text(drive), .text(r.path), .text(a)])
                for t in ["copies_version", "copies_part", "copies_list"] { try d.run("UPDATE OR REPLACE \(t) SET place=? WHERE place=?", [.text(r.id), .text(a)]) }; try d.run("DELETE FROM copies_seen")
            }
            return try await settle(base: base)
        }
        try await db.run("INSERT OR IGNORE INTO copies_place VALUES(?,?,?,NULL)", [.text(r.id), .text(drive), .text(r.path)])
    }
    /// The folder with what waits takes the new name too. Nothing is replaced, and it is done before anything else can wait there.
    func settle(base: URL) async throws {
        for r in try await db.run("SELECT place,was FROM copies_place WHERE was IS NOT NULL") {
            guard let p = r["place"]?.string, let w = r["was"]?.string else { continue }; let from = CopyRun.waiting(w, base).deletingLastPathComponent(), to = CopyRun.waiting(p, base).deletingLastPathComponent()
            if !absent(from) { guard absent(to), Darwin.rename(from.path, to.path) == 0 else { throw ArchiveError.unavailable } }
            try await db.run("UPDATE copies_place SET was=NULL WHERE place=?", [.text(p)])
        }
    }
    /// The place as it was chosen, so that another drive under the same name or path is never taken for it. Nil: which drive was meant cannot be known.
    func known(_ r: StorageRoot, base: URL) async throws -> StorageRoot? {
        guard let b = try await bound(r.id) else { return nil }; if let n = Self.noted(r.id, base), n != b { return nil }; guard b.path == r.path, r.driveID == nil || r.driveID!.lowercased() == b.drive.lowercased() else { return nil }
        var r = r; r.driveID = b.drive; return r
    }
}
