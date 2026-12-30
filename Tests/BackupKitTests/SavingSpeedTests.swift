#if !DEBUG
import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Measurements, not checks: saving 7,000 made-up chats of 3.4 GB together. Clones, so they take next to no room.
@Suite(.serialized) struct SavingSpeedTests {
    private static func info() -> rusage_info_v4 { var r = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; return r }
    static func measure(_ what: String, _ n: Int = 1, _ f: () async throws -> Void) async rethrows {
        func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
        let a = info(), p = cpu(), t = ProcessInfo.processInfo.systemUptime; for _ in 0..<n { try await f() }; let b = info(), d = Double(n), took = (ProcessInfo.processInfo.systemUptime - t) * 1000 / d, work = (cpu() - p) * 1000 / d
        print("SPEED \(what): " + String(format: "%.1f ms, %.1f ms processor, %.2f MB read, %.2f MB written, most memory %.0f MB", took, work, Double(b.ri_diskio_bytesread - a.ri_diskio_bytesread) / 1e6 / d, Double(b.ri_diskio_byteswritten - a.ri_diskio_byteswritten) / 1e6 / d, Double(b.ri_lifetime_max_phys_footprint) / 1e6))
    }
    static func time(_ what: String, _ n: Int, _ f: () -> Void) { let t = ProcessInfo.processInfo.systemUptime; for _ in 0..<n { f() }; print("SPEED \(what): " + String(format: "%.1f ms", (ProcessInfo.processInfo.systemUptime - t) * 1000 / Double(n))) }
    private static func chat(_ seed: Int, _ size: Int) -> Data {
        var d = Data(), n = 0; let big = String(repeating: "0123456789 abcdef /usr/lib/x ", count: 140) + "\(seed)"
        while d.count < size { n += 1; d += Data((n % 8 < 2 ? CopyRig.said("\(seed) \(n) " + String(repeating: "word\(n % 97) ", count: 80), user: n % 8 == 0) : #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"\#(big)"}]}}"# + "\n").utf8) }; return d
    }
    private func fill(_ r: CopyRig) throws -> Int64 {
        let fm = FileManager.default, folder = r.home.appending(path: ".claude/projects"); try fm.createDirectory(at: folder, withIntermediateDirectories: true); var all: Int64 = 0
        for (size, kinds, copies) in [(50_000, 60, 100), (1_000_000, 30, 30), (20_000_000, 5, 20)] { for k in 0..<kinds {
            let one = r.top.appending(path: "made"); try Self.chat(size / 1000 + k, size).write(to: one)
            for c in 0..<copies { let f = folder.appending(path: "p\((k * 31 + c) % 180)"); try fm.createDirectory(at: f, withIntermediateDirectories: true); guard clonefile(one.path, f.appending(path: "c\(size)-\(k)-\(c).jsonl").path, 0) == 0 else { throw POSIXError(.EIO) }; all += Int64(size) }; try fm.removeItem(at: one) } }
        return all
    }
    @Test(.timeLimit(.minutes(9)), arguments: ["light", "all"]) func aRound(_ level: String) async throws {
        let r = try await CopyRig(); try await r.on(["history.level": .string(level)]); let size = try fill(r), e = r.engine(); print("SPEED \(level): 7,000 files, \(size / 1_000_000) MB")
        await Self.measure("\(level): saving all of it") { #expect(quiet(await e.run("asked"))) }
        func sizes(_ u: URL) -> (n: Int, b: Int) { let w = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey]); var n = 0, b = 0; while let f = w?.nextObject() as? URL { if let s = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { n += 1; b += s } }; return (n, b) }
        let p = sizes(r.archive.appending(path: "parts")), l = sizes(r.archive.appending(path: "lists")); print("SPEED \(level): \(p.n) pieces of \(p.b / 1_000_000) MB, \(l.n) lists of \(l.b / 1_000_000) MB")
        await Self.measure("\(level): a round when nothing changed", 3) { r.clock += 60; #expect(quiet(await e.run("time"))) }
        await Self.measure("\(level): what the app asks each minute", 20) { _ = await e.status() }
        for i in 0..<60 { r.clock += 60; try r.append(".claude/projects/p0/c50000-0-0.jsonl", CopyRig.said("more \(i)")); _ = await e.run("time") }
        r.clock += 60; try r.append(".claude/projects/p0/c50000-0-0.jsonl", CopyRig.said("last")); await Self.measure("\(level): a round with one new line, after 60 such rounds") { #expect(quiet(await e.run("time"))) }
        let l2 = sizes(r.archive.appending(path: "lists")); print("SPEED \(level): now \(l2.n) lists of \(l2.b / 1_000_000) MB")
        await Self.measure("\(level): a round when nothing changed, after 60 such rounds", 3) { r.clock += 60; #expect(quiet(await e.run("time"))) }
        let o = try CopyFolder(url: r.archive).open(), ledger = CopyLedger(db: r.db), place = "ssd"
        try await Self.measure("\(level): of that, reading the lists on the drive", 3) { _ = try CopyRun.onDrive(o, "pro") }
        try await Self.measure("\(level): of that, reading our own list once", 3) { _ = try await ledger.all(place: place, mac: "pro") }
        Self.time("\(level): of that, looking through the folders of the tools", 3) { _ = CopyScan(home: r.home, claude: [], plan: HistoryPlan()) }
        if level == "light", let c = try await ledger.all(place: place, mac: "pro").first { for i in 0..<3000 { var x = c; x.id = Copy.newID(); try o.write(CopyList(mac: "pro", at: r.clock.addingTimeInterval(Double(i) / 100), copies: [x], removed: [])) }; r.clock += 60; _ = await e.run("time"); r.clock += 60
            await Self.measure("\(level): a round when nothing changed, with 3,000 more lists", 3) { r.clock += 60; _ = await e.run("time") } }
        r.clock += 2 * 86400; await Self.measure("\(level): the first round of a day, nothing changed") { #expect(quiet(await e.run("time"))) }
    }
}
#endif
