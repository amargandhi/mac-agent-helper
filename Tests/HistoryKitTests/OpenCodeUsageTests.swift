import Foundation
import HelperCore
import SQLite3
import Testing
@testable import HistoryKit

/// OpenCode's database in its true shape (the tables and columns of a real one), with made-up content.
private extension UsageMac {
    func openCode(_ name: String = "opencode.db", _ build: (OpaquePointer) throws -> Void) throws {
        var p: OpaquePointer?
        try #require(sqlite3_open(chats.appending(path: name).path, &p) == SQLITE_OK)
        defer { sqlite3_close(p) }
        let db = try #require(p)
        for q in [
            "CREATE TABLE IF NOT EXISTS project(id text PRIMARY KEY, worktree text NOT NULL, vcs text, name text, time_created integer NOT NULL, time_updated integer NOT NULL, sandboxes text NOT NULL)",
            "CREATE TABLE IF NOT EXISTS session(id text PRIMARY KEY, project_id text NOT NULL, parent_id text, slug text NOT NULL, directory text NOT NULL, title text NOT NULL, version text NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL)",
            "CREATE TABLE IF NOT EXISTS message(id text PRIMARY KEY, session_id text NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL)",
            "CREATE TABLE IF NOT EXISTS part(id text PRIMARY KEY, message_id text NOT NULL, session_id text NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL)",
            // Its sign-ins live here too. Nothing in them may ever be read.
            "CREATE TABLE IF NOT EXISTS credential(id text PRIMARY KEY, data text NOT NULL)",
        ] { #expect(sqlite3_exec(db, q, nil, nil, nil) == SQLITE_OK) }
        try build(db)
    }
}
private func run(_ db: OpaquePointer, _ sql: String) { #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "\(sql)") }
private let may1 = Int64(at("2026-05-01T10:00:00Z").timeIntervalSince1970 * 1000)

private func session(_ db: OpaquePointer, _ id: String, parent: String? = nil, folder: String = "/work/Pond") {
    run(db, "INSERT OR IGNORE INTO project VALUES('p1','/work','git',NULL,\(may1),\(may1),'[]')")
    run(db, "INSERT INTO session VALUES('\(id)','p1',\(parent.map { "'\($0)'" } ?? "NULL"),'made-up-slug','\(folder)','A made-up chat','1.0.0',\(may1),\(may1))")
}
/// An assistant's message as OpenCode writes it: input leaves out the cache, output leaves out the reasoning.
private func assistant(_ db: OpaquePointer, _ id: String, _ session: String, minute: Int64, model: String = "claude-sonnet-4-5",
                       input: Int, output: Int, reasoning: Int = 0, read: Int = 0, write: Int = 0, cwd: String = "/work/Pond", updated: Int64? = nil) {
    let created = may1 + minute * 60_000, total = input + output + reasoning + read + write
    let data = #"{"parentID":"msg_user","role":"assistant","mode":"build","agent":"build","cost":0,"tokens":{"total":\#(total),"input":\#(input),"output":\#(output),"reasoning":\#(reasoning),"cache":{"write":\#(write),"read":\#(read)}},"modelID":"\#(model)","providerID":"made-up","time":{"created":\#(created),"completed":\#(created + 5000)},"path":{"cwd":"\#(cwd)","root":"/work"},"finish":"stop"}"#
    run(db, "INSERT OR REPLACE INTO message VALUES('\(id)','\(session)',\(created),\(updated ?? created + 5000),'\(data)')")
}
private func user(_ db: OpaquePointer, _ id: String, _ session: String, minute: Int64) {
    let created = may1 + minute * 60_000
    run(db, #"INSERT INTO message VALUES('\#(id)','\#(session)',\#(created),\#(created),'{"role":"user","time":{"created":\#(created)},"agent":"build","model":{"providerID":"made-up","modelID":"claude-sonnet-4-5"}}')"#)
}

struct OpenCodeUsageTests {
    private func mac() async throws -> UsageMac {
        try await UsageMac(folderName: "opencode:default", in: FileManager.default.temporaryDirectory.appending(path: "opencode-" + UUID().uuidString))
    }
    private let year = UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), zone: "UTC")
    private func by(_ g: UsageGroup) -> UsageQuery { UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), by: g, zone: "UTC") }

    @Test func eachAssistantMessageIsOneRequestWithItsModelAndProject() async throws {
        let m = try await mac()
        try m.openCode { db in
            session(db, "ses_one"); session(db, "ses_helper", parent: "ses_one")
            user(db, "msg_a", "ses_one", minute: 0)
            assistant(db, "msg_b", "ses_one", minute: 1, input: 40_000, output: 300, reasoning: 100, read: 128)
            assistant(db, "msg_c", "ses_one", minute: 2, model: "made-up-model-7", input: 700, output: 80, read: 40_000, write: 50)
            assistant(db, "msg_d", "ses_helper", minute: 3, input: 10, output: 5)
            run(db, "INSERT INTO credential VALUES('c1','{\"made-up\":\"never read\"}')")
        }
        #expect(try await m.total() == UsageTokens(newInput: 40_710, cacheRead: 40_128, cacheWrite5m: 50, output: 485, thinking: 100))
        let r = try await m.report(year)
        #expect(r.total.requests == 3)
        let models = Dictionary(try await m.report(by(.model)).rows.map { ($0.id, $0.figures.requests) }, uniquingKeysWith: +)
        #expect(models == ["claude-sonnet-4-5": 2, "made-up-model-7": 1])
        #expect(try await m.report(by(.project)).rows.map(\.id) == ["Pond"])
        #expect(try await m.report(by(.provider)).rows.map(\.id) == [Provider.opencode.rawValue])
    }

    /// A request is written when it starts, with no tokens, and again when it ends.
    @Test func aRequestThatEndsLaterIsCountedOnceWithItsFinalFigures() async throws {
        let m = try await mac()
        try m.openCode { db in session(db, "ses_one"); assistant(db, "msg_b", "ses_one", minute: 1, input: 0, output: 0) }
        _ = try await m.total()
        #expect(try await m.report(year).total.requests == 0, "no tokens yet: nothing to count")
        try m.openCode { db in assistant(db, "msg_b", "ses_one", minute: 1, input: 500, output: 20, updated: may1 + 600_000) }
        try m.date("opencode.db", Date().addingTimeInterval(5))
        #expect(try await m.total() == UsageTokens(newInput: 500, output: 20))
        try m.openCode { db in assistant(db, "msg_e", "ses_one", minute: 9, input: 1, output: 1) }
        try m.date("opencode.db", Date().addingTimeInterval(10))
        let t = try await m.total()
        #expect(t.newInput == 501)
        #expect(try await m.report(year).total.requests == 2)
    }

    @Test func aHelperSessionGoesWithTheChatThatStartedIt() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "opencode-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appending(path: "opencode.db")
        var p: OpaquePointer?; try #require(sqlite3_open(url.path, &p) == SQLITE_OK)
        let db = try #require(p)
        for q in ["CREATE TABLE session(id text PRIMARY KEY, parent_id text, directory text NOT NULL)", "CREATE TABLE message(id text PRIMARY KEY, session_id text NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL)",
                  "INSERT INTO session VALUES('ses_top',NULL,'/work/Pond'),('ses_mid','ses_top','/work/Pond'),('ses_low','ses_mid','/work/Pond')"] { run(db, q) }
        assistant(db, "msg_1", "ses_low", minute: 1, input: 3, output: 4)
        // A message whose time makes no sense is missing, and said to be.
        run(db, #"INSERT INTO message VALUES('msg_2','ses_top',1,1,'{"role":"assistant","tokens":{"input":9,"output":9,"reasoning":0,"cache":{"read":0,"write":0}},"time":{"created":"soon"}}')"#)
        sqlite3_close(db)
        var s = stat(); #expect(stat(url.path, &s) == 0)
        let file = TranscriptFile(url: url, size: s.st_size, modified: 1)
        let page = try OpenCodeUsage.read(file, UsagePlaces(home: home.path), after: nil, previous: nil, until: .infinity)
        #expect(page.finished && page.items.count == 1 && page.cursor.missing == 1)
        let item = try #require(page.items.first)
        #expect(item.chat == "ses_top" && item.run == "ses_low" && item.provider == .opencode && item.tokens.total == 7)
        // What a person cleared stays gone.
        let cleared = try OpenCodeUsage.read(file, UsagePlaces(home: home.path), after: item.at, previous: nil, until: .infinity)
        #expect(cleared.items.isEmpty)
    }

    @Test func onlyOpenCodesOwnDatabasesAreRead() async throws {
        #expect(OpenCodeUsage.isChat("opencode.db") && OpenCodeUsage.isChat("opencode-beta.db"))
        #expect(!OpenCodeUsage.isChat("other.db") && !OpenCodeUsage.isChat("opencode.db-wal") && !OpenCodeUsage.isChat("auth.json"))
        let m = try await mac()
        try m.openCode("not-opencode.db") { db in session(db, "ses_one"); assistant(db, "msg_b", "ses_one", minute: 1, input: 5, output: 5) }
        _ = try await m.total()
        #expect(try await m.report(year).total.requests == 0)
    }
}
