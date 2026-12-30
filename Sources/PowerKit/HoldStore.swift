import Foundation
import HelperCore

/// Saved holds, so a restarted helper takes them up again.
struct HoldStore: Sendable {
    let db: Database
    struct Saved: Sendable, Equatable { var hold: Hold; var who: String; var pidStarted: Double?; var boot: String; var agentPid: Int32? = nil; var agentStarted: Double? = nil; var paused = false; var display: Bool? = nil; var runsOut: Double? = nil }

    func prepare() async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS power_hold(id TEXT PRIMARY KEY, reason TEXT NOT NULL, by TEXT NOT NULL, proof TEXT NOT NULL, pid INTEGER, pid_started REAL, started REAL NOT NULL, until REAL NOT NULL, boot TEXT NOT NULL, who TEXT NOT NULL DEFAULT '')")
        let have = Set(try await db.run("PRAGMA table_info(power_hold)").compactMap { $0["name"]?.string })      // the agent that asked: added later
        for (c, t) in [("agent_pid", "INTEGER"), ("agent_started", "REAL"), ("paused", "INTEGER NOT NULL DEFAULT 0"), ("display", "INTEGER"), ("runs_out", "REAL")] where !have.contains(c) { try await db.run("ALTER TABLE power_hold ADD COLUMN \(c) \(t)") }
        // Earlier versions kept the owner in a table of its own.
        guard !have.contains("who") else { return }
        let old = try await !db.run("SELECT 1 FROM sqlite_master WHERE type='table' AND name='server_hold'").isEmpty
        try await db.transaction { t in
            try t.run("ALTER TABLE power_hold ADD COLUMN who TEXT NOT NULL DEFAULT ''")
            if old { try t.run("UPDATE power_hold SET who=COALESCE((SELECT who FROM server_hold WHERE server_hold.id=power_hold.id),'')") }
        }
    }
    func all() async throws -> [Saved] {
        try await db.run("SELECT * FROM power_hold ORDER BY started").compactMap { r in
            guard let id = r["id"]?.string, let started = r["started"]?.double, let until = r["until"]?.double else { return nil }
            let h = Hold(id: id, reason: r["reason"]?.string ?? "", by: r["by"]?.string ?? "", proof: r["proof"]?.string ?? "", pid: r["pid"]?.int.map(Int32.init(truncatingIfNeeded:)),
                         startedAt: Date(timeIntervalSince1970: started), until: Date(timeIntervalSince1970: until))
            return Saved(hold: h, who: r["who"]?.string ?? "", pidStarted: r["pid_started"]?.double, boot: r["boot"]?.string ?? "", agentPid: r["agent_pid"]?.int.map(Int32.init(truncatingIfNeeded:)), agentStarted: r["agent_started"]?.double, paused: r["paused"]?.int == 1, display: r["display"]?.int.map { $0 == 1 }, runsOut: r["runs_out"]?.double)
        }
    }
    func save(_ s: Saved) async throws {
        let h = s.hold
        try await db.run("INSERT OR REPLACE INTO power_hold(id,reason,by,proof,pid,pid_started,started,until,boot,agent_pid,agent_started,who,paused,display,runs_out) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                         [.text(h.id), .text(h.reason), .text(h.by), .text(h.proof), h.pid.map { .int(Int64($0)) } ?? .null, s.pidStarted.map { .real($0) } ?? .null,
                          .real(h.startedAt.timeIntervalSince1970), .real(h.until.timeIntervalSince1970), .text(s.boot), s.agentPid.map { .int(Int64($0)) } ?? .null, s.agentStarted.map { .real($0) } ?? .null, .text(s.who), .int(s.paused ? 1 : 0), s.display.map { .int($0 ? 1 : 0) } ?? .null, s.runsOut.map { .real($0) } ?? .null])
    }
    /// The engine does one thing at a time and never clears an old hold once a newer one has its id.
    func delete(_ id: String) async throws { try await db.run("DELETE FROM power_hold WHERE id=?", [.text(id)]) }
}
