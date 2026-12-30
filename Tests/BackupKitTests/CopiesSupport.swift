import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// A made-up home, a made-up drive and dummy secrets. Nothing here is a real chat or key.
final class CopyRig: @unchecked Sendable {
    let top: URL, home: URL, base: URL, db: Database, config: ConfigStore; var place: URL
    var clock = Date(timeIntervalSince1970: 1_790_000_000), room: Int64 = 1 << 50, writer = "testwriter01"
    /// Put together here so that no scanner takes this file for a leak.
    static let secrets = ["sk-" + "ant-dummy0000000000000000", "gh" + "p_Dummy0000000000000000000000000000000", "hunter2" + "-dummy-pass", "Dummy7Zq" + "Xw9Kd3Lm5Pv2Rt8Bn4Hs6Jf1Gc", "eyJ" + "dummydummydummy.eyJkdW1teSI6MX0.c2ln", "postgres-dummy-" + "pw"]
    init(floorGB: Double = 0) async throws {
        top = FileManager.default.temporaryDirectory.appending(path: "copies-" + UUID().uuidString); home = top.appending(path: "home"); base = top.appending(path: "base"); place = top.appending(path: "drive")
        for u in [home, base, place] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        db = try Database(path: base.appending(path: "test.sqlite").path); config = try ConfigStore(url: base.appending(path: "config.json"))
        let p = place.path; try await config.update { $0.macID = "pro"; $0.defaultKeepFreeGB = floorGB; $0.roots = [StorageRoot(id: "ssd", title: "SSD", kind: .local, driveID: nil, path: p)] }
        try await SetupStore(db).prepare(existing: false)
    }
    /// The same Mac again, seen by another process.
    init(at u: URL) throws { isGuest = true; top = u; home = u.appending(path: "home"); base = u.appending(path: "base"); place = u.appending(path: "drive"); db = try Database(path: base.appending(path: "test.sqlite").path); config = try ConfigStore(url: base.appending(path: "config.json")) }
    var isGuest = false
    deinit { if !isGuest { try? FileManager.default.removeItem(at: top) } }
    /// A busy Mac is not a slow drive, so there is plenty of time here.
    var answers: @Sendable (StorageRoot, Double) async -> Bool = { r, _ in await CopyDrive.answers(r, within: 90) }
    func engine(removes: Bool = true, free: (@Sendable (URL) -> Int64?)? = nil) -> CopiesEngine { CopiesEngine(context: HelperContext(config: config, db: db), home: home, base: base, now: { [self] in clock }, free: free ?? { [self] u in freeBytes(u).map { min($0, room) } }, writer: writer, isBusy: { false }, removes: removes, answers: answers) }
    func choose(_ v: [String: JSONValue?], person: Bool = true) async throws {
        try await SetupStore(db).save(SetupChange(id: "c_" + UUID().uuidString, at: clock, by: person ? "Owner" : "Codex", person: person, run: nil, what: "test", fields: v.map { .init($0.key, before: nil, after: $0.value) }), keep: Set(v.keys))
    }
    func on(_ more: [String: JSONValue?] = [:]) async throws { try await choose(["history.on": true, "history.place": "ssd", "history.level": "light"].merging(more) { $1 }) }
    @discardableResult func write(_ path: String, _ s: String) throws -> URL { try write(path, Data(s.utf8)) }
    @discardableResult func write(_ path: String, _ d: Data) throws -> URL {
        let u = home.appending(path: path); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try d.write(to: u); return u
    }
    func append(_ path: String, _ s: String) throws { let h = try FileHandle(forWritingTo: home.appending(path: path)); try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8)); try h.close() }
    static func said(_ s: String, user: Bool = true, extra: String = "") -> String {
        #"{"type":"\#(user ? "user" : "assistant")","sessionId":"s1","cwd":"/work/film","timestamp":"2026-12-20T10:00:00Z","message":{"role":"\#(user ? "user" : "assistant")","content":[{"type":"text","text":"\#(s)"}]}\#(extra)}"# + "\n"
    }
    static func codex(_ id: String, _ said: String, child: Bool = false) -> String {
        #"{"type":"session_meta","timestamp":"2026-12-20T10:00:00Z","payload":{"id":"\#(id)","cwd":"/work/film"\#(child ? #","source":{"subagent":{"thread_spawn":{"parent_thread_id":"p1"}}}"# : "")}}"# + "\n" +
        #"{"type":"response_item","timestamp":"2026-12-20T10:00:01Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"\#(said)"}]}}"# + "\n"
    }
    let chat = ".claude/projects/-work-film/s1.jsonl"

    func copies(_ place: String = "ssd") async throws -> [Copy] { try await db.run("SELECT record FROM copies_version WHERE place=? ORDER BY copied,rowid", [.text(place)]).map(CopyLedger.copy) }
    func resume(_ p: String) async throws -> Resume? { try await CopyLedger(db: db).resumes().first { $0.key.hasSuffix(p) }?.value }
    var archive: URL { place.appending(path: "history/pro") }
    func parts(_ u: URL? = nil) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: (u ?? archive).appending(path: "parts").path)) ?? []).sorted() }
    func text(_ c: Copy, _ u: URL? = nil) throws -> String { String(decoding: try c.pieces.map { try $0.part.load(from: OpenFolder((u ?? archive).appending(path: "parts"))) }.reduce(Data(), +), as: UTF8.self) }
    /// Every byte saved anywhere, unpacked: parts, lists and the helper's own database.
    func everything() async throws -> String {
        var s = ""; for c in try await copies() { s += try text(c) + "\n" + c.name + "\n" }
        for t in ["copies_version", "copies_seen", "copies_resume", "copies_run"] { for r in try await db.run("SELECT * FROM \(t)") { s += r.values.compactMap(\.string).joined(separator: "\n") } }
        let walk = FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil); while let u = walk?.nextObject() as? URL { s += u.lastPathComponent + "\n"; if u.pathExtension == "json" { s += (try? String(contentsOf: u, encoding: .utf8)) ?? "" } }
        return s
    }
}
func quiet(_ s: CopiesStatus) -> Bool { s.problems.isEmpty && s.waitingFor == nil && !s.failed }
