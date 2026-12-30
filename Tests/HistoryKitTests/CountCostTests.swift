import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Off unless asked for: COUNT_COST=1 as a variable or as a word in the file ~/AgentHelperBuild/count-cost. COUNT_SIZE=0.5 makes half of it.
/// What one count costs when nothing or little is new, on a made-up Mac of the owner's size: 14,000 chats in 17,000 folders.
/// Prints processor time and calls to macOS for the whole count and for each part of it, the way it was done before and as it is now.
@Suite(.serialized) struct CountCostTests {
    static let env: [String: String] = {
        let words = (try? String(contentsOfFile: NSHomeDirectory() + "/AgentHelperBuild/count-cost", encoding: .utf8)) ?? ""
        let said = words.split(whereSeparator: \.isWhitespace).map { $0.split(separator: "=", maxSplits: 1).map(String.init) }.filter { $0.count == 2 }.map { ($0[0], $0[1]) }
        return ProcessInfo.processInfo.environment.merging(said) { a, _ in a }
    }()
    private static let isAsked = env["COUNT_COST"] == "1", share = env["COUNT_SIZE"].flatMap(Double.init) ?? 1

    struct Used { var cpu = 0.0, calls = 0, wall = 0.0, memory = 0 }
    static func used() -> Used {
        var own = rusage(); getrusage(RUSAGE_SELF, &own); func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        var e = task_events_info(), n = mach_msg_type_number_t(MemoryLayout<task_events_info>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &e) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_EVENTS_INFO), $0, &n) } }
        return Used(cpu: s(own.ru_utime) + s(own.ru_stime), calls: Int(e.syscalls_unix), wall: ProcessInfo.processInfo.systemUptime, memory: Int(mstats().bytes_used))
    }
    /// The cheapest of a few times: the others had something else in them.
    @discardableResult static func part<T>(_ name: String, times: Int = 3, _ f: () async throws -> T) async rethrows -> T {
        var best = Used(cpu: .infinity), last: T?
        for _ in 0..<times { let a = used(); last = nil; last = try await f(); let b = used(); if b.cpu - a.cpu < best.cpu { best = Used(cpu: b.cpu - a.cpu, calls: b.calls - a.calls, wall: b.wall - a.wall) } }
        print(String(format: "COUNT %@: %.4f s processor, %d calls, %.3f s", name, best.cpu, best.calls, best.wall)); return last!
    }

    /// Projects with chats, sessions with agents in folders of their own, and folders full of steps with a chat in few of them.
    static func tree(_ at: URL, _ share: Double) throws -> (chats: Int, folders: Int) {
        let fm = FileManager.default; var chats = 0, folders = 0, n = 0
        func id() -> String { n += 1; return String(format: "%08x-0b5e-4c1f-8a77-%012x", n &* 2654435761 & 0xffffffff, n) }
        func folder(_ p: String) throws { try fm.createDirectory(atPath: p, withIntermediateDirectories: true); folders += 1 }
        func chat(_ p: String, _ k: Int) throws {
            let day = Date(timeIntervalSince1970: 1_767_225_600 + Double(k % 300) * 86400), text = k % 8 == 0 ? reply("c\(k)", day.ISO8601Format(), session: "s\(k)") + "\n" : "{\"type\":\"summary\",\"summary\":\"\(k)\"}\n"
            let fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0o644); guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }; defer { close(fd) }
            _ = text.withCString { write(fd, $0, strlen($0)) }; let t = timeval(tv_sec: Int(day.timeIntervalSince1970) + k, tv_usec: 0); futimes(fd, [t, t]); chats += 1
        }
        for p in 0..<Int(40 * share) {
            let project = at.path + "/projects/-Users-somebody-Developer-Project-\(p)"; try folder(project)
            for s in 0..<110 { let session = id(); try chat(project + "/\(session).jsonl", chats)
                if s % 2 == 0 { try folder(project + "/\(session)"); try folder(project + "/\(session)/subagents"); for _ in 0..<4 { try chat(project + "/\(session)/subagents/agent-\(id()).jsonl", chats) } } }
        }
        for b in 0..<Int(600 * share) {
            let brain = at.path + "/brain/\(id())/.system_generated"; try folder(brain); try folder(brain + "/logs"); try folder(brain + "/steps"); try chat(brain + "/logs/transcript.jsonl", chats)
            for s in 0..<(b % 3 == 0 ? 34 : 12) { try folder(brain + "/steps/\(s)") }
        }
        return (chats, folders)
    }

    @Test(.enabled(if: isAsked)) func partsOfOneCount() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "count-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: base) }
        let made = try Self.tree(base, Self.share); print("COUNT made \(made.chats) chats in \(made.folders) folders, \(Self.share) of the owner's")
        let m = try await UsageMac(in: base), roots = [UsageRoot(url: base.appending(path: "projects"), folder: "claude:default"), UsageRoot(url: base.appending(path: "brain"), folder: "antigravity:default")]
        let engine = HistoryEngine(m.context, roots: roots.map(\.url), usage: roots, home: m.home, rest: 0), c = await engine.usageCounter(), db = m.context.db
        try await Self.part("first count of all", times: 1) { _ = try await c.count(roots, until: .infinity, rest: 0, past: false) }
        _ = await engine.joinRuns(nil, deadline: 200)
        try await Self.part("whole count, nothing new", times: 5) { _ = try await c.count(roots, until: .infinity, rest: 0, past: false) }
        await Self.part("whole count and joining, nothing new", times: 3) { _ = await engine.countUsage(deadline: 100); _ = await engine.joinRuns(nil, deadline: 40) }
        let some = await c.newest.prefix(5).map(\.url.path); #expect(some.count == 5); var turn = 0
        for name in ["first", "again"] {
            for (i, p) in some.enumerated() { turn += 1; let h = try #require(FileHandle(forWritingAtPath: p)); try h.seekToEnd(); try h.write(contentsOf: Data((reply("g\(turn)", Date().ISO8601Format(), session: "s\(i)") + "\n").utf8)); try h.close() }
            try await Self.part("whole count, 5 chats grown (\(name))", times: 1) { _ = try await c.count(roots, until: .infinity, rest: 0, past: false) }
            await Self.part("joining after it", times: 1) { _ = await engine.joinRuns(nil, deadline: 40) }
        }
        // The same with five chats of 6,000 requests each that five agents write to, 30 requests each since the last count.
        func long(_ i: Int, _ from: Int, _ n: Int) throws {
            let p = base.path + "/projects/-Users-somebody-Developer-Project-\(i)/long\(i).jsonl", now = Date(), text = (from..<from + n).map { k in reply("L\(i)-\(k)", now.addingTimeInterval(Double(k - from - n) * (n > 100 ? 20 : 1)).ISO8601Format(), read: k * 10, session: "long\(i)") }.joined(separator: "\n") + "\n"
            if !FileManager.default.fileExists(atPath: p) { FileManager.default.createFile(atPath: p, contents: nil) }
            let h = try #require(FileHandle(forWritingAtPath: p)); try h.seekToEnd(); try h.write(contentsOf: Data(text.utf8)); try h.close()
        }
        for i in 0..<5 { try long(i, 0, 6000) }; _ = try await c.count(roots, until: .infinity, rest: 0, past: false); _ = await engine.joinRuns(nil, deadline: 100); var at = 6000
        for name in ["first", "again"] {
            for i in 0..<5 { try long(i, at, 30) }; at += 30
            try await Self.part("whole count, 5 long chats grown (\(name))", times: 1) { _ = try await c.count(roots, until: .infinity, rest: 0, past: false) }
            await Self.part("joining after it", times: 1) { _ = await engine.joinRuns(nil, deadline: 100) }
        }
        print("COUNT kept between counts: \(await c.held.folders / 1024) KB for the names in the folders, about \(await c.held.chats / 1024) KB for what is known of the chats")
        await Self.part("free memory given back") { malloc_zone_pressure_relief(nil, 0) }
        // The parts of it that ask the database, as they are there now.
        try await Self.part("who is signed in") { _ = try await c.store.signIns() }
        let signIns = try await c.store.signIns(); try await Self.part("sign-ins applied") { _ = try await c.store.apply(signIns, me: c.me) }
        try await Self.part("hours added up, none changed") { try await c.store.sumHours(me: c.me) }
        try await Self.part("chats whose model is not known, asked of the table") { _ = try await db.run("SELECT path FROM usage_file WHERE path IN (SELECT path FROM usage_file WHERE path LIKE '%/.system_generated/logs/%') AND size>=0 AND json_extract(CAST(mark AS TEXT),'$.state.nameless')=1") }
        try await Self.part("lines too long to read, asked of the table") { _ = try await db.run("SELECT sum(json_extract(CAST(mark AS TEXT),'$.long')) n,max(modified) at FROM usage_file WHERE json_extract(CAST(mark AS TEXT),'$.long')>0") }
        try await Self.part("chats that cannot be found yet") { _ = try await engine.notRead() }
        await Self.part("roots looked for") { _ = await engine.countedRoots() }
        await Self.part("what is left to do") { _ = await engine.backlog() }
        await Self.part("search index, first pass", times: 1) { while await engine.index(deadline: 100, rest: 0, count: false) > 0 {} }
        await Self.part("search index, a whole pass with nothing new", times: 2) { _ = await engine.index(deadline: 100, rest: 0, count: false) }
        try await Self.part("what was read, all from the table") { _ = try await db.run("SELECT path,size,modified,CASE WHEN path GLOB '*.zst' AND json_valid(CAST(mark AS TEXT)) THEN json_extract(CAST(mark AS TEXT),'$.tail') END stamp FROM usage_file") }
        // The old way, part by part.
        await Self.part("old: walk alone, no objects") { for r in roots { _ = OldWalk.bare(r) } }
        let lists = await Self.part("old: walk with a name, a link and a URL for each") { roots.map { OldWalk.list($0) } }
        var all = await Self.part("old: each file once") { () -> UsageFiles.Listing in var out = UsageFiles.Listing(), found: Set<UsageFiles.ID> = []; for l in lists { out.files += zip(l.files, l.ids).filter { found.insert($0.1).inserted }.map(\.0) }; return out }
        var known: [String: (size: Int64, modified: Double, stamp: String?)] = [:]; for f in all.files { known[f.file.url.path] = (f.file.size, f.file.modified, nil) }
        await Self.part("old: compared with what is known") { _ = all.files.filter { f in known[f.file.url.path].map { $0.size != f.file.size || abs($0.modified - f.file.modified) >= 0.001 } ?? true } }
        await Self.part("old: sorted for the newest 64") { _ = all.files.filter { $0.file.url.pathExtension != "db" }.sorted { $0.file.modified > $1.file.modified }.prefix(64).map(\.file) }
        await Self.part("old: a set of all paths") { _ = Set(all.files.map { $0.file.url.path }) }
        let before = Self.used().memory; known = [:]; print("COUNT old: what is known of the chats holds \((before - Self.used().memory) / 1024) KB"); all.files = []
    }
}

