import Foundation
import CryptoKit
import HelperCore

/// Acts by request id. The same id is never acted on twice: a result is kept 24 hours, one that was never confirmed 7 days, and one still running until it ends.
struct RequestLog: Sendable {
    let db: Database
    private let unsaved = Unsaved()
    enum Start { case new(attempt: String), finished(Answer, at: Date, peer: String?), running, different }
    /// Results the database would not take. They are still true, so they are answered from here until they are saved.
    private final class Unsaved: @unchecked Sendable { let lock = NSLock(); var all: [String: (mark: String, attempt: String, answer: Answer)] = [:] }

    func prepare() async throws {
        try await db.transaction { d in
            try d.run("CREATE TABLE IF NOT EXISTS server_request(id TEXT PRIMARY KEY, at REAL NOT NULL, verb TEXT NOT NULL, mark TEXT NOT NULL, peer TEXT, answer TEXT)")
            let has = Set(try d.run("PRAGMA table_info(server_request)").compactMap { $0["name"]?.string })
            if !has.contains("attempt") { try d.run("ALTER TABLE server_request ADD COLUMN attempt TEXT") }
            if !has.contains("finished") { try d.run("ALTER TABLE server_request ADD COLUMN finished REAL") }
            if !has.contains("sender") { try d.run("ALTER TABLE server_request ADD COLUMN sender TEXT") }       // the other Mac's own attempt, when it came from there
            try d.run("CREATE TABLE IF NOT EXISTS server_said(request TEXT NOT NULL, at REAL NOT NULL, verb TEXT NOT NULL, who TEXT NOT NULL, words TEXT NOT NULL)")
            // Whatever had no result when the last helper ended will not get one now.
            let now = Database.Value.real(Date().timeIntervalSince1970)
            for r in try d.run("SELECT id,verb FROM server_request WHERE answer IS NULL") {
                guard let id = r["id"]?.string else { continue }
                try d.run("UPDATE server_request SET answer=? WHERE id=?", [.text(Self.text(Router.unconfirmed(id, "The helper stopped before it recorded a result. Check what changed before you try again."))), .text(id)])
            }
            try d.run("UPDATE server_request SET finished=? WHERE finished IS NULL", [now])
        }
    }
    static let badID = Failure(.usage, "Invalid request ID. Nothing was done.", fix: "Use 1 to 128 letters, digits, dots, dashes and underscores.")
    static func mark(_ verb: String, _ args: [String: JSONValue]) -> String {
        let d = (try? Wire.encoder().encode(JSONValue.object(args))) ?? Data()
        return SHA256.hash(data: Data(verb.utf8) + d).map { String(format: "%02x", $0) }.joined()
    }
    private static func text(_ a: Answer) throws -> String { String(decoding: try Wire.encoder().encode(a), as: UTF8.self) }
    private static func answer(_ r: [String: Database.Value]) throws -> Answer? { try r["answer"]?.string.map { try Wire.decoder().decode(Answer.self, from: Data($0.utf8)) } }

