import Foundation
import HelperCore
import SQLite3

/// What was said in T3 Code. It keeps every chat in one database that is nearly always open, so that file is never copied. Its rows are read instead, one chat at a
/// time and each as it was at one moment, and every chat becomes a copy like any other. Nothing but the words, who said them and when is taken out.
final class T3Store {
    struct Head: Sendable { var id: String, title: String?, folder: String?, provider: Provider }
    struct Said { var id: String, role: String, text: String?, at: String?, updated: String?, isStreaming: Bool }
    /// The two ways T3 Code has kept its chats. Both files can be there, because it leaves the first one behind when it moves on.
    static let files = [(file: "statev2.sqlite", name: "t3"), (file: "state.sqlite", name: "t3-earlier")]
    static let longest = 256 * 1024 * 1024
    private let handle: OpaquePointer, messages: String, threads: String?, projects: String?, text: String, streaming: String?, who: String?

    init(_ url: URL) throws {
        guard let real = realpath(url.deletingLastPathComponent().path, nil) else { throw ArchiveError.unreadable }; let folder = String(cString: real); free(real)
        // A link on the way must not lead to a place that holds logins, and the file itself is no link.
        guard ![url, URL(fileURLWithPath: folder)].contains(where: { $0.pathComponents.contains(where: CopyScan.isPrivatePlace) }) else { throw ArchiveError.unsafePath }
        var p: OpaquePointer?; guard sqlite3_open_v2(folder + "/" + url.lastPathComponent, &p, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK, let p else { sqlite3_close(p); throw ArchiveError.unreadable }
        var isFine = false; defer { if !isFine { sqlite3_close(p) } }
        sqlite3_busy_timeout(p, 2000); guard sqlite3_exec(p, "PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY", nil, nil, nil) == SQLITE_OK else { throw ArchiveError.unreadable }
        func names(_ q: String) throws -> Set<String> { var o = Set<String>(); try Self.each(p, q) { r in if let s = Self.string(r, 0) { o.insert(s) } }; return o }
        let tables = try names("SELECT name FROM sqlite_schema WHERE type='table'"); func columns(_ t: String) throws -> Set<String> { try names("SELECT name FROM pragma_table_info('\(t)')") }
        let front = tables.contains("orchestration_v2_projection_messages") ? "orchestration_v2_projection_" : "projection_", isNew = front != "projection_"
        messages = front + (isNew ? "messages" : "thread_messages"); let has = try columns(messages)
        guard has.isSuperset(of: ["message_id", "thread_id", "role", "created_at", "updated_at", isNew ? "payload_json" : "text"]) else { throw ArchiveError.schema }
        // The newer one keeps the message as JSON with its text inside. "search_text" beside it is only filled in for some, so it never stands for the text.
        text = isNew ? "CASE WHEN json_valid(payload_json) THEN CASE WHEN json_type(payload_json,'$.text')='text' THEN json_extract(payload_json,'$.text') END END" : "CASE WHEN typeof(text)='text' THEN text END"
        streaming = ["streaming", "is_streaming"].first(where: has.contains); let t = try columns(front + "threads"); threads = t.isSuperset(of: ["thread_id", "title", "deleted_at"]) ? front + "threads" : nil
        guard threads != nil || t.isEmpty else { throw ArchiveError.schema }             // without it a chat that was deleted cannot be told from one that was not
        who = ["default_provider", "model_selection_json", "model"].first(where: t.contains); projects = try t.contains("project_id") && columns(front + "projects").isSuperset(of: ["project_id", "workspace_root"]) ? front + "projects" : nil
        handle = p; isFine = true
    }
    deinit { sqlite3_close(handle) }

    private static func each(_ db: OpaquePointer, _ sql: String, _ value: String? = nil, _ row: (OpaquePointer) throws -> Void) throws {
        var s: OpaquePointer?; guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw sqlite3_errcode(db) == SQLITE_ERROR ? ArchiveError.schema : ArchiveError.unreadable }; defer { sqlite3_finalize(s) }
        if let value { guard sqlite3_bind_text(s, 1, value, Int32(value.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw ArchiveError.unreadable } }
        while true { switch sqlite3_step(s) { case SQLITE_DONE: return; case SQLITE_ROW: try row(s); default: throw ArchiveError.unreadable } }
    }
    /// Nil too when the bytes are no text.
    private static func string(_ r: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_text(r, i).flatMap { String(validating: UnsafeBufferPointer(start: $0, count: Int(sqlite3_column_bytes(r, i))), as: UTF8.self) } }

    /// Every chat with something in it that was not deleted in T3 Code.
    func heads() throws -> [Head] {
        let from = "FROM (SELECT DISTINCT thread_id AS id FROM \(messages)) m" + (threads.map { " LEFT JOIN \($0) t ON t.thread_id=m.id" } ?? "") + (projects.map { " LEFT JOIN \($0) p ON p.project_id=t.project_id" } ?? "")
        var out: [Head] = []; try Self.each(handle, "SELECT m.id,\(threads == nil ? "NULL" : "t.title"),\(projects == nil ? "NULL" : "p.workspace_root"),\(who.map { "t." + $0 } ?? "NULL") \(from)\(threads == nil ? "" : " WHERE t.deleted_at IS NULL") ORDER BY m.id") { r in
            guard let id = Self.string(r, 0), !id.isEmpty else { throw ArchiveError.unreadable }; out.append(Head(id: id, title: Self.string(r, 1), folder: Self.string(r, 2), provider: Self.provider(Self.string(r, 3) ?? "")))
        }
        return out
    }
    /// `s`: T3 Code's driver ("claudeAgent", "codex", "cursor", "opencode", "githubCopilot", "muse"), or in its first file the model. A newer driver is matched only
    /// whole, because it can run another maker's model and a model name may contain its word. These are the names AllowanceParser.t3Accounts reads too.
    static func provider(_ s: String) -> Provider {
        let s = s.lowercased()
        switch s { case "cursor", "grok": return .grok; case "opencode": return .opencode; case "githubcopilot", "copilot": return .copilot; case "muse": return .muse; default: break }
        return s.contains("claude") || s.contains("anthropic") ? .claude : ["antigravity", "gemini", "google"].contains(where: s.contains) ? .antigravity : .codex
    }
    /// All of it is as it was at one moment, and T3 Code can go on writing meanwhile. Only the IDs are put in order: sorting the messages themselves would
    /// write a long chat to a temporary file, with nothing removed from it.
    func said(in thread: String) throws -> [Said] {
        guard sqlite3_exec(handle, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw ArchiveError.unreadable }; defer { sqlite3_exec(handle, "COMMIT", nil, nil, nil) }
        var ids: [String] = [], out: [Said] = [], size = 0
        try Self.each(handle, "SELECT message_id FROM \(messages) WHERE thread_id=? ORDER BY created_at,message_id", thread) { r in guard let id = Self.string(r, 0) else { throw ArchiveError.unreadable }; ids.append(id) }
        for id in ids { try Self.each(handle, "SELECT message_id,role,\(text),created_at,updated_at,\(streaming ?? "0") FROM \(messages) WHERE message_id=?", id) { r in
            guard let id = Self.string(r, 0) else { throw ArchiveError.unreadable }; size += Int(sqlite3_column_bytes(r, 2)); guard size <= Self.longest else { throw LeftOut.because("too_big") }
            out.append(Said(id: id, role: Self.string(r, 1) ?? "", text: Self.string(r, 2), at: Self.string(r, 3), updated: Self.string(r, 4), isStreaming: sqlite3_column_int64(r, 5) != 0))
        } }
        return out
    }
    func ids(in thread: String) throws -> Set<String> { var o = Set<String>(); try Self.each(handle, "SELECT message_id FROM \(messages) WHERE thread_id=?", thread) { r in if let s = Self.string(r, 0) { o.insert(s) } }; return o }
}

extension Stamp {
    /// Of the database and what was written to it and not yet moved into it. While both are as they were, no chat in it changed.
    init(t3 url: URL) throws {
        let a = try Stamp(url), b = try? Stamp(URL(fileURLWithPath: url.path + "-wal")); size = a.size + (b?.size ?? 0); modified = max(a.modified, b?.modified ?? a.modified); inode = a.inode; changed = max(a.changed, b?.changed ?? a.changed); wal = b?.modified
    }
}

extension CopyScan {
    /// T3 Code's own chats. The agents it starts keep theirs too, in their own folders: those are other copies.
    mutating func t3(_ home: URL, _ plan: HistoryPlan) {
        var newer: (store: T3Store, ids: Set<String>)?
        for (file, name) in T3Store.files {
            let url = home.appending(path: ".t3/userdata/" + file); if absent(url) { continue }
            do {
                let stamp = try Stamp(t3: url), store = try T3Store(url), heads = try store.heads()
                for h in heads {
                    let leaf = component(h.id) && !h.id.hasPrefix(".") && h.id.utf8.count <= 128 && Redact.known(h.id) == h.id ? h.id : Text.shortHash(h.id)
                    let i = CopyItem(provider: h.provider, kind: .t3, form: .thread(h.id), url: url, name: name + "/" + leaf + ".jsonl", stamp: stamp, chat: leaf, parent: nil, project: h.folder.map { ($0 as NSString).lastPathComponent }, title: h.title)
                    // The first database stays as it was when T3 Code moved on. What is all in the second one is not kept twice.
                    if let n = newer, n.ids.contains(h.id), try store.ids(in: h.id).isSubset(of: n.store.ids(in: h.id)) { covered.insert(CopyRun.key(i)); continue }
                    if plan.keeps(h.provider, .t3) { items.append(i) }
                }
                if newer == nil { newer = (store, Set(heads.map(\.id))) }
            } catch {
                isT3Blind = true
                troubles.append(CopyProblem("read_t3", error as? ArchiveError == .schema ? "T3 Code keeps its chats in a way this app does not know yet. They are not being saved." : "T3 Code’s chats could not be read. They are not being saved. Try again later."))
            }
        }
    }
}

extension CopyWriter {
    struct Thread { var pieces: [Piece], hash: String, facts: ChatFacts, left: [String: Int], size: Int64, modified: Date?, isSmaller: Bool, isWhole: Bool, isUnsure: Bool }
    /// One chat of T3 Code, a line for each message. Nothing is written when it is as it was, and a piece that is already saved is used again.
    mutating func thread(_ i: CopyItem, id: String, old: Copy?, whole: Copy?) throws -> Thread {
        let rows: [T3Store.Said]; do { rows = try T3Store(i.url).said(in: id) } catch is ArchiveError { throw ArchiveError.changed }          // busy, or gone since: again later
        guard !rows.isEmpty else { throw ArchiveError.changed }
        // A copy without a word in it is no copy.
        let bare = rows.count { $0.text == nil }; guard bare < rows.count else { throw LeftOut.because("t3_text") }
        var facts = ChatFacts(title: i.title.map { Text.safe(Redact.text($0), max: 80) }.flatMap { $0.isEmpty ? nil : $0 }, project: i.project, chat: i.chat), left: [String: Int] = [:], chunks: [Data] = [], out = Data(), said: [String: String] = [:], size: Int64 = 0
        if bare > 0 { left["lines"] = bare }
        for m in rows {
            var row: [String: Any] = ["type": ChatFacts.t3, "id": Redact.known(m.id), "role": Text.safe(m.role, max: 40)]; if let a = m.at { row["timestamp"] = Text.safe(a, max: 40) }; if let u = m.updated, u != m.at { row["updated"] = Text.safe(u, max: 40) }; if m.isStreaming { row["streaming"] = true }
            if let t = m.text { let c = Redact.text(t); if c != t { left["private", default: 0] += 1 }; row["text"] = c; said[row["id"] as! String] = c; size += Int64(t.utf8.count) } else { row["left_out"] = "text that could not be read" }
            facts.read(row, i.provider); if let u = m.updated.flatMap(ChatFacts.date) { facts.last = max(facts.last ?? u, u) }
            let line = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
            if !out.isEmpty, out.count + line.count + 1 > Part.limit { chunks.append(out); out = Data() }; out.append(line); out.append(10)
            while out.count > Part.limit { chunks.append(Data(out.prefix(Part.limit))); out = Data(out.dropFirst(Part.limit)) }
            try stops()
        }
        if !out.isEmpty { chunks.append(out) }
        let hashes = chunks.map { digest($0) }, hash = digest(Data(zip(hashes, chunks).map { "\($0):\($1.count)" }.joined(separator: ",").utf8))
        /// Whether everything a copy says is still said. What was still being written may have grown. Nil: not known, because its drive is away and a longer chat can have lost a message too.
        func has(_ c: Copy?) throws -> Bool? {
            guard let c else { return true }; if c.hash == hash { return true }; if isWaiting { return size < c.size ? false : nil }
            var carry = Data(), isAll = true; for p in c.pieces { try gate(0); guard let d = try? folder.load(p.part) else { try gate(0); bad.insert(p.part.name); return true }
                CopiesEngine.each(d, &carry) { l in if isAll, let o = try? JSONDepth.safeObject(with: l) as? [String: Any], let k = o["id"] as? String, let t = o["text"] as? String { isAll = said[k]?.hasPrefix(t) == true } } }
            return isAll
        }
        let still = try has(old), isWhole = try has(whole) == true; var pieces: [Piece] = []
        if old?.hash != hash || !bad.isEmpty { for (d, h) in zip(chunks, hashes) {
            if let p = old?.pieces.first(where: { $0.part.hash == h && $0.part.bytes == d.count }), !bad.contains(p.part.name) { if isWaiting || (try? folder.load(p.part)) != nil { pieces.append(p); continue }; try gate(0); bad.insert(p.part.name) }
            pieces.append(try save(d))
        } }
        return Thread(pieces: pieces, hash: hash, facts: facts, left: left, size: size, modified: rows.compactMap { ($0.updated ?? $0.at).flatMap(ChatFacts.date) }.max(), isSmaller: still == false, isWhole: isWhole, isUnsure: still == nil)
    }
}