/// Every chat of a folder with its name, for tests that need one of them, and what the old walk answers.
extension UsageFiles {
    struct Listing: Sendable { var files: [(file: TranscriptFile, folder: String)] = [], ids: [ID] = [], notRead = 0
        var failed = 0, gap: Double?
        mutating func miss(_ modified: Double = .infinity) { notRead += 1; failed += 1; gap = max(gap ?? 0, modified) }
    }
    static func list(_ root: UsageRoot) -> Listing {
        let l = ChatWalk.look(root); return Listing(files: l.chats.map { (l.file($0), root.folder) }, ids: l.chats.map(\.id), notRead: l.notRead, failed: l.failed, gap: l.gap)
    }
}

/// The walk as it was before a folder's names were kept: the judge of the new one.
enum OldWalk {
    private static func isLink(_ path: String) -> Bool { var s = stat(); return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFLNK }
    static func bare(_ root: UsageRoot) -> Int {
        guard let path = strdup(root.url.path) else { return 0 }; defer { free(path) }; var args: [UnsafeMutablePointer<CChar>?] = [path, nil], n = 0
        guard let tree = fts_open(&args, FTS_LOGICAL | FTS_NOCHDIR, nil) else { return 0 }; defer { fts_close(tree) }
        while fts_read(tree) != nil { n += 1 }; return n
    }
    static func list(_ root: UsageRoot) -> UsageFiles.Listing {
        var out = UsageFiles.Listing(), folders: Set<UsageFiles.ID> = []
        guard root.readable else { out.notRead += 1; return out }
        if root.gravityDatabases { return databases(root) }
        guard let path = strdup(root.url.path) else { return out }; defer { free(path) }
        var args: [UnsafeMutablePointer<CChar>?] = [path, nil]
        let links = root.cowork || root.folder == UsageRoot.sampleFolder ? (FTS_PHYSICAL | FTS_COMFOLLOW) : FTS_LOGICAL
        guard let tree = fts_open(&args, links | FTS_NOCHDIR, nil) else { out.miss(); return out }; defer { fts_close(tree) }
        let prefix = root.url.path.count
        while let e = fts_read(tree) {
            let info = Int32(e.pointee.fts_info)
            if info == FTS_F {
                let n = Int(e.pointee.fts_pathlen), path: UnsafeMutablePointer<CChar> = e.pointee.fts_path
                guard n >= 6 && strcmp(path + (n - 6), ".jsonl") == 0 || n >= 10 && strcmp(path + (n - 10), ".jsonl.zst") == 0 else { continue }
            }
            let full = String(cString: e.pointee.fts_path), name = (full as NSString).lastPathComponent
            if UsageRoot.isAudit(name) { continue }
            if root.cowork || root.folder == UsageRoot.sampleFolder, e.pointee.fts_level > 0,
               !root.allows(String(full.dropFirst(prefix)), directory: info == FTS_D || info == FTS_DNR) {
                if info == FTS_D { fts_set(tree, e, FTS_SKIP) }
                continue
            }
            switch info {
            case FTS_D:
                guard e.pointee.fts_level > 0 else { continue }
                if !Clean.mayOpen(name) || isLink(full) && !URL(fileURLWithPath: full).resolvingSymlinksInPath().pathComponents.allSatisfy(Clean.mayOpen) { out.notRead += 1; fts_set(tree, e, FTS_SKIP) }
                else if name == "chunks" || !folders.insert(UsageFiles.ID(e.pointee.fts_statp.pointee)).inserted { fts_set(tree, e, FTS_SKIP) }
            case FTS_F:
                guard name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"), !isLink(full) else { continue }
                guard Clean.mayOpen(name) else { out.notRead += 1; continue }
                let s = e.pointee.fts_statp.pointee
                if name == "transcript.jsonl", TranscriptDiscovery.hasFull((full as NSString).deletingLastPathComponent) { continue }
                out.files.append((TranscriptFile(full, s), root.folder)); out.ids.append(UsageFiles.ID(s))
            case FTS_DNR, FTS_ERR, FTS_NS: out.miss()
            default: break
            }
        }
        return out
    }
    private static func databases(_ root: UsageRoot) -> UsageFiles.Listing {
        var out = UsageFiles.Listing()
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: root.url.path) else { out.miss(); return out }
        for name in files where name.hasSuffix(".db") && UUID(uuidString: String(name.dropLast(3))) != nil {
            let path = root.url.path + "/" + name
            var s = stat(), w = stat()
            guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { out.miss(); continue }
            let f = TranscriptFile(path, s)
            var size = f.size, modified = f.modified
            if lstat(path + "-wal", &w) == 0, w.st_mode & S_IFMT == S_IFREG {
                let log = TranscriptFile(path + "-wal", w)
                size += log.size; modified = max(modified, log.modified)
            }
            out.files.append((TranscriptFile(url: f.url, size: size, modified: modified), root.folder)); out.ids.append(.init(s))
        }
        return out
    }
}
