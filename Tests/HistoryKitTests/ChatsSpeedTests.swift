#if !DEBUG
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Measurements, not checks: 7,000 made-up chats of 3.4 GB together, most of it what tools returned. Clones, so they take next to no room.
@Suite(.serialized) struct ChatsSpeedTests {
    struct Used { var wall = 0.0, processor = 0.0, read = 0.0, wrote = 0.0
        static func now() -> Used { var r = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; var u = rusage(); getrusage(RUSAGE_SELF, &u)
            return Used(wall: ProcessInfo.processInfo.systemUptime, processor: Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6, read: Double(r.ri_diskio_bytesread) / 1e6, wrote: Double(r.ri_diskio_byteswritten) / 1e6) }
        static var most: Double { var r = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; return Double(r.ri_lifetime_max_phys_footprint) / 1e6 } }
    static func measure(_ what: String, _ n: Int = 1, _ f: () async throws -> Void) async rethrows {
        let a = Used.now(); for _ in 0..<n { try await f() }; let b = Used.now(), d = Double(n)
        print("SPEED \(what): " + String(format: "%.1f ms, %.1f ms processor, %.2f MB read, %.2f MB written, most memory %.0f MB", (b.wall - a.wall) * 1000 / d, (b.processor - a.processor) * 1000 / d, (b.read - a.read) / d, (b.wrote - a.wrote) / d, Used.most))
    }
    static let words = ["render", "timeline", "orchard", "bridge", "colour", "proxy", "helper", "drive", "backup", "signing", "window", "folder", "answer", "limit", "account", "sound", "caption", "export", "query", "index"]
    static func text(_ seed: Int, _ n: Int) -> String { var s = UInt64(seed &+ 77), o = ""; for _ in 0..<n { s = s &* 6364136223846793005 &+ 1442695040888963407; let w = words[Int(s >> 33) % words.count]; o += (s >> 40) % 9 == 0 ? w + String((s >> 45) % 4000) + " " : w + " " }; return o }
    /// About `size` bytes. One line in eight is somebody's words, the rest is tool results of 4 KB.
    static func chat(_ seed: Int, _ size: Int) -> Data {
        var d = Data(), n = 0, big = String(repeating: "0123456789 abcdef /usr/lib/x ", count: 140)
        big += "\(seed)"
        while d.count < size { n += 1; let id = "u\(seed)-\(n)", at = "2026-11-\(String(format: "%02d", 1 + n % 28))T10:00:00.000Z"
            if n % 8 == 1 { d += Data(#"{"type":"user","uuid":"\#(id)","sessionId":"s","cwd":"/work/film","timestamp":"\#(at)","entrypoint":"cli","message":{"role":"user","content":[{"type":"text","text":"\#(text(seed &* 1000 &+ n, 40))"}]}}"#.utf8) }
            else if n % 8 == 2 { d += Data(#"{"type":"assistant","uuid":"\#(id)","sessionId":"s","timestamp":"\#(at)","requestId":"r\#(id)","message":{"id":"m\#(id)","role":"assistant","model":"claude-opus","stop_reason":"end_turn","content":[{"type":"text","text":"\#(text(seed &* 1000 &+ n, 120))"}],"usage":{"input_tokens":5,"output_tokens":9}}}"#.utf8) }
            else { d += Data(#"{"type":"user","uuid":"\#(id)","sessionId":"s","timestamp":"\#(at)","toolUseResult":{"x":1},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"\#(big)"}]}}"#.utf8) }
            d.append(10) }
        return d
    }
    static func fill(_ folder: URL) throws -> Int64 {
        let fm = FileManager.default, top = folder.appending(path: ".made"); try fm.createDirectory(at: top, withIntermediateDirectories: true); var all: Int64 = 0
        for (size, kinds, copies) in [(50_000, 60, 100), (1_000_000, 30, 30), (20_000_000, 5, 20)] { for k in 0..<kinds {
            let one = top.appending(path: "\(size)-\(k)"); try chat(size / 1000 + k, size).write(to: one)
            for c in 0..<copies { let f = folder.appending(path: "p\((k * 31 + c) % 180)"); try fm.createDirectory(at: f, withIntermediateDirectories: true); let u = f.appending(path: UUID().uuidString.lowercased() + ".jsonl"); guard clonefile(one.path, u.path, 0) == 0 else { throw POSIXError(.EIO) }; all += Int64(size) } } }
        try fm.removeItem(at: top); return all
    }

    @Test(.timeLimit(.minutes(9))) func sevenThousandChats() async throws {
        let m = try await UsageMac("pro"), size = try Self.fill(m.chats); print("SPEED chats: 7,000 files, \(size / 1_000_000) MB")
        while await m.engine.countUsage(deadline: 240) {}
        try await Self.measure("reading all of it for finding") { while await m.engine.index(deadline: 200, rest: 0, count: false) > 0 {} }
        let db = m.folder.appending(path: "db.sqlite"); print("SPEED database: \(((try? FileManager.default.attributesOfItem(atPath: db.path)[.size] as? Int) ?? 0) / 1_000_000) MB, messages: \(try await m.context.db.run("SELECT count(*) n FROM history_messages").first?["n"]?.int ?? 0)")
        try await Self.measure("looking again when nothing changed, words only", 5) { #expect(await m.engine.index(deadline: 200, rest: 0, count: false) == 0) }
        try await Self.measure("the same with tokens", 3) { _ = await m.engine.index(deadline: 200, rest: 0, count: true) }
        for (n, q) in [("one common word", "timeline"), ("three common words", "timeline orchard bridge"), ("a rare word", "render3127"), ("a word that is nowhere", "zebrafish"), ("a part of a word", "imeli"), ("Chinese that is nowhere", "时间线"), ("24 words", Self.words.joined(separator: " "))] {
            try await Self.measure("finding \(n)", 5) { _ = try await m.engine.search(q, limit: 20) } }
        try await Self.measure("find past, five words", 5) { _ = try await m.engine.past("how did the timeline bridge colour proxy export", project: nil, skip: nil, limit: 5) }
        let big = try #require(try await m.context.db.run("SELECT path FROM history_files ORDER BY size DESC LIMIT 1").first?["path"]?.string), line = String(decoding: Self.chat(9, 100), as: UTF8.self), roots = await m.engine.countedRoots(), c = await m.engine.usageCounter()
        try await Self.measure("a new line in a chat of 20 MB, counted and read for finding", 5) {
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: big)); try h.seekToEnd(); try h.write(contentsOf: Data(line.replacingOccurrences(of: "u9-1", with: UUID().uuidString).utf8)); try h.close()
            try await c.changed([UsageFiles.one(big, roots)!]); await m.engine.indexRecent(rest: 0) }
    }
}
#endif
