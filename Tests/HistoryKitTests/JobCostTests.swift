#if !DEBUG
import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// A measurement, not a check: a made-up day of chats, read as it is written, and what that costs. The same file runs in a version without cards.
/// JOBCOST=766 swift test -c release -Xswiftc -enable-testing --filter JobCostTests
@Suite(.serialized) struct JobCostTests {
    /// Set by JobDayTests in a version with cards: where chat number i works, and what happens when the day begins and at each beat.
    nonisolated(unsafe) static var place: ((Int) -> String)?, begin: ((UsageMac) async throws -> Void)?, clock: ((Double) -> Void)?, beat: ((UsageMac, Double) async -> Void)?
    static let day = 1_777_600_000.0
    private struct Cost { var cpu = 0.0, logical = 0.0, disk = 0.0, peak = 0.0 }
    private func now() -> Cost {
        var i = rusage_info_current(); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0) } }
        var r = rusage(); getrusage(RUSAGE_SELF, &r)
        return Cost(cpu: Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6, logical: Double(i.ri_logical_writes), disk: Double(i.ri_diskio_byteswritten), peak: Double(i.ri_lifetime_max_phys_footprint))
    }
    private func time(_ t: Double) -> String { Date(timeIntervalSince1970: t).ISO8601Format(.init(includingFractionalSeconds: true)) }
    private static let words = (0..<400).map { ["river", "stone", "ladder", "copper", "window", "garden", "signal", "paper"][$0 % 8] + "\($0)" }.joined(separator: " ")
    private static func quoted(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }

    /// One chat in the pieces in which it is written: how it begins, then two steps at a time, every 21 s one step. Every third is of Codex. A test command in one of ten steps, a commit in one of 21.
    private func chat(_ i: Int, sub: Bool, of parent: Int, start: Double, steps: Int) -> (name: String, parts: [(at: Double, text: String)]) {
        let codex = !sub && i % 3 == 0, id = "0b6f1c1e-0000-4000-8000-" + String(format: "%012d", sub ? parent : i), rule = String(repeating: "Always say what was checked. ", count: 60 + i % 5)
        let cwd = Self.place?(sub ? parent : i) ?? "/Users/made-up-pro/Place\((sub ? parent : i) % 24)"
        var parts: [(at: Double, text: String)] = [], l: [String] = []
        func cut(_ t: Double) { parts.append((t, l.joined(separator: "\n") + "\n")); l = [] }
        func command(_ k: Int) -> (String, String) {
            if k % 10 == 9 { return ("swift test --filter Brook", Self.words + "\nTest run with 12 tests in 3 suites passed after 0.5 seconds.\n") }
            if k % 21 == 20 { return ("git commit -am 'a step'", "[work-\(i) \(String(format: "%07x", 0x1000000 + i * 100 + k))] a step\n 3 files changed, 10 insertions(+), 2 deletions(-)\n") }
            return ("sed -n 1,80p Sources/Brook.swift", Self.words + Self.words)
        }
        if codex {
            l.append(#"{"timestamp":"\#(time(start))","type":"session_meta","payload":{"id":"\#(id)","session_id":"\#(id)","cwd":"\#(cwd)","originator":"codex_cli_rs","cli_version":"0.150.0","model_provider":"openai","git":{"commit_hash":"\#(String(repeating: "a1", count: 20))","branch":"work-\#(i)"}}}"#)
            l.append(##"{"timestamp":"\##(time(start + 0.2))","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions for \##(cwd)\n\n\##(rule)"}]}}"##)
            l.append(turn(time(start + 0.5))); cut(start + 1)
            for k in 0..<steps { let t = start + 5 + Double(k) * 21, (command, out) = command(k)
                l.append(#"{"timestamp":"\#(time(t))","type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","id":"x\#(k)","command":["/bin/zsh","-lc",\#(Self.quoted(command))],"cwd":"\#(cwd)","status":"completed","exit_code":0,"aggregated_output":\#(Self.quoted(out))}}}"#)
                l.append(record("resp\(i)x\(k)", time(t + 1), [900 + k, 800, 0, 50, 10], thread: id, session: id))
                if k == steps - 1 { l.append(#"{"timestamp":"\#(time(t + 2))","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"done"}}"#) }
                if k % 2 == 1 || k == steps - 1 { cut(t + 3) } }
        } else {
            let base = #""isSidechain":\#(sub),\#(sub ? #""agentId":"h\#(i)","# : "")"cwd":"\#(cwd)","sessionId":"\#(id)","version":"2.1.358","gitBranch":"work-\#(i)","entrypoint":"cli""#
            l.append(#"{"parentUuid":null,\#(base),"type":"user","message":{"role":"user","content":"Please look at the brook."},"uuid":"p\#(i)","timestamp":"\#(time(start))"}"#)
            l.append(#"{"parentUuid":null,\#(base),"type":"attachment","attachment":{"type":"instructions","files":[{"type":"User","path":"/Users/made-up-pro/.claude/CLAUDE.md","content":"\#(rule)"},{"type":"Project","path":"\#(cwd)/AGENTS.md","content":"\#(rule)\#(i % 12)"},{"type":"AutoMem","path":"/m","content":\#(Self.quoted(Self.words + "\(i % 40)"))}]},"uuid":"q\#(i)","timestamp":"\#(time(start + 0.1))"}"#)
            cut(start + 1)
            for k in 0..<steps { let t = start + 5 + Double(k) * 21, (command, out) = command(k), last = k == steps - 1
                l.append(#"{"parentUuid":"x",\#(base),"message":{"model":"amber","id":"m\#(i)x\#(k)","type":"message","role":"assistant","content":[\#(last ? #"{"type":"text","text":"Done with this part."}"# : #"{"type":"tool_use","id":"toolu_\#(i)x\#(k)","name":"Bash","input":{"command":\#(Self.quoted(command)),"description":"a step"}}"#)],"stop_reason":"\#(last ? "end_turn" : "tool_use")","usage":{"input_tokens":3,"cache_read_input_tokens":90000,"cache_creation_input_tokens":400,"output_tokens":50}},"requestId":"r\#(i)x\#(k)","type":"assistant","uuid":"u\#(i)x\#(k)","timestamp":"\#(time(t))"}"#)
                if !last { l.append(#"{"parentUuid":"x",\#(base),"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_\#(i)x\#(k)","type":"tool_result","content":\#(Self.quoted(out)),"is_error":false}]},"uuid":"b\#(i)x\#(k)","timestamp":"\#(time(t + 2))","toolUseResult":{"stdout":\#(Self.quoted(out)),"stderr":"","interrupted":false}}"#) }
                if k % 2 == 1 || last { cut(t + 3) } }
        }
        return (sub ? "\(id)/subagents/agent-h\(i).jsonl" : "\(id).jsonl", parts)
    }

    @Test func aMadeUpDay() async throws {
        // 766 is 424 chats and the 342 sub-agents they start, half of them in the first turn. Sixteen hours, some ten at once, and the count and the join of the runs every five minutes.
        let n = ProcessInfo.processInfo.environment["JOBCOST"].flatMap(Int.init) ?? 24, subs = max(0, n - 424), own = n - subs, m = try await UsageMac("pro", home: "/Users/made-up-pro")
        try await Self.begin?(m)
        let counter = await m.engine.usageCounter(); try await m.count(); var bytes = 0, spent = Cost(), told = Cost()
        func start(_ i: Int) -> Double { Self.day + Double(i) * 57600 / Double(max(own, 100)) }
        struct Piece { var at: Double, chat: Int, part: Int, text: String }
        var names: [String] = [], pieces: [Piece] = []
        for i in 0..<n {
            let sub = i >= own, parent = sub ? ((i - own) * 3 + 1) % own : i, up = parent % 3 == 0 ? parent + 1 : parent
            let c = sub ? chat(i + 100_000, sub: true, of: up, start: start(up) + (i % 2 == 0 ? 40 : 500) + Double(i % 7), steps: 24) : chat(i, sub: false, of: i, start: start(i), steps: 64)
            names.append(c.name); for (k, p) in c.parts.enumerated() { pieces.append(Piece(at: p.at, chat: i, part: k, text: p.text)) }
        }
        pieces.sort { ($0.at, $0.chat, $0.part) < ($1.at, $1.chat, $1.part) }
        var next = Self.day + 300, at = 0
        func measured(_ f: () async throws -> Void) async rethrows { let a = now(); try await f(); let b = now(); spent.cpu += b.cpu - a.cpu; spent.logical += b.logical - a.logical; spent.disk += b.disk - a.disk }
        func beat() async {
            Self.clock?(next); _ = await m.engine.index(deadline: 60, rest: 0, count: false)       // the words are read by another part, and are not in the figures
            await measured { await m.engine.joinRuns(nil, deadline: 60) }
            let before = spent; if let b = Self.beat { let t = next; await measured { await b(m, t) } }; told.cpu += spent.cpu - before.cpu; next += 300
        }
        while at < pieces.count {
            while next <= pieces[at].at { await beat() }
            // What was written within five seconds is read together.
            var to = at; let end = pieces[at].at + 5; while to < pieces.count, pieces[to].at <= end { to += 1 }
            var files: [(file: TranscriptFile, folder: String)] = []; Self.clock?(pieces[to - 1].at)
            for p in pieces[at..<to] { bytes += p.text.utf8.count; if p.part == 0 { try m.write([p.text], names[p.chat], end: "") } else { try m.append(p.text, names[p.chat]) } }
            for i in Set(pieces[at..<to].map(\.chat)) { let p = m.chats.appending(path: names[i]).path; var s = stat(); lstat(p, &s); files.append((TranscriptFile(p, s), "claude:default")) }
            try await measured { try await counter.changed(files) }; at = to
        }
        for _ in 0..<4 { await beat() }
        let db = m.context.db; try await db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        let pages = try await db.run("SELECT (SELECT * FROM pragma_page_count()) p,(SELECT * FROM pragma_freelist_count()) f,(SELECT count(*) FROM usage_request) r,(SELECT count(*) FROM run_fact) c").first!
        let kept = (pages["p"]!.int! - pages["f"]!.int!) * 4096
        var rows = ""; for t in ["job_start", "job_commit", "job_test", "job_rules", "job_rule_use"] where try await !db.run("SELECT 1 x FROM sqlite_master WHERE name=?", [.text(t)]).isEmpty {
            let r = try await db.run("SELECT count(*) n FROM \(t)").first!["n"]!.int!, size = try? await db.run("SELECT sum(pgsize) z FROM dbstat WHERE name=?", [.text(t)]).first?["z"]?.int; rows += " \(t)=\(r) rows \(size ?? -1) B" }
        print("COST n=\(n) save=\(ProcessInfo.processInfo.environment["JOBSAVE"] ?? "-") read_MB=\(bytes / 1_000_000) requests=\(pages["r"]!.int!) runs=\(pages["c"]!.int!) cpu_s=\(String(format: "%.3f", spent.cpu)) of_that_book=\(String(format: "%.3f", told.cpu)) logical_MB=\(String(format: "%.1f", spent.logical / 1e6)) disk_MB=\(String(format: "%.1f", spent.disk / 1e6)) kept_B=\(kept) peak_MB=\(String(format: "%.1f", now().peak / 1e6))\(rows)")
        #expect(pages["r"]!.int! == own * 64 + subs * 24)
    }
}
#endif
