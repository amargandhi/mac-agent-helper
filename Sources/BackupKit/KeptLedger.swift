import Foundation
import HelperCore

/// What is noted here about clearing. A clear is written down whole before the first file moves, so one that was cut off can be finished or put back.
struct KeptLedger: Sendable {
    let db: Database
    static func prepare(_ db: Database) async throws {
        try await OriginalsLedger.prepare(db)
        for s in ["CREATE TABLE IF NOT EXISTS kept_clear(id TEXT PRIMARY KEY, place TEXT NOT NULL, mac TEXT NOT NULL, title TEXT NOT NULL, at REAL NOT NULL, until REAL NOT NULL, state TEXT NOT NULL, chats INTEGER NOT NULL, files INTEGER NOT NULL, bytes INTEGER NOT NULL, stayed INTEGER NOT NULL DEFAULT 0)",
            // kind: file or aside (a readable file, and an earlier one beside it), part (a piece of a copy), version (what the lists said about one copy).
            "CREATE TABLE IF NOT EXISTS kept_item(clear TEXT NOT NULL, level TEXT NOT NULL, kind TEXT NOT NULL, name TEXT NOT NULL, path TEXT NOT NULL, bytes INTEGER NOT NULL, sum TEXT NOT NULL, record TEXT, stayed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(clear,level,kind,name))",
            // What was cleared, so that the next save does not bring it back. what: chat (a copy's key), file (an original as it was then), tree (the same for a readable file). mark: how it was. Changed since: it counts as new.
            "CREATE TABLE IF NOT EXISTS kept_note(place TEXT NOT NULL, what TEXT NOT NULL, name TEXT NOT NULL, mark TEXT NOT NULL, at REAL NOT NULL, clear TEXT NOT NULL, PRIMARY KEY(place,what,name))",
            // The chats whose words in search go too, once their clear is over. name: the path that the tool has it under, or the end of one, or its id. chat: the key of the copy.
            "CREATE TABLE IF NOT EXISTS kept_gone(clear TEXT NOT NULL, name TEXT NOT NULL, chat TEXT NOT NULL DEFAULT '', PRIMARY KEY(clear,name))"] { try await db.run(s) }
    }
    struct Item: Sendable { var level: HistoryLevel, kind: String, name: String, path: String, bytes: Int64, sum: String, record: String?, stayed = false }
    struct Note: Sendable { var mark: String, at: Double }
    typealias Row = ClearedHistory

