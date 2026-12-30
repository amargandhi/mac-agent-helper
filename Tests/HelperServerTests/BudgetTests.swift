import Darwin
import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// What the helper may cost. The built program runs in a home of its own with made-up chats, so other tests beside this one do not count.
/// Processor time and memory are its own as macOS adds them up, not the time that passes, so a busy Mac does not change them much.
@Suite(.serialized) struct BudgetTests {
    // The owner's figures: at rest under 0.25% of one core, at most 40 MB, an answer in under 0.1 s. A test build is slower than the one that is installed.
    #if DEBUG
    static let slower = 3.0
    #else
    static let slower = 1.0
    #endif
    static let restingShare = 0.0025, restingMemory = 40.0, answer = 0.1
    /// Of one core, in the first reading. The rest of the Mac is for the person.
    static let readingShare = 0.5

    struct Use { var cpu = 0.0, wakes = 0.0, memory = 0.0, written = 0.0 }
    final class Home {
        let url = URL(fileURLWithPath: "/tmp/ahb-" + UUID().uuidString.prefix(8)), products = Bundle(for: World.self).bundleURL.deletingLastPathComponent(); let env: [String: String]; var helper: Process?
        init(chats: Int) throws {
            env = ["HOME": url.path, "CFFIXED_USER_HOME": url.path, "AGENTHELPER_HOME": url.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": url.path + "/tmp/", "LANG": "en_GB.UTF-8", "SSH_AUTH_SOCK": "/dev/null"]
            let folder = url.appending(path: ".claude/projects/-Users-made-up-Park"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: url.appending(path: "tmp"), withIntermediateDirectories: true)
            try Data(#"{"macID":"measure","macTitle":"Measure","awakeMode":"off","setupDone":true,"syncEnabled":false,"backupEnabled":false}"#.utf8).write(to: url.appending(path: "config.json"))
            // Two minutes after its first start the helper reads the public price lists, and then once a day. That took 0.2 s of processor in the 60 s this test calls rest, and it needs the internet.
            try Data(#"{"schema":"catalogue/1","entries":{},"auto":{"on":false,"changed":0,"waiting":0,"confirmed":{},"refused":[]}}"#.utf8).write(to: url.appending(path: "catalogue.json"))
            let now = Date(); for i in 0..<chats { let at = now.addingTimeInterval(-Double(i + 1) * 600), t = at.ISO8601Format()
                let text = String(repeating: "amber bridge copper delta \(i) ", count: 40)
                let lines = (0..<8).map { n in """
                    {"type":"user","uuid":"u\(i)-\(n)","sessionId":"s\(i)","timestamp":"\(t)","cwd":"/Users/made-up/Park","entrypoint":"cli","message":{"role":"user","content":"\(text)"}}
                    {"type":"assistant","uuid":"a\(i)-\(n)","sessionId":"s\(i)","requestId":"r\(i)-\(n)","timestamp":"\(t)","cwd":"/Users/made-up/Park","entrypoint":"cli","message":{"id":"m\(i)-\(n)","role":"assistant","model":"claude-opus-4-7","content":[{"type":"text","text":"\(text)"}],"usage":{"input_tokens":3,"cache_read_input_tokens":900,"cache_creation_input_tokens":20,"output_tokens":50}}}
                    """ }.joined(separator: "\n") + "\n"
                let f = folder.appending(path: "s\(i).jsonl"); try Data(lines.utf8).write(to: f); try FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: f.path) }
        }
        deinit { stop(); try? FileManager.default.removeItem(at: url) }
        func stop() { guard let p = helper else { return }; helper = nil; p.terminate(); for _ in 0..<200 where p.isRunning { usleep(100_000) }; if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        func start() async throws {
            let p = Process(); p.executableURL = products.appending(path: "agent-helperd"); try #require(FileManager.default.isExecutableFile(atPath: p.executableURL!.path))
            p.environment = env; p.currentDirectoryURL = url; p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try p.run(); helper = p
            for _ in 0..<600 { if await ask(["now"]).ok { return }; try await Task.sleep(for: .milliseconds(100)) }; throw CocoaError(.fileReadUnknown)
        }
        func ask(_ words: [String]) async -> (ok: Bool, seconds: Double, text: String) {
            let t = ProcessInfo.processInfo.systemUptime, r = await Shell.run(products.appending(path: "agentbar").path, words + ["--json"], env: env, cwd: url.path, timeout: 60)
            return (r.ok, ProcessInfo.processInfo.systemUptime - t, r.out)
        }
        func use() throws -> Use {
            let pid = try #require(helper?.processIdentifier); var r = rusage_info_v4(), b = mach_timebase_info_data_t(); mach_timebase_info(&b)
            try #require(withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } } == 0)
            let t = Double(b.numer) / Double(b.denom) / 1e9; return Use(cpu: Double(r.ri_user_time + r.ri_system_time + r.ri_child_user_time + r.ri_child_system_time) * t, wakes: Double(r.ri_interrupt_wkups), memory: Double(r.ri_phys_footprint) / 1e6, written: Double(r.ri_diskio_byteswritten) / 1e6)
        }
        func left() async -> Backlog? {
            let r = await ask(["usage", "--range", "today"]); guard r.ok, let d = (try? JSONSerialization.jsonObject(with: Data(r.text.utf8))) as? [String: Any] else { return Backlog(files: 0, counted: 0, searchable: 0, toJoin: 0, isLeft: true) }
            func find(_ x: Any) -> [String: Any]? { if let o = x as? [String: Any] { if let r = o["reading"] as? [String: Any] { return r }; return o.values.lazy.compactMap(find).first }; return (x as? [Any])?.lazy.compactMap(find).first }
            return find(d).flatMap { r in (try? JSONSerialization.data(withJSONObject: r)).flatMap { try? JSONDecoder().decode(Backlog.self, from: $0) } }
        }
    }

    @Test(.timeLimit(.minutes(6))) func whatItCosts() async throws {
        let h = try Home(chats: 300); try await h.start(); let began = ProcessInfo.processInfo.systemUptime, from = try h.use()
        // The first reading is held by its share of a core, whatever there is to do.
        while await h.left()?.isLeft == true, ProcessInfo.processInfo.systemUptime - began < 180 { try await Task.sleep(for: .seconds(2)) }
        let took = ProcessInfo.processInfo.systemUptime - began, read = try h.use()
        #expect(await h.left() == nil, "The first reading of 300 chats was not done in 3 minutes.")
        #expect((read.cpu - from.cpu) / took < Self.readingShare, "\(read.cpu - from.cpu) s of processor in \(took) s")

        try await Task.sleep(for: .seconds(20)); let a = try h.use(); try await Task.sleep(for: .seconds(60)); let b = try h.use()
        #expect((b.cpu - a.cpu) / 60 < Self.restingShare * Self.slower, "At rest: \((b.cpu - a.cpu) / 60 * 100)% of one core, \((b.wakes - a.wakes) / 60) wake-ups a second")
        #expect(b.memory < Self.restingMemory, "At rest: \(b.memory) MB")

        #expect(!FileManager.default.fileExists(atPath: h.url.appending(path: "catalogue-lists.json").path), "The price lists were read, so this was not rest.")

        for words in [["now"], ["show", "fleet"], ["usage", "--range", "30d"], ["find", "amber bridge"], ["runs"]] {
            var best = Double.infinity; for _ in 0..<7 { let r = await h.ask(words); #expect(r.ok, "\(words)"); best = min(best, r.seconds) }
            #expect(best < Self.answer * Self.slower, "\(words): \(best * 1000) ms")
        }
        print("BUDGET first reading of 300 chats \(took) s, \(read.cpu - from.cpu) s of processor. At rest \((b.cpu - a.cpu) / 60 * 100)% of one core, \((b.wakes - a.wakes) / 60) wake-ups a second, \(b.memory) MB, \((b.written - a.written) * 1000) KB written in a minute")
        withExtendedLifetime(h) {}
    }
}
