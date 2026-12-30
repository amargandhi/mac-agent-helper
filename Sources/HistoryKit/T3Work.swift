import CryptoKit
import Foundation
import HelperCore
import SQLite3

/// What T3 Code alone knows of the chats behind its threads: which chat started which, whatever their providers, and when one waited for its person or was ended.
/// Only ids, kinds and times are read from its database. Not a word that was asked, answered or run.
struct T3Work: Sendable, Equatable {
    /// `by`: the chat that started it. `thread`: where that one is on another Mac, by its thread there.
    struct Start: Sendable, Equatable { var by: String?; var thread: String?; var how: RunStarter.How; var at: Double? }
    var starts: [String: Start] = [:]
    /// Chats that started one on another Mac, with their own thread and when they last did, so that the other end can be found.
    struct Sent: Sendable, Equatable { var thread: String; var at: Double? }
    var threads: [String: Sent] = [:]
    /// By a number made from the name that T3 Code gives each: two can begin in the same moment, and an answer comes later.
    var halts: [String: [Int64: RunHalt]] = [:]
    /// The parts that could not be read, because this version of T3 Code keeps them in another way. Nothing is known of them then.
    var unread: Set<Part> = []
    enum Part: String, Sendable, CaseIterable { case tasks, launched, away, sent, requests, runs, attempts }

    private static let front = "orchestration_v2_projection_"
    private static func native(_ t: String) -> String { "iif(json_valid(\(t).payload_json),json_extract(\(t).payload_json,'$.nativeThreadRef.nativeId'),NULL)" }
    private static func time(_ s: String) -> String { "round((julianday(\(s))-2440587.5)*86400.0,3)" }
    /// The first chat of a thread: a later one, after a change of provider, was started by nobody else.
    private static func first(_ thread: String) -> String { "(SELECT f.provider_thread_id FROM \(front)provider_threads f WHERE f.thread_id=\(thread) ORDER BY f.first_run_ordinal IS NULL,f.first_run_ordinal,f.updated_at LIMIT 1)" }
    private static let said = "iif(json_valid(t.payload_json),json_extract(t.payload_json,'$.%.threadId'),NULL)"
    private static let sql: [Part: String] = {
        let starter = "LEFT JOIN \(front)runs r ON r.run_id=s.run_id LEFT JOIN \(front)nodes n ON n.node_id=s.parent_node_id JOIN \(front)provider_threads p ON p.provider_thread_id=coalesce(r.provider_thread_id,n.provider_thread_id)"
        return [
            // Those a tool started by itself are its own sub-agents, and known from its own files.
            .tasks: "SELECT \(native("c")),\(native("p")),\(time("s.started_at")) FROM \(front)subagents s JOIN \(front)provider_threads c ON c.provider_thread_id=s.provider_thread_id \(starter) WHERE s.origin='app_owned' ORDER BY s.started_at",
            // The chat that was at work in the other thread when it opened this one.
            .launched: "SELECT \(native("c")),\(native("p")),\(time("t.created_at")) FROM \(front)threads t JOIN \(front)provider_threads c ON c.provider_thread_id=\(first("t.thread_id")) JOIN \(front)provider_threads p ON p.provider_thread_id=(SELECT r.provider_thread_id FROM \(front)runs r WHERE r.thread_id=\(said.replacingOccurrences(of: "%", with: "launchedFrom")) AND r.provider_thread_id IS NOT NULL AND r.requested_at<=t.created_at ORDER BY r.requested_at DESC LIMIT 1) WHERE \(said.replacingOccurrences(of: "%", with: "launchedFrom")) IS NOT NULL ORDER BY t.created_at",
            .away: "SELECT \(native("c")),\(said.replacingOccurrences(of: "%", with: "delegatedFrom")),\(time("t.created_at")) FROM \(front)threads t JOIN \(front)provider_threads c ON c.provider_thread_id=\(first("t.thread_id")) WHERE \(said.replacingOccurrences(of: "%", with: "delegatedFrom")) IS NOT NULL ORDER BY t.created_at",
            .sent: "SELECT \(native("p")),s.thread_id,max(\(time("s.started_at"))) FROM \(front)subagents s \(starter) WHERE s.driver='remote' GROUP BY 1,2 ORDER BY 3",
            .requests: "SELECT \(native("p")),q.kind,q.status,\(time("q.created_at")),\(time("q.resolved_at")),iif(json_valid(q.payload_json),json_extract(q.payload_json,'$.decision'),NULL),q.runtime_request_id FROM \(front)runtime_requests q JOIN \(front)provider_turns t ON t.provider_turn_id=q.provider_turn_id JOIN \(front)provider_threads p ON p.provider_thread_id=t.provider_thread_id",
            // One that never began was only taken out of the queue. No work of a chat ended there.
            .runs: "SELECT \(native("p")),r.status,\(time("r.completed_at")),r.run_id FROM \(front)runs r JOIN \(front)provider_threads p ON p.provider_thread_id=r.provider_thread_id WHERE r.status IN ('failed','interrupted','cancelled') AND r.completed_at IS NOT NULL AND iif(json_valid(r.payload_json),json_type(r.payload_json,'$.startedAt'),NULL)='text'",
            .attempts: "SELECT \(native("p")),\(time("json_extract(a.payload_json,'$.startedAt')")),a.attempt_id FROM \(front)run_attempts a JOIN \(front)provider_threads p ON p.provider_thread_id=a.provider_thread_id WHERE a.attempt_ordinal>1 AND json_valid(a.payload_json) AND json_type(a.payload_json,'$.startedAt')='text'",
        ]
    }()