    static func row(_ r: [String: Database.Value]) -> (Row, mac: String)? {
        guard let i = r["id"]?.string, let p = r["place"]?.string, let m = r["mac"]?.string else { return nil }; func n(_ k: String) -> Int { Int(r[k]?.int ?? 0) }; func t(_ k: String) -> Date { Date(timeIntervalSince1970: r[k]?.double ?? 0) }
        var c = Row(id: i, place: p, title: r["title"]?.string ?? "", at: t("at"), until: t("until"), state: r["state"]?.string ?? "", chats: n("chats"), files: n("files"), bytes: r["bytes"]?.int ?? 0); c.stayed = n("stayed"); return (c, m)
    }
    func all() async throws -> [(Row, mac: String)] { try await db.run("SELECT * FROM kept_clear ORDER BY at DESC").compactMap(Self.row) }
    func one(_ id: String) async throws -> (Row, mac: String)? { try await db.run("SELECT * FROM kept_clear WHERE id=?", [.text(id)]).first.flatMap(Self.row) }
    func items(_ id: String) async throws -> [Item] {
        try await db.run("SELECT * FROM kept_item WHERE clear=? ORDER BY level,kind,name", [.text(id)]).compactMap { r in guard let l = r["level"]?.string.flatMap(HistoryLevel.init), let k = r["kind"]?.string, let n = r["name"]?.string else { return nil }
            return Item(level: l, kind: k, name: n, path: r["path"]?.string ?? n, bytes: r["bytes"]?.int ?? 0, sum: r["sum"]?.string ?? "", record: r["record"]?.string, stayed: r["stayed"]?.int == 1) }
    }
    func begin(_ c: Row, mac: String, _ items: [Item], notes: [(what: String, name: String, mark: String)], words: [(name: String, key: String)] = []) async throws {
        let at = c.at.timeIntervalSince1970
        try await db.transaction { d in
            try d.run("INSERT INTO kept_clear VALUES(?,?,?,?,?,?,?,?,?,?,0)", [.text(c.id), .text(c.place), .text(mac), .text(c.title), .real(at), .real(c.until.timeIntervalSince1970), .text(c.state), .int(Int64(c.chats)), .int(Int64(c.files)), .int(c.bytes)])
            for i in items { try d.run("INSERT INTO kept_item VALUES(?,?,?,?,?,?,?,?,0)", [.text(c.id), .text(i.level.rawValue), .text(i.kind), .text(i.name), .text(i.path), .int(i.bytes), .text(i.sum), i.record.map { .text($0) } ?? .null]) }
            for n in words { try d.run("INSERT OR IGNORE INTO kept_gone VALUES(?,?,?)", [.text(c.id), .text(n.name), .text(n.key)]) }
            for n in notes { try d.run("INSERT OR REPLACE INTO kept_note VALUES(?,?,?,?,?,?)", [.text(c.place), .text(n.what), .text(n.name), .text(n.mark), .real(at), .text(c.id)]) }
        }
    }
    func set(_ id: String, _ state: String) async throws { try await db.run("UPDATE kept_clear SET state=? WHERE id=?", [.text(state), .text(id)]) }
    /// Files that were not what our list said, or had gone: they are no part of this clear, and what our list says about the first stays as it is.
    func stayed(_ id: String, _ items: [Item]) async throws {
        guard !items.isEmpty else { return }; try await db.transaction { d in for i in items { try d.run("UPDATE kept_item SET stayed=1 WHERE clear=? AND level=? AND kind=? AND name=?", [.text(id), .text(i.level.rawValue), .text(i.kind), .text(i.name)]) }
            try d.run("UPDATE kept_clear SET stayed=(SELECT COUNT(*) FROM kept_item WHERE clear=? AND stayed=1) WHERE id=?", [.text(id), .text(id)]) }
    }
    /// The readable files are off our list, in the step that says the clear is whole.
    func finish(_ id: String, _ state: String, place: String, mac: String, _ moved: [Item]) async throws {
        try await db.transaction { d in for i in moved { switch i.kind {
                case "file": try d.run("DELETE FROM originals_file WHERE place=? AND mac=? AND level=? AND path=?", [.text(place), .text(mac), .text(i.level.rawValue), .text(i.name)])
                case "aside": try d.run("DELETE FROM originals_aside WHERE place=? AND mac=? AND level=? AND name=?", [.text(place), .text(mac), .text(i.level.rawValue), .text(i.name)])
                default: break } }
            try d.run("UPDATE kept_clear SET state=? WHERE id=?", [.text(state), .text(id)]) }
    }
    /// A piece goes over to another clear that needs it as well.
    func give(_ i: Item, to id: String) async throws {
        try await db.run("INSERT OR IGNORE INTO kept_item VALUES(?,?,?,?,?,?,?,?,0)", [.text(id), .text(i.level.rawValue), .text(i.kind), .text(i.name), .text(i.path), .int(i.bytes), .text(i.sum), i.record.map { .text($0) } ?? .null])
    }
    /// The pieces that cleared versions on this place are made of, and which clear that is.
    func wanted(_ place: String, _ mac: String, besides id: String? = nil) async throws -> [String: String] {
        var o: [String: String] = [:]; for (c, m) in try await all() where c.id != id && c.place == place && m == mac { for i in try await items(c.id) where i.kind == "version" { for p in (i.record.flatMap { try? CopyCode.read.decode(Copy.self, from: Data($0.utf8)) })?.pieces ?? [] { o[p.part.name] = o[p.part.name] ?? c.id } } }; return o
    }
    /// Some came back and some could not. The rest is held on.
    func partly(_ id: String, _ went: [Item]) async throws {
        try await db.transaction { d in for i in went { try d.run("DELETE FROM kept_item WHERE clear=? AND level=? AND kind=? AND name=?", [.text(id), .text(i.level.rawValue), .text(i.kind), .text(i.name)]) }
            try d.run("UPDATE kept_clear SET state='held',stayed=(SELECT COUNT(*) FROM kept_item WHERE clear=?),files=(SELECT COUNT(*) FROM kept_item WHERE clear=? AND kind<>'part') WHERE id=?", [.text(id), .text(id), .text(id)]); 
            // What did not come back stays noted, or the next save would bring it.
            func off(_ what: String, _ name: String, _ d: isolated Database) throws { try d.run("DELETE FROM kept_note WHERE clear=? AND what=? AND name=?", [.text(id), .text(what), .text(name)]) }
            for i in went { switch i.kind {
                case "file": try off("tree", i.level.rawValue + "/" + i.name, d)
                case "aside": try off("aside", i.level.rawValue + "/" + i.name, d)
                case "version":
                    if let c = i.record.flatMap({ try? CopyCode.read.decode(Copy.self, from: Data($0.utf8)) }) { try off("version", c.key + "\n" + c.hash, d) }
                    // The chat is back only when no version of it is still here.
                    guard try d.run("SELECT 1 x FROM kept_item WHERE clear=? AND kind='version' AND path=? LIMIT 1", [.text(id), .text(i.path)]).isEmpty else { continue }
                    try off("chat", i.path, d); try d.run("DELETE FROM kept_note WHERE clear=? AND what='file' AND name IN (SELECT path FROM copies_seen WHERE key=?)", [.text(id), .text(i.path)])
                    try d.run("DELETE FROM kept_gone WHERE clear=? AND chat=?", [.text(id), .text(i.path)])
                default: break } } }
    }
    func forget(_ id: String, notes: Bool) async throws {
        try await db.transaction { d in try d.run("DELETE FROM kept_item WHERE clear=?", [.text(id)]); try d.run("DELETE FROM kept_clear WHERE id=?", [.text(id)]); 
            if notes { for t in ["note", "gone"] { try d.run("DELETE FROM kept_\(t) WHERE clear=?", [.text(id)]) } }
            else { try Wipe.mark(Wipe.copies + (try d.run("SELECT 1 x FROM kept_gone WHERE clear=? LIMIT 1", [.text(id)]).isEmpty ? [] : Wipe.history), d) } }
    }
    func notes(_ place: String, _ what: String) async throws -> [String: Note] {
        try await db.run("SELECT name,mark,at FROM kept_note WHERE place=? AND what=?", [.text(place), .text(what)]).reduce(into: [:]) { if let n = $1["name"]?.string { $0[n] = Note(mark: $1["mark"]?.string ?? "", at: $1["at"]?.double ?? 0) } }
    }
    /// A new place takes them over, so that a clear is not undone by a move.
    func carryNotes(from a: String, to b: String) async throws { try await db.run("DELETE FROM kept_note WHERE place=?", [.text(b)]); try await db.run("INSERT OR IGNORE INTO kept_note SELECT ?,what,name,mark,at,clear FROM kept_note WHERE place=?", [.text(b), .text(a)]) }
}
