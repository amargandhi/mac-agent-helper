import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Off unless asked for: INDEX_COST=quiet,many,one,grow,soon,ask as a variable or as words in the file ~/AgentHelperBuild/index-cost.
/// What reading chats costs while several agents write long ones beside thousands of old files, and how soon a message is found. All of it is made up.
/// Prints counts first: files opened, bytes read, rows, pages and transactions written. Those are the same in a debug build; times are not.
@Suite(.serialized) struct IndexCostTests {
    private static let env: [String: String] = {
        let words = (try? String(contentsOfFile: NSHomeDirectory() + "/AgentHelperBuild/index-cost", encoding: .utf8)) ?? ""
        let said = words.split(whereSeparator: \.isWhitespace).map { $0.split(separator: "=", maxSplits: 1).map(String.init) }.filter { $0.count == 2 }.map { ($0[0], $0[1]) }
        return ProcessInfo.processInfo.environment.merging(said) { a, _ in a }
    }()
    private static let asked = Set((env["INDEX_COST"] ?? "").split(separator: ",").map(String.init))
    private static func size(_ k: String, _ n: Int) -> Int { env[k].flatMap(Int.init) ?? n }
    private func p(_ s: String) { print("COST " + s) }

    // MARK: What is counted
    struct Used { var cpu = 0.0, at = 0.0, wakes = 0, opened = 0, bytes = 0, looked = 0, rows = 0, commits = 0, pages = 0, prepared = 0, written = 0 }
    private func used(_ m: UsageMac) async throws -> Used {
        var r = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        var own = rusage(); getrusage(RUSAGE_SELF, &own); func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        let read = ReadWork.now, log = Self.log(m.folder.appending(path: "db.sqlite-wal").path)
        return Used(cpu: s(own.ru_utime) + s(own.ru_stime), at: ProcessInfo.processInfo.systemUptime, wakes: Int(r.ri_pkg_idle_wkups + r.ri_interrupt_wkups), opened: read.opened, bytes: read.bytes, looked: read.looked,
                    rows: Int(try await m.context.db.run("SELECT total_changes() n").first?["n"]?.int ?? 0), commits: log.commits, pages: log.pages, written: Int(r.ri_diskio_byteswritten))
    }
    /// Pages and transactions in SQLite's side file since it was emptied. Each page has a heading of 24 bytes; the last of a transaction gives the size of the database there.
    private static func log(_ path: String) -> (pages: Int, commits: Int) {
        guard let h = FileHandle(forReadingAtPath: path), let head = try? h.read(upToCount: 32), head.count == 32 else { return (0, 0) }; defer { try? h.close() }
        func number(_ d: Data, _ i: Int) -> UInt32 { d[d.startIndex + i..<d.startIndex + i + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        let page = Int(number(head, 8)), salt = number(head, 16); var pages = 0, commits = 0, at = 32
        while true { var b = [UInt8](repeating: 0, count: 24); guard pread(h.fileDescriptor, &b, 24, off_t(at)) == 24 else { break }; let d = Data(b); guard number(d, 8) == salt else { break }
            pages += 1; if number(d, 4) != 0 { commits += 1 }; at += 24 + page }
        return (pages, commits)
    }
    private func empty(_ m: UsageMac) async throws { try await m.context.db.run("PRAGMA wal_autocheckpoint=0"); try await m.context.db.run("PRAGMA wal_checkpoint(TRUNCATE)") }
    private func say(_ what: String, _ a: Used, _ b: Used) {
        p(String(format: "%@: %.3f s processor in %.1f s (%.2f %% of a core), %d opened, %d looked at, %.2f MB read, %d rows, %d pages in %d transactions, %d wakes, %.1f MB written", what, b.cpu - a.cpu, b.at - a.at, (b.cpu - a.cpu) / max(0.001, b.at - a.at) * 100,
                 b.opened - a.opened, b.looked - a.looked, Double(b.bytes - a.bytes) / 1e6, b.rows - a.rows, b.pages - a.pages, b.commits - a.commits, b.wakes - a.wakes, Double(b.written - a.written) / 1e6))
    }

    // MARK: Made-up chats
    private static let words: [String] = (0..<20_000).map { i in let s = "bdfglmnprstvkzh".map(String.init), v = "aeiou".map(String.init); var x = i + 300, out = ""; while x > 0 { out += s[x % 15] + v[(x / 15) % 5]; x /= 75 }; return out }
    private static func text(_ seed: Int, _ n: Int) -> String {
        (0..<n).map { k in var z = UInt64(truncatingIfNeeded: seed &* 4099 &+ k) &* 0x9E3779B97F4A7C15; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z ^= z >> 27; return words[Int(z % 5 == 0 ? (z >> 8) % 20_000 : (z >> 8) % 400)] }.joined(separator: " ")
    }
    /// One step of an agent: a tool call with its answer, and on every fourth step a prompt and something said.
    private static func step(_ chat: Int, _ n: Int, _ time: Date, codex: Bool, says: String? = nil) -> String {
        let t = time.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true)) + "Z", id = "\(chat)-\(n)", output = String(repeating: "line of output \\\"\(n)\\\" ", count: n % 9 == 0 ? 900 : 90), speaks = says != nil || n % 4 == 0; var out: [String] = []
        if codex {
            if n == 0 { out.append(#"{"timestamp":"\#(t)","type":"session_meta","payload":{"id":"c\#(chat)","session_id":"c\#(chat)","cwd":"/work/Brook","source":"cli"}}"#); out.append(#"{"timestamp":"\#(t)","type":"turn_context","payload":{"model":"mint","effort":"high","cwd":"/work/Brook"}}"#) }
            if speaks { out.append(#"{"timestamp":"\#(t)","type":"response_item","payload":{"type":"message","id":"u\#(id)","role":"user","content":[{"type":"input_text","text":"\#(text(n &* 7 &+ chat, 30))"}]}}"#) }
            out.append(#"{"timestamp":"\#(t)","type":"response_item","payload":{"type":"function_call","name":"shell","call_id":"k\#(id)","arguments":"{\"command\":[\"swift\",\"build\"]}"}}"#)
            out.append(#"{"timestamp":"\#(t)","type":"response_item","payload":{"type":"function_call_output","call_id":"k\#(id)","output":"\#(output)"}}"#)
            let k = n + 1; out.append(#"{"timestamp":"\#(t)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(k * 900),"cached_input_tokens":\#(k * 700),"output_tokens":\#(k * 40),"reasoning_output_tokens":\#(k * 10),"total_tokens":\#(k * 940)},"last_token_usage":{"input_tokens":900,"cached_input_tokens":700,"output_tokens":40,"reasoning_output_tokens":10,"total_tokens":940}}}}"#)
            if speaks { out.append(#"{"timestamp":"\#(t)","type":"response_item","payload":{"type":"message","id":"a\#(id)","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"\#(says ?? text(n &* 11 &+ chat, 90))"}]}}"#) }
        } else {
            func line(_ type: String, _ uuid: String, _ message: String, _ more: String = "") -> String { #"{"parentUuid":null,"isSidechain":false,"type":"\#(type)","uuid":"\#(uuid)","sessionId":"s\#(chat)","turnOrigin":"human","cwd":"/work/Park","version":"2.1.0","timestamp":"\#(t)",\#(more)"message":\#(message)}"# }
            let usage = #""usage":{"input_tokens":12,"cache_read_input_tokens":\#(n % 90_000),"cache_creation_input_tokens":300,"output_tokens":\#(100 + n % 700)}"#
            if speaks { out.append(line("user", "u\(id)", #"{"role":"user","content":"\#(text(n &* 7 &+ chat, 30))"}"#)) }
            out.append(line("assistant", "t\(id)", #"{"id":"m\#(id)","model":"amber","role":"assistant","stop_reason":"tool_use",\#(usage),"content":[{"type":"tool_use","id":"k\#(id)","name":"Edit","input":{"file_path":"/work/Park/Sources/File\#(n % 1500).swift","old_string":"a","new_string":"b"}}]}"#, #""requestId":"r\#(id)","#))
            out.append(line("user", "x\(id)", #"{"role":"user","content":[{"type":"tool_result","tool_use_id":"k\#(id)","content":"\#(output)"}]}"#, #""toolUseResult":{"stdout":"ok"},"#))
            if speaks { out.append(line("assistant", "a\(id)", #"{"id":"n\#(id)","model":"amber","role":"assistant","stop_reason":"end_turn",\#(usage),"content":[{"type":"text","text":"\#(says ?? text(n &* 11 &+ chat, 90))"}]}"#, #""requestId":"q\#(id)","#)) }
        }
        return out.joined(separator: "\n") + "\n"
    }
    private final class Chat { let n: Int, codex: Bool, url: URL; var next = 0, file: FileHandle?
        init(_ n: Int, _ m: UsageMac) { self.n = n; codex = n % 2 == 1; url = m.chats.appending(path: codex ? "2026/12/29/rollout-\(n).jsonl" : "-work-Park-\(n)/s\(n).jsonl") }
        /// Codex keeps its chat open. Claude Code opens it for each line.
        func add(_ s: String) throws {
            if codex { if file == nil { file = try FileHandle(forWritingTo: url); try file!.seekToEnd() }; try file!.write(contentsOf: Data(s.utf8)) }
            else { let h = try FileHandle(forWritingTo: url); try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8)); try h.close() }
        }
        func grow(says: String? = nil) throws { try add(IndexCostTests.step(n, next, Date(), codex: codex, says: says)); next += 1 }
    }
    private func long(_ m: UsageMac) throws -> [Chat] {
        let sizes = (Self.env["INDEX_LONG"] ?? "5,10,20,40,60").split(separator: ",").compactMap { Int($0) }
        return try sizes.enumerated().map { i, mb in
            let c = Chat(i, m); try FileManager.default.createDirectory(at: c.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var d = Data(); d.reserveCapacity(mb << 20); let began = Date().addingTimeInterval(-86400)
            while d.count < mb << 20 { d.append(contentsOf: Self.step(i, c.next, began.addingTimeInterval(Double(c.next)), codex: c.codex).utf8); c.next += 1 }
            try d.write(to: c.url); return c
        }
    }
    private func quiet(_ m: UsageMac) throws {
        let files = Self.size("INDEX_FILES", 10_000), folders = Self.size("INDEX_FOLDERS", 1500), base = at("2026-06-01T00:00:00Z")
        for f in 0..<folders { try FileManager.default.createDirectory(at: m.chats.appending(path: "old/f\(f % 50)/g\(f)"), withIntermediateDirectories: true) }
        for i in 0..<files {
            let f = i % folders, time = base.addingTimeInterval(Double(i) * 60), url = m.chats.appending(path: "old/f\(f % 50)/g\(f)/q\(i).jsonl")
            try Data(Self.step(1000 + i, 0, time, codex: i % 3 == 0).utf8).write(to: url); var t = [timeval(tv_sec: Int(time.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(time.timeIntervalSince1970), tv_usec: 0)]; utimes(url.path, &t)
        }
    }
    /// Everything read once, as after the first evening.
    private func made() async throws -> (UsageMac, [Chat]) {
        let m = try await UsageMac(), chats = try long(m); try quiet(m); try await m.engine.prepare(); try await m.context.db.run("PRAGMA wal_autocheckpoint=8000")
        let a = try await used(m); while try await m.count() {}; while await m.engine.index(deadline: 900, rest: 0, count: false) > 0 {}
        #expect(try await m.context.db.run("SELECT count(*) n FROM usage_request").first?["n"]?.int ?? 0 > 10_000)
        _ = await m.engine.joinRuns(nil, deadline: 300, rest: 0); let b = try await used(m); p(String(format: "first reading: %.1f s processor in %.1f s", b.cpu - a.cpu, b.at - a.at))
        try await empty(m); return (m, chats)
    }
    private func shape(_ db: Database) async throws -> String {
        var out: [String] = []
        for q in ["SELECT count(*) n,sum(key%100003) k,sum(output) o FROM usage_request", "SELECT count(*) n,count(DISTINCT run||mid||kind) d FROM history_messages", "SELECT count(*) n FROM history_fts_docsize", "SELECT count(*) n FROM history_files WHERE complete=1", "SELECT count(*) n FROM usage_file WHERE size>0"] {
            out.append(try await db.run(q).first!.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","))
        }
        return out.joined(separator: " | ")
    }

    // MARK: What is asked
    @Test(.enabled(if: !asked.isEmpty)) func everydayCost() async throws {
        let (m, chats) = try await made(), db = m.context.db; p(try await shape(db))
        func measured(_ what: String, _ f: () async throws -> Void) async throws { try await empty(m); let a = try await used(m); try await f(); say(what, a, try await used(m)) }
        if Self.asked.contains("quiet") {
            _ = await m.engine.countUsage(deadline: 240, rest: 0)
            for i in 1...3 { try await measured("count of everything, nothing new, \(i)") { _ = await m.engine.countUsage(deadline: 240, rest: 0, past: false) } }
            for i in 1...2 { try await measured("look at everything for the search, nothing new, \(i)") { _ = await m.engine.index(deadline: 240, rest: 0, count: false) } }
            let again = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "claude:default")], home: m.home, rest: 0)
            try await measured("a restart, nothing new: count") { _ = await again.countUsage(deadline: 240, rest: 0, past: false) }
            try await measured("a restart, nothing new: search") { _ = await again.index(deadline: 240, rest: 0, count: false) }
            let watching = Task { await m.engine.watchChats() }; while await m.engine.watch == nil { try await Task.sleep(for: .milliseconds(20)) }; try await Task.sleep(for: .seconds(70))
            try await measured("watching for 60 s, nothing new") { try await Task.sleep(for: .seconds(60)) }; watching.cancel(); await watching.value
        }
        if Self.asked.contains("ask") {
            // Where the time of one question goes, with 600 chats of today beside the old ones.
            try FileManager.default.createDirectory(at: m.chats.appending(path: "today"), withIntermediateDirectories: true)
            for i in 0..<600 { try Data(Self.step(3000 + i, 0, Date().addingTimeInterval(-3600), codex: false, says: i == 7 ? "The mark is zqpark here." : nil).utf8).write(to: m.chats.appending(path: "today/s\(3000 + i).jsonl")) }
            while try await m.count() {}; await m.engine.indexRecent(rest: 0); let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }; while await m.engine.watch == nil { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .seconds(4)); let e = m.engine, w = try #require(await e.watch), folders = await e.folders
            func time(_ what: String, _ f: () async throws -> Void) async throws {
                var t: [Double] = []; for _ in 0..<25 { let a = ProcessInfo.processInfo.systemUptime; try await f(); t.append((ProcessInfo.processInfo.systemUptime - a) * 1000); try await Task.sleep(for: .milliseconds(5)) }
                t.sort(); p(String(format: "%@: p50 %.1f ms, p95 %.1f ms", what, t[12], t[23]))
            }
            try await time("what macOS has not told yet") { _ = await w.takeNow(folders) }
            try await time("find, one chat says it") { _ = try await e.search("zqpark", limit: 6) }
            try await time("find, many say it") { _ = try await e.search("lamina", limit: 6) }
            try await time("find, nobody says it") { _ = try await e.search("zqnowhere", limit: 6) }
            try await time("before, one chat says it") { _ = try await e.past("the zqpark mark", project: nil, skip: nil, limit: 3) }
            try await time("before, four common words") { _ = try await e.past(Self.text(5, 4), project: nil, skip: nil, limit: 3) }
            try await time("what is not read yet") { _ = try await e.notRead() }
            try await time("what is said to be missing") { _ = try await e.pastGaps() }
            try await time("their names") { _ = try await db.reading { try RunTitles.find(["s3007"], $0) } }
        }
        if Self.asked.contains("many") {
            // More chats than are kept open were written to at once, and then nothing more is.
            let watching = Task { await m.engine.watchChats() }; while await m.engine.watch == nil { try await Task.sleep(for: .milliseconds(20)) }; try await Task.sleep(for: .seconds(4))
            try FileManager.default.createDirectory(at: m.chats.appending(path: "many"), withIntermediateDirectories: true)
            for i in 0..<120 { try Data(Self.step(2000 + i, 0, Date(), codex: false).utf8).write(to: m.chats.appending(path: "many/s\(2000 + i).jsonl")) }
            await m.engine.readWaiting(isOnShow: true); try await Task.sleep(for: .seconds(80))
            try await measured("60 s after 120 chats were written to at once, nothing new") { try await Task.sleep(for: .seconds(60)) }; watching.cancel(); await watching.value
        }
        if Self.asked.contains("one") {
            for (i, c) in chats.enumerated() {
                let f = { TranscriptFile(c.url.path, { var s = stat(); lstat(c.url.path, &s); return s }()) }, counter = await m.engine.usageCounter()
                try c.grow(); try await counter.changed([(f(), "claude:default")]); await m.engine.indexRecent(rest: 0)
                try await measured("ten steps in the chat of \((Int(f().size) + (1 << 19)) >> 20) MB, chat \(i)") { for _ in 0..<10 { try c.grow(); try await counter.changed([(f(), "claude:default")]); await m.engine.indexRecent(rest: 0) } }
            }
            try await measured("one new file") {
                let c = Chat(77, m); try FileManager.default.createDirectory(at: c.url.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(Self.step(77, 0, Date(), codex: c.codex).utf8).write(to: c.url)
                _ = await m.engine.countUsage(deadline: 240, rest: 0, past: false); await m.engine.indexRecent(rest: 0)
            }
        }
        if Self.asked.contains("grow") {
            for looked in [false, true] {
                let watching = Task { await m.engine.watchChats() }; while await m.engine.watch == nil { try await Task.sleep(for: .milliseconds(20)) }
                if !looked { await m.engine.unseen(gap: 15) }; try await Task.sleep(for: .seconds(5))
                let seconds = Self.size("INDEX_SECONDS", 40)
                try await measured("5 chats grow every 2 s for \(seconds) s, \(looked ? "somebody looks every 20 s" : "nobody looks")") {
                    for i in 0..<seconds / 2 { for c in chats { try c.grow() }; if looked, i % 10 == 0 { await m.engine.readWaiting(isOnShow: true) }; try await Task.sleep(for: .seconds(2)) }
                }
                watching.cancel(); await watching.value; while try await m.count() {}; await m.engine.indexRecent(rest: 0); p(try await shape(db))
            }
        }
        if Self.asked.contains("soon") {
            let n = Self.size("INDEX_LINES", 200)
            let watching = Task { await m.engine.watchChats() }; defer { watching.cancel() }; while await m.engine.watch == nil { try await Task.sleep(for: .milliseconds(20)) }
            // What was written and not found yet, oldest first. Chats are read in the order they were written, so only the oldest of each is asked for.
            final class Waiting: @unchecked Sendable { let lock = NSLock(); var left: [Int: [(word: String, at: Double)]] = [:], took: [Double] = [], done = false }
            let w = Waiting(), engine = m.engine
            let asking = Task {
                while true {
                    let first = w.lock.withLock { w.left.compactMap { k, v in v.first.map { (k, $0) } } }; if first.isEmpty, w.lock.withLock({ w.done }) { return }
                    for (chat, one) in first where try await engine.past(one.word, project: nil, skip: nil, limit: 1).first != nil {
                        let t = ProcessInfo.processInfo.systemUptime; w.lock.withLock { w.took.append(t - one.at); w.left[chat]!.removeFirst() }
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            let a = try await used(m)
            for i in 0..<n {
                let c = chats[i % chats.count], word = "zq" + String(i + 100_000, radix: 26, uppercase: false).map { $0.isNumber ? String(UnicodeScalar(UInt8(ascii: "a") + UInt8($0.wholeNumberValue!) + 10)) : String($0) }.joined() + "x\(i)"
                try c.grow(says: "The mark is \(word) here."); let t = ProcessInfo.processInfo.systemUptime; w.lock.withLock { w.left[c.n, default: []].append((word, t)) }; try await Task.sleep(for: .milliseconds(200))
            }
            w.lock.withLock { w.done = true }; let give = Task { try await Task.sleep(for: .seconds(150)); asking.cancel() }; _ = try? await asking.value; give.cancel()
            let t = w.lock.withLock { w.took }.sorted(); func at(_ q: Double) -> Double { t.isEmpty ? -1 : t[min(t.count - 1, Int(Double(t.count) * q))] }
            p(String(format: "found by past: %d of %d lines, p50 %.3f s, p95 %.3f s, p99 %.3f s, most %.3f s", t.count, n, at(0.5), at(0.95), at(0.99), t.last ?? -1)); say("while they were asked for", a, try await used(m))
            #expect(t.count == n); #expect(try await db.run("SELECT 1 FROM history_messages GROUP BY run,mid,kind HAVING count(*)>1").isEmpty); p(try await shape(db))
        }
    }
}
