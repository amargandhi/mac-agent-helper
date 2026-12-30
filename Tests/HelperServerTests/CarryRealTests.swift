import Foundation
import Testing
import BackupKit
import SyncKit
@testable import HelperServer
import HelperCore

/// One real way between two Macs, with made-up files, temporary homes and a helper of its own beside the installed one. Runs only when it is asked for:
/// AGENTHELPER_CARRY=carrier with AGENTHELPER_CARRY_HOME and AGENTHELPER_CARRY_PLACE on the Mac with the drive, then
/// AGENTHELPER_CARRY=sender with AGENTHELPER_CARRY_HOST, AGENTHELPER_CARRY_HOME and AGENTHELPER_CARRY_TOOL (the MacAgentHelper there) on the other one.
private let way = ProcessInfo.processInfo.environment
@Suite(.enabled(if: way["AGENTHELPER_CARRY"] != nil)) struct CarryRealTests {
    /// The real SSH link, with the command leading to the helper of this test.
    struct Way: PeerTransport {
        let link = SSHTransport(); let home: String, tool: String
        func led(_ c: [String]) -> [String] { guard let i = c.firstIndex(where: { $0.contains(".local/bin/MacAgentHelper") }) else { return c }; var c = c; c[i] = "AGENTHELPER_HOME='\(home)' exec '\(tool)' \"$@\""; return c }
        func forget() async { await link.forget() }; func open(_ h: String, timeout: TimeInterval) async -> LinkReply { await link.open(h, timeout: timeout) }
        func run(_ h: String, _ c: [String], input: String?, timeout: TimeInterval) async -> LinkReply { await link.run(h, led(c), input: input, timeout: timeout) }; func runIfOpen(_ h: String, _ c: [String], input: String?, timeout: TimeInterval) async -> LinkReply { LinkReply(status: 255, out: "", err: "", timedOut: false) }
        func fetch(_ h: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply { LinkReply(status: 1, out: "", err: "", timedOut: false) }; func stream(_ h: String, _ c: [String]) async -> LinkStream? { nil }
    }
    static func helper(_ base: URL, me: String, peer: PeerSpec, place: URL, drive: String?, _ sync: (HelperContext) -> SyncService) async throws -> (HelperServer, HelperContext, CopiesEngine) {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true); let f = try ConfigStore(url: base.appending(path: "config.json")); try await f.update { $0.startedNew = nil; $0.macID = me; $0.macTitle = me; $0.peers = [peer]; $0.defaultKeepFreeGB = 1; $0.roots = [StorageRoot(id: "nas", title: "Carry test", kind: way["AGENTHELPER_CARRY_KIND"] == "local" ? .local : .network, driveID: drive, path: place.path)] }
        let ctx = HelperContext(config: f, db: try Database(path: base.appending(path: "helper.sqlite").path)), w = World(), home = base.appending(path: "home"); try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true); w.way = Connection(.wifi)
        let copies = CopiesEngine(context: ctx, home: home, base: base, isBusy: { false }), server = try await HelperServer(ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: sync(ctx), backup: FakeBackup(w: w), history: FakeHistory(w: w), proxy: FakeProxy(w: w), copies: copies, carry: CarryEngine(context: ctx, home: home, base: base)), socket: base.appending(path: "s").path, facts: base.appending(path: "facts.json"))
        let p = SetupChange(id: "c_" + UUID().uuidString, at: Date(), by: "Owner", person: true, run: nil, what: "test", fields: [.init("history.on", before: nil, after: true), .init("history.place", before: nil, after: "nas"), .init("history.level", before: nil, after: "all")]); try await SetupStore(ctx.db).prepare(existing: false); try await SetupStore(ctx.db).save(p, keep: Set(p.fields.map(\.field))); await server.hub.refreshHost(); await server.hub.refreshNetwork(); return (server, ctx, copies)
    }
    @Test(.enabled(if: way["AGENTHELPER_CARRY"] == "carrier")) func theMacWithTheDrive() async throws {
        let base = URL(fileURLWithPath: try #require(way["AGENTHELPER_CARRY_HOME"])), place = URL(fileURLWithPath: try #require(way["AGENTHELPER_CARRY_PLACE"])); #expect(place.lastPathComponent == "AgentHelper-carry-test"); try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let (server, ctx, copies) = try await Self.helper(base, me: "home-mac", peer: PeerSpec(id: "away-mac", title: "Away", hosts: ["away-mac"]), place: place, drive: nil) { SyncEngine($0) }; defer { server.stop() }
        try await copies.check(StorageRoot(id: "nas", title: "Carry test", kind: way["AGENTHELPER_CARRY_KIND"] == "local" ? .local : .network, driveID: nil, path: place.path)); var p = CarryPlan(); p.takes = ["away-mac"]; try await p.save(ctx.db); try server.start()
        let end = base.appending(path: "end"); for _ in 0..<1800 { if FileManager.default.fileExists(atPath: end.path) { break }; try await Task.sleep(for: .milliseconds(200)) }
        let g = await server.router.s.carry!.guests(); print("CARRIED placed \(g.macs["away-mac"]?.placed as Any) waiting \(g.spool.files)"); #expect((g.macs["away-mac"]?.placed.files ?? 0) >= 5)
    }
    @Test(.enabled(if: way["AGENTHELPER_CARRY"] == "sender")) func theMacThatIsAway() async throws {
        let base = URL(fileURLWithPath: "/tmp/ahc-away-" + UUID().uuidString.prefix(6)), host = try #require(way["AGENTHELPER_CARRY_HOST"]), far = try #require(way["AGENTHELPER_CARRY_HOME"]), tool = try #require(way["AGENTHELPER_CARRY_TOOL"]), place = try #require(way["AGENTHELPER_CARRY_PLACE"]), drive = way["AGENTHELPER_CARRY_DRIVE"]; defer { try? FileManager.default.removeItem(at: base) }
        let (server, ctx, copies) = try await Self.helper(base, me: "away-mac", peer: PeerSpec(id: "home-mac", title: "Home", hosts: [host]), place: URL(fileURLWithPath: place), drive: drive) { SyncEngine($0, transport: Way(home: far, tool: tool)) }; defer { server.stop() }
        _ = await copies.status(); if let drive { try await ctx.db.run("INSERT OR REPLACE INTO copies_place VALUES('nas',?,?,NULL)", [.text(drive), .text(place)]) }
        let home = base.appending(path: "home/.claude/projects/-work-made-up"); try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        for i in 0..<5 { var s = ""; for n in 0..<(i == 4 ? 60_000 : 40) { s += #"{"type":"user","sessionId":"m\#(i)","cwd":"/work/made-up","timestamp":"2026-12-20T10:00:00Z","message":{"role":"user","content":[{"type":"text","text":"made up \#(n) \#(UUID().uuidString)"}]}}"# + "\n" }; try Data(s.utf8).write(to: home.appending(path: "m\(i).jsonl")) }
        let st = await copies.run("asked"); print("WAITING \(st.counts.waiting) connected \(st.place?.connected as Any) problems \(st.problems.count)"); #expect(st.counts.waiting == 5)
        var p = CarryPlan(); p.on = true; p.through = "home-mac"; p.limitMBps = nil; try await p.save(ctx.db); let began = Date()
        func turn() async throws { #expect(await server.router.carryIfDue(lastTry: nil, lastLook: nil).tried); _ = try await soon { await !server.hub.running("carry") } }
        try await turn(); let r = try await server.router.carryReport(); print("FIRST \(r.state) \(r.text) placed \(r.placed) left \(r.left as Any) same \(r.isSame as Any) in \(Date().timeIntervalSince(began)) s"); #expect(r.state == .done)        // on another drive than its own only the copies go: the readable folders wait for their own
        let own = r.isSame == true; #expect(r.placed.files == (own ? 10 : 5))
        // One chat goes on, and only that is sent.
        let h = try FileHandle(forWritingTo: home.appending(path: "m4.jsonl")); try h.seekToEnd(); try h.write(contentsOf: Data((#"{"type":"user","sessionId":"m4","cwd":"/work/made-up","timestamp":"2026-12-20T11:00:00Z","message":{"role":"user","content":[{"type":"text","text":"and on"}]}}"# + "\n").utf8)); try h.close(); let again = Date()
        _ = await copies.run("asked"); try await turn(); let q = try await server.router.carryReport(); print("SECOND \(q.state) placed \(q.placed) in \(Date().timeIntervalSince(again)) s"); #expect(q.state == .done); #expect(q.placed.files == (own ? 12 : 6)); #expect(q.placed.bytes - r.placed.bytes < 6_000_000)
        for i in 0..<5 { let u = home.appending(path: "m\(i).jsonl"), o = try await Shell.run("/usr/bin/shasum", ["-a", "256", u.path], timeout: 20); print("SHA \(o.out.prefix(64)) m\(i)") }
    }
}
