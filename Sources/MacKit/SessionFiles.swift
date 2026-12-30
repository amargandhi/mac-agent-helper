import Foundation
import HelperCore

/// Reads which chat belongs to which process. Never opens a login or key file.
enum SessionFiles {
    struct ClaudeRecord: Decodable, Equatable, Sendable {
        var pid: Int32?; var sessionId: String?; var cwd: String?; var status: String?; var statusAt: Date?
        var waitingFor: String?               // with status "waiting", what it waits on, such as "permission prompt" or "dialog open"
        enum CodingKeys: String, CodingKey { case pid, sessionId, cwd, status, updatedAt, statusUpdatedAt, waitingFor }
        /// Each field on its own: a status in a form not known here says nothing about whose chat it is.
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            pid = try? c.decode(Int32.self, forKey: .pid); sessionId = try? c.decode(String.self, forKey: .sessionId); cwd = try? c.decode(String.self, forKey: .cwd); status = try? c.decode(String.self, forKey: .status)
            waitingFor = try? c.decode(String.self, forKey: .waitingFor)
            let at = (try? c.decode(Double.self, forKey: .statusUpdatedAt)) ?? (try? c.decode(Double.self, forKey: .updatedAt))
            statusAt = at.flatMap { $0 > 1e11 && $0 < 1e14 ? Date(timeIntervalSince1970: $0 / 1000) : nil }        // thousandths of a second
        }
    }

    /// Claude Code keeps `sessions/<pid>.json`. Other files in that folder are keys and are left alone.
    static func claudeRecord(pid: Int32, started: Date, homes: [URL], looks: ChatLooks = ChatLooks(), unread: () -> Void = {}) -> ClaudeRecord? {
        for h in homes {
            let f = "\(h.path)/sessions/\(pid).json"
            guard let m = Stamp(f) else { if errno != ENOENT { unread() }; continue }
            guard m.wrote >= started.addingTimeInterval(-5) else { continue }
            guard let r = looks.record(f, m), r.pid == pid else { unread(); continue }
            // From before this process began: another one had this number.
            if let at = r.statusAt, at < started.addingTimeInterval(-5) { continue }
            return r
        }
        return nil
    }
    static func claudeFolder(_ cwd: String) -> String { String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }) }

    /// Last time a Claude chat was written, and its sub-agents' own files. When it is not known which chat a process has, one that another process
    /// is known to have is never taken for it.
    static func claudeWrites(session: String?, told: Date? = nil, cwd: String, homes: [URL], looks: ChatLooks = ChatLooks(), taken: Set<String> = [], now: Date = Date(), unread: () -> Void = {}) -> (own: Date?, children: Date?) {
        var own: Date?, children: Date?
        for h in homes {
            let projects = "\(h.path)/projects"; var folder = "\(projects)/\(claudeFolder(cwd))"
            guard let session else { own = later(own, looks.newest(in: folder, depth: 0, besides: Set(taken.map { $0 + ".jsonl" }), now: now, unread: unread)); continue }
            var wrote = modified("\(folder)/\(session).jsonl", unread: unread)
            // A long folder name is shortened, and a chat stays where it began when it is taken up again from another folder.
            if wrote == nil, let there = looks.place(of: session, in: projects, told: told, now: now, unread: unread) { folder = there; wrote = modified("\(folder)/\(session).jsonl", unread: unread) }
            own = later(own, wrote); children = later(children, looks.newest(in: "\(folder)/\(session)/subagents", depth: 3, now: now, unread: unread))
        }
        return (own, children)
    }

    struct CodexHead: Equatable, Sendable { var cwd: String?; var isSubagent: Bool; var id: String? = nil; var parent: String? = nil }     // parent: the chat that started this sub-agent
    /// The first line of a Codex chat says where it runs. Only the start of the file is read.
    static func codexHead(_ path: String) -> CodexHead? {
        guard let f = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? f.close() }
        // The line also holds Codex's own instructions, so it can be long.
        var d = Data(); while d.count < 4 << 20, !d.contains(10), let more = try? f.read(upToCount: 262_144), !more.isEmpty { d.append(more) }
        guard let line = d.split(separator: 10, maxSplits: 1).first,
              let o = try? JSONDepth.safeObject(with: line) as? [String: Any], o["type"] as? String == "session_meta", let p = o["payload"] as? [String: Any] else { return nil }
        let source: Any? = (p["source"] as? [String: Any])?["subagent"] ?? (p["source"] as? String).flatMap { $0.hasPrefix("subagent") ? $0 : nil }, spawn = (source as? [String: Any])?["thread_spawn"] as? [String: Any]
        return .init(cwd: p["cwd"] as? String, isSubagent: source != nil || p["thread_source"] as? String == "subagent", id: p["id"] as? String, parent: spawn?["parent_thread_id"] as? String)
    }

    static func modified(_ path: String) -> Date? {
        var s = stat(); guard stat(path, &s) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9)
    }
    /// A missing optional session file or side file is normal. Access and I/O failures are not.
    static func modified(_ path: String, unread: () -> Void) -> Date? {
        if let date = modified(path) { return date }
        if errno != ENOENT { unread() }
        return nil
    }
    /// Tells whether a file is the one looked at before, and unchanged since.
    struct Stamp: Equatable, Sendable {
        var id: UInt64; var size: Int64; var wrote: Date
        init?(_ path: String) { var s = stat(); guard stat(path, &s) == 0 else { return nil }; self.init(s) }
        init?(open f: Int32) { var s = stat(); guard fstat(f, &s) == 0 else { return nil }; self.init(s) }
        private init(_ s: stat) { id = UInt64(s.st_ino); size = s.st_size; wrote = Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9) }
    }
    /// SQLite writes to a side file first, so both count.
    static func databaseWrite(_ path: String) -> Date? { databaseWrite(path, observed: [], unread: {}) }
    static func databaseWrite(_ path: String, observed: Set<String>, detached: [String: Date] = [:], unread: () -> Void) -> Date? {
        let side = path + "-wal"
        // A later write to the still-open file also counts if a replacement exists at its old path.
        let main = later(modified(path, unread: unread), detached[path])
        let wal = later(modified(side, unread: unread), detached[side])
        if main == nil && observed.contains(path) || wal == nil && observed.contains(side) { unread() }
        return later(main, wal)
    }
    static func later(_ a: Date?, _ b: Date?) -> Date? { guard let a else { return b }; guard let b else { return a }; return max(a, b) }
}

/// Turns a working folder into a project name.
enum ProjectName {
    static func from(_ cwd: String?, home: String = NSHomeDirectory()) -> String? { site(cwd, home: home).name }
    /// With the checkout it is in, for telling two agents in one folder.
    static func site(_ cwd: String?, home: String = NSHomeDirectory()) -> (name: String?, checkout: Checkout?) {
        guard let cwd, cwd != "/", cwd != home, !cwd.contains("/scratch-workspaces/") else { return (nil, nil) }
        guard let c = WorkFolder.checkout(cwd, home: home) else { return (Text.safe((cwd as NSString).lastPathComponent, max: 60), nil) }
        let owner = c.linked ? worktreeOwner(c.folder.path) : nil
        return (Text.safe(owner ?? c.folder.lastPathComponent, max: 60), c.id)
    }
    private static func worktreeOwner(_ top: String) -> String? {
        guard let s = WorkFolder.gitFile(top), let r = s.range(of: "/.git/worktrees/", options: .literal) else { return nil }
        return s[..<r.lowerBound].split(separator: "/").last.map(String.init)
    }
}
