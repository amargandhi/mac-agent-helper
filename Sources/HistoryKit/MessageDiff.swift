import HelperCore

enum MessageDiff {
    /// The plus keeps SQLite from the index of the chat: a gap is a few numbers next to each other, and through the index it would go over the whole chat.
    static let gap = "DELETE FROM history_messages WHERE +run=? AND seq>? AND seq<?", tail = "DELETE FROM history_messages WHERE run=? AND seq>?"

    /// By its bytes, as SQLite compares: Swift takes "é" in one and in two characters for the same.
    private struct Key: Hashable { let id: [UInt8], kind: [UInt8] }
    private static func same(_ a: String?, _ b: String) -> Bool { a.map { $0.utf8.elementsEqual(b.utf8) } ?? false }

    // An upsert keeps the first position and time, but the last author and text.
    private static func folded(_ messages: [Batch.Message]) -> [Batch.Message] {
        var positions = [Key: Int](), result = [Batch.Message]()
        for m in messages {
            let key = Key(id: Array(m.id.utf8), kind: Array(m.kind.utf8))
            if let i = positions[key] {
                result[i] = .init(id: m.id, kind: m.kind, author: m.author, at: result[i].at, body: m.body)
            } else {
                positions[key] = result.count
                result.append(m)
            }
        }
        return result
    }

    static func apply(_ messages: [Batch.Message], run: String, after start: Int64, complete: Bool, _ db: isolated Database) throws -> Int64? {
        var kept = start, tailRemoved = false
        let id = Database.Value.text(run)
        for m in folded(messages) {
            let row = try db.run("""
                SELECT seq,author,at,(SELECT body FROM history_fts WHERE rowid=m.seq) IS NOT ? AS changed
                FROM history_messages m WHERE run=? AND mid=? AND kind=?
                """, [.optional(m.body), id, .text(m.id), .text(m.kind)]).first
            guard let row, let seq = row["seq"]?.int else {
                // A new row goes at the end. Anything beyond it in the file must follow it here too.
                if !tailRemoved {
                    try db.run(tail, [id, .int(kept)])
                    tailRemoved = true
                }
                if let seq = try insert(m, run: run, db) { kept = seq }
                continue
            }
            let newText = row["changed"]?.int == 1
            if seq > kept {
                if seq - kept > 1 {
                    try db.run(gap, [id, .int(kept), .int(seq)])
                }
                // Even a text-only change must put the message back on the word list.
                if newText || !same(row["author"]?.string, m.author) || row["at"]?.double != m.at {
                    try db.run("UPDATE history_messages SET author=?,at=? WHERE seq=?", [.text(m.author), .real(m.at), .int(seq)])
                }
                kept = seq
            } else if newText || !same(row["author"]?.string, m.author) {
                try db.run("UPDATE history_messages SET author=? WHERE seq=?", [.text(m.author), .int(seq)])
            }
            if newText { try text(m.body, seq, db) }
        }
        if complete, !tailRemoved { try db.run(tail, [id, .int(kept)]) }
        return complete ? nil : kept
    }

    @discardableResult static func insert(_ message: Batch.Message, run: String, _ db: isolated Database) throws -> Int64? {
        let rows = try db.run("""
            INSERT INTO history_messages(run,mid,kind,author,at) VALUES(?,?,?,?,?)
            ON CONFLICT(run,mid,kind) DO UPDATE SET author=excluded.author RETURNING seq
            """, [.text(run), .text(message.id), .text(message.kind), .text(message.author), .real(message.at)])
        guard let seq = rows.first?["seq"]?.int else { return nil }
        try text(message.body, seq, db)
        return seq
    }

    private static func text(_ body: String?, _ seq: Int64, _ db: isolated Database) throws {
        if let body { try db.run("INSERT OR REPLACE INTO history_fts(rowid,body) VALUES(?,?)", [.int(seq), .text(body)]) }
        else { try db.run("DELETE FROM history_fts WHERE rowid=?", [.int(seq)]) }
    }
}