    /// Looks and writes in one step, so nothing can come between. Only a row that was really added may start.
    /// The same words from another run are another request, so the caller is part of the mark.
    func start(_ id: String, verb: String, args: [String: JSONValue], who: String = "-", peer: String?, sender: String? = nil) async throws -> Start {
        await saveLate()
        let m = Self.mark(verb, args) + "/" + who, attempt = UUID().uuidString, late = unsaved.lock.withLock { unsaved.all[id] }
        if let late { return late.mark == m ? .finished(late.answer, at: late.answer.at, peer: peer) : .different }
        var out: Start?; let unable = Failure(.failed, "The request could not be recorded, so nothing was done.", retry: "safe")
        do { try await db.transaction { d in
            let row: [Database.Value] = [.text(id), .real(Date().timeIntervalSince1970), .text(verb), .text(m), peer.map { .text($0) } ?? .null, .text(attempt), sender.map { .text($0) } ?? .null]
            let added = try d.run("INSERT OR IGNORE INTO server_request(id,at,verb,mark,peer,attempt,sender) VALUES(?,?,?,?,?,?,?) RETURNING id", row)
            if !added.isEmpty { out = .new(attempt: attempt); return }
            guard let r = try d.run("SELECT mark,at,peer,answer FROM server_request WHERE id=?", [.text(id)]).first else { return }
            out = r["mark"]?.string != m ? .different : try Self.answer(r).map { .finished($0, at: Date(timeIntervalSince1970: r["at"]?.double ?? 0), peer: r["peer"]?.string) } ?? .running
        } } catch where DatabaseCare.isBusy(error) { throw unable }        // somebody else is at the file for a moment
        guard let out else { throw unable }
        return out
    }
    /// What is kept. A note about being stopped lives 90 days in one place, so its words are not kept here as well.
    private static func receipt(_ verb: String, _ a: Answer) -> Answer { var a = a; if verb == "blocked" { a.data = nil }; if case .object(var o)? = a.data, o["macs"] != nil, o.removeValue(forKey: "settings") != nil { a.data = .object(o) }; return a }
    /// What the caller is told. It happened or it did not, whether or not it can be written down.
    func finish(_ id: String, attempt: String, verb: String, args: [String: JSONValue], who: String = "-", _ a: Answer) async -> Answer {
        do { _ = try await save(id, attempt, Self.receipt(verb, a)); return a } catch {
            var told = a; told.text += (told.text.isEmpty ? "" : " ") + "This result could not be saved. Do not repeat the request."
            unsaved.lock.withLock { unsaved.all[id] = (Self.mark(verb, args) + "/" + who, attempt, Self.receipt(verb, told)) }; return told
        }
    }
    /// False when that row has an answer already, or belongs to another attempt.
    private func save(_ id: String, _ attempt: String, _ a: Answer) async throws -> Bool {
        try await !db.run("UPDATE server_request SET answer=?, finished=? WHERE id=? AND attempt=? AND answer IS NULL RETURNING id", [.text(Self.text(a)), .real(Date().timeIntervalSince1970), .text(id), .text(attempt)]).isEmpty
    }
    /// Where it really went, noted before it is sent. A request for every Mac keeps "all".
    /// Gives this attempt's own number, which goes with the request: only the row over there with the same number is about it.
    func sent(_ id: String, to peer: String) async throws -> String? {
        try await db.run("UPDATE server_request SET peer=? WHERE id=? AND (peer IS NULL OR peer<>'all')", [.text(peer), .text(id)])
        return try await db.run("SELECT attempt FROM server_request WHERE id=?", [.text(id)]).first?["attempt"]?.string
    }
    /// Every Mac has now confirmed what one of them had not. Only an unconfirmed result is ever replaced.
    func settle(_ id: String, _ a: Answer) async throws {
        try await db.run("UPDATE server_request SET answer=?, finished=? WHERE id=? AND answer LIKE '%\"outcome\":\"unconfirmed\"%'", [.text(Self.text(a)), .real(Date().timeIntervalSince1970), .text(id)])
    }
    /// What an agent says the owner asked for, exactly as it was sent. These are kept for good, so one act cannot leave a megabyte behind.
    static let mostSaid = 4000
    func said(_ id: String, verb: String, who: String, _ words: String) async throws {
        try await db.run("INSERT INTO server_said VALUES(?,?,?,?,?)", [.text(id), .real(Date().timeIntervalSince1970), .text(verb), .text(who), .text(String(words.prefix(Self.mostSaid)))])
    }
    private func saveLate() async {
        for (id, x) in unsaved.lock.withLock({ unsaved.all }) where (try? await save(id, x.attempt, x.answer)) != nil { unsaved.lock.withLock { unsaved.all[id] = nil } }
    }
    func find(_ id: String) async throws -> (verb: String, at: Date, peer: String?, answer: Answer?, attempt: String?, sender: String?)? {
        await saveLate(); let late = unsaved.lock.withLock { unsaved.all[id]?.answer }
        guard let r = try await db.run("SELECT * FROM server_request WHERE id=?", [.text(id)]).first else { return nil }
        return (r["verb"]?.string ?? "", Date(timeIntervalSince1970: r["at"]?.double ?? 0), r["peer"]?.string, try late ?? Self.answer(r), r["attempt"]?.string, r["sender"]?.string)
    }
    func prune(now: Date = Date()) async throws {
        await saveLate(); let t = now.timeIntervalSince1970
        try await db.run("DELETE FROM server_request WHERE finished<? AND (finished<? OR answer NOT LIKE '%\"outcome\":\"unconfirmed\"%')", [.real(t - 86400), .real(t - 7 * 86400)])
    }
}