    /// nil: there is no such database, or it cannot be opened now.
    static func read(_ url: URL) -> T3Work? {
        guard let p = open(url) else { return nil }; defer { sqlite3_close(p) }; var out = T3Work()
        // Everything as it was at one moment, so that no end of a link is missing.
        guard sqlite3_exec(p, "BEGIN", nil, nil, nil) == SQLITE_OK else { return nil }; defer { sqlite3_exec(p, "COMMIT", nil, nil, nil) }
        for part in Part.allCases { if !each(p, sql[part]!, { out.take(part, $0) }) { out.unread.insert(part) } }
        // A chat that started itself would never end.
        out.starts = out.starts.filter { $0.key != $0.value.by }
        return out
    }
    /// A link on the way to it is followed once, here. The file itself must be no link.
    static func open(_ url: URL) -> OpaquePointer? {
        guard let folder = realpath(url.deletingLastPathComponent().path, nil) else { return nil }; let place = String(cString: folder) + "/" + url.lastPathComponent; free(folder)
        var p: OpaquePointer?; guard Clean.canRead(URL(fileURLWithPath: place)), sqlite3_open_v2(place, &p, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { sqlite3_close(p); return nil }
        sqlite3_busy_timeout(p, 500); sqlite3_exec(p, "PRAGMA trusted_schema=OFF", nil, nil, nil); return p
    }
    private struct Row { let s: OpaquePointer
        func text(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
        func time(_ i: Int32) -> Double? { guard sqlite3_column_type(s, i) != SQLITE_NULL else { return nil }; let t = sqlite3_column_double(s, i); return t > 0 && t < 1e11 ? t : nil } }
    private static func each(_ p: OpaquePointer, _ sql: String, _ row: (Row) -> Void) -> Bool {
        var s: OpaquePointer?; guard sqlite3_prepare_v2(p, sql, -1, &s, nil) == SQLITE_OK, let s else { return false }; defer { sqlite3_finalize(s) }
        while true { switch sqlite3_step(s) { case SQLITE_ROW: row(Row(s: s)); case SQLITE_DONE: return true; default: return false } }
    }
    private mutating func take(_ part: Part, _ r: Row) {
        guard let run = Clean.id(r.text(0)) else { return }
        switch part {
        case .tasks, .launched: if let by = Clean.id(r.text(1)), starts[run] == nil { starts[run] = Start(by: by, how: part == .tasks ? .task : .thread, at: r.time(2)) }
        case .away: if let thread = Self.thread(r.text(1)), starts[run] == nil { starts[run] = Start(thread: thread, how: .task, at: r.time(2)) }
        case .sent: if let thread = Self.thread(r.text(1)), threads[run] == nil { threads[run] = Sent(thread: thread, at: r.time(2)) }
        case .requests:
            guard let at = r.time(3) else { return }; let kind: RunHalt.Kind = switch r.text(1) { case "user_input": .question; case "command": .command; case "file-change": .fileChange; case "file-read": .fileRead; default: .other }
            let answer: RunHalt.Answer? = switch (r.text(2), r.text(5)) { case ("cancelled", _), (_, "cancel"): .withdrawn; case (_, "accept"): .accepted; case (_, "acceptForSession"): .acceptedForSession; case (_, "decline"): .declined; case ("resolved", _): .answered; default: nil }
            add(RunHalt(kind: kind, at: Date(timeIntervalSince1970: at), until: r.time(4).map { Date(timeIntervalSince1970: max(at, $0)) }, answer: answer), run, "request", r.text(6))
        case .runs: if let at = r.time(2) { add(RunHalt(kind: r.text(1) == "failed" ? .failed : r.text(1) == "interrupted" ? .interrupted : .cancelled, at: Date(timeIntervalSince1970: at)), run, "run", r.text(3)) }
        case .attempts: if let at = r.time(1) { add(RunHalt(kind: .restarted, at: Date(timeIntervalSince1970: at)), run, "attempt", r.text(2)) }
        }
    }
    private mutating func add(_ h: RunHalt, _ run: String, _ what: String, _ id: String?) {
        let sum = SHA256.hash(data: Data((what + ":" + (id ?? "\(run) \(h.kind.rawValue) \(h.at.timeIntervalSince1970)")).utf8)); halts[run, default: [:]][sum.prefix(8).reduce(Int64(0)) { $0 << 8 | Int64($1) }] = h
    }
    /// The name of a thread can hold a long run of digits that looks like a key, so nothing would keep it or take it from another Mac. The same sum on every Mac does as well, and says less.
    static func thread(_ name: String?) -> String? {
        guard let name, !name.isEmpty, name.utf8.count <= 1000 else { return nil }
        return "t3-" + SHA256.hash(data: Data(name.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
