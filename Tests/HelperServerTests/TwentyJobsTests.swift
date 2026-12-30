import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// A helper that counts tokens and has read nothing yet.
private struct NothingCounted: HistoryService, UsageCounting {
    func countUsage(deadline: TimeInterval) async -> Bool { true }
    func usage(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageReport {
        let p = try UsagePeriod(q, now: now); return UsageReport(query: q, from: p.from, to: p.to, zone: "UTC", hourly: p.hourly, total: UsageFigures(), coverage: UsageCoverage([.init(id: "pro", title: "Pro", complete: false, to: nil, state: .unknown)]), unpricedModels: [])
    }
    func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage { throw Failure(.failed, "not here") }
    func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) { (nil, 0, 0) }
    func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws {}
    func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws {}
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
}

/// The twenty jobs of the project’s own notes: the first command an agent types, through the built program and a real socket, against stand-ins.
@Suite struct TwentyJobsTests {
    private final class Here {}
    private static let tool = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar")
    private func say(_ r: Rig, _ words: String, as name: URL? = nil) async throws -> (text: String, code: Int32) {
        var args: [String] = [], quoted = false, word = ""
        for c in words { if c == "'" { quoted.toggle() } else if c == " ", !quoted { args.append(word); word = "" } else { word.append(c) } }
        args.append(word)
        let p = Process(), out = Pipe(), done = AsyncStream<Void>.makeStream(); p.executableURL = name ?? Self.tool; p.arguments = args
        p.environment = ["HOME": r.folder.path, "AGENTHELPER_HOME": r.folder.path, "PATH": "/usr/bin:/bin"]; p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = out
        p.terminationHandler = { _ in done.continuation.finish() }; try p.run()
        // Read while it runs. A pipe can be small, and a program that has filled one waits for ever.
        let h = out.fileHandleForReading, d = await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: h.readDataToEndOfFile()) } }; for await _ in done.stream {}
        let t = String(decoding: d, as: UTF8.self)
        return (t, p.terminationStatus)
    }
    private func rig() async throws -> Rig {
        let r = try await Rig(), now = Date()
        r.w.drives = [World.drive("int", "Macintosh HD", .internal, free: 14.6), World.drive("d1", "Shuttle", .external, free: 61), World.drive("d2", "UNAS", .network, free: 412)]
        func account(_ id: String, _ name: String, _ five: Double, _ on: [String]) -> AccountUsage {
            AccountUsage(id: "claude/" + id, provider: .claude, email: id + "@example.com", displayName: name, signedInOn: on, limits: Reading([
                LimitWindow(id: "5h", title: "5 hours", usedPercent: five, resetsAt: now.addingTimeInterval(3600), durationSeconds: 18000), LimitWindow(id: "week", title: "Week", usedPercent: 61, resetsAt: now.addingTimeInterval(200_000), durationSeconds: 604_800)], state: .live, at: now, source: "test")) }
        r.w.accounts = [account("a1", "Work", 96, ["pro"]), account("a2", "Home", 12, ["pro"])]
        let codex = StoreStatus(spec: StoreSpec(id: "codex-sessions", tool: .codex, title: "Codex chats", path: "/x"), phase: .original, rootID: nil, resolvedPath: "/x", bytes: 1_000_000_000, files: 3, keptOriginal: nil, progress: nil, health: .ok, message: "")
        let hold = Hold(id: "h_52", reason: "render", by: "codex", proof: "claimed", pid: nil, startedAt: now, until: now.addingTimeInterval(1800))
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", host: HostStats(cpuPercent: 10, load1: 1, cores: 10, memoryUsedPercent: 40, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: 1), drives: [World.drive("m", "HD", .internal, free: 400), World.drive("d2", "UNAS", .network, free: 412)], 
                                 awake: AwakeStatus(mode: .auto, modeUntil: nil, holds: [hold], otherHolders: [], awake: true, note: nil), storage: StorageStatus(roots: [], stores: [codex]),
                                 backup: BackupStatus(running: false, destination: nil, lastFinished: now.addingTimeInterval(-90_000), sources: [], health: .problem, message: "The drive is not connected."), proxy: ProxyStatus(state: .notConfigured, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: false, covers: [], message: ""),
                                 sync: SyncStatus(running: false, lastStarted: now, lastFinished: now.addingTimeInterval(-600), lastForced: nil, perPeer: [], message: ""), accounts: [account("a1", "Work", 96, ["mini"])])]
        r.w.syncState = SyncStatus(running: false, lastStarted: now, lastFinished: now.addingTimeInterval(-600), lastForced: nil, perPeer: [.init(id: "mini", reachable: true, route: nil, lastSynced: now.addingTimeInterval(-600), filesMoved: 4, bytesMoved: 1, conflicts: 0, error: nil)], message: "")
        await r.fill(); await r.hub.refreshSync(); await r.hub.refreshBackup(); return r
    }

    @Test func theFirstCommandAnswersOrSaysWhatIsMissing() async throws {
        let r = try await rig(), w = r.w, router = Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: NothingCounted(), proxy: FakeProxy(w: w))), socket = SocketServer(path: r.socket, peers: FakePeers(info: Rig.agent)) { line, peer in await router.handle(line: line, peer: peer) }; defer { socket.stop(); r.done() }; try socket.start()
        // The words an agent needs, the exit code, and the words that would mislead.
        let jobs: [(String, Int32, [String], [String])] = [
            ("show", 0, ["This Mac \"Pro\" · room for another agent: no", "400 MB below its minimum of 15 GB", "\"Work\" on Mini, Pro · 5 hours 96% used"], ["Home", "UNAS"]),
            ("fit --for ios-build --disk 40GB", 0, ["Pro", "no", "Mini"], ["hold", "booked"]),
            ("show macs", 0, ["Pro", "Mini"], []),
            ("find AH-example-never-019.mov --limit 3", 0, ["Files on a drive are not searched", "MacAgentHelper show drives"], []),
            ("show drives Shuttle", 0, ["\"Shuttle\" on Pro", "61 GB"], ["UNAS", "Next"]),
            ("show drives UNAS", 0, ["UNAS", "Pro", "Mini", "MacAgentHelper can drives"], ["Shuttle"]),
            ("show usage", 0, ["Work", "96%", "resets", "61%", "Home"], []),
            ("usage --range 7d --provider codex --by day", 0, ["Tokens and cost are unknown"], ["96%", "$0"]),
            ("show usage --at 03:00", 0, ["unknown"], ["96%"]),
            ("show holds", 0, ["h_52", "Mini"], []),
            ("find AH-old-chat-019 --limit 3", 0, ["Nothing found", "past work"], []),
            ("show sync", 0, ["Last finished 10 min ago", "Mini: reachable", "last synced 10 min ago"], ["never"]),
            ("show backup", 0, ["Nothing saved yet"], ["never"]),
            ("show storage codex", 0, ["Mini", "Codex chats"], ["Claude chats"]),
            ("show vpn", 0, ["Pro", "Mini"], ["not_configured"]),
            ("guide 'requires Xcode'", 0, ["DEVELOPER_DIR", "xcode-select -p"], []),
            ("--help blocked", 0, ["MacAgentHelper blocked", "needs-owner"], ["MacAgentHelper show          "]),
            ("show request r_review_019", 2, ["r_review_019"], ["safe to repeat"]),
            ("--help --owner", 0, ["peer-add", "sync-chats"], ["MacAgentHelper show          "]),
            ("--help setup", 0, ["MacAgentHelper setup", "setup scan"], ["MacAgentHelper show          "])]
        #expect(jobs.count == 20)
        for (i, (line, code, wanted, misleading)) in jobs.enumerated() {
            let a = try await say(r, line), missing = wanted.filter { !a.text.localizedCaseInsensitiveContains($0) }, wrong = misleading.filter(a.text.contains)
            #expect(a.code == code && missing.isEmpty && wrong.isEmpty, "Job \(i + 1), MacAgentHelper \(line): exit \(a.code), missing \(missing), misleading \(wrong)\n\(a.text)")
        }
    }

    /// Another Mac asks by the name it knows. One from before starts `agentbar` and hears that name in the answer. Everybody else reads the present name.
    @Test func anotherMacHearsTheNameItAskedBy() async throws {
        let r = try await rig(), fm = FileManager.default, folder = fm.temporaryDirectory.appending(path: UUID().uuidString); defer { r.done(); try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, peer, want) in [("MacAgentHelper", "--peer mini ", "MacAgentHelper"), ("agentbar", "--peer mini ", "agentbar"), ("agentbar", "", "MacAgentHelper"), ("MacAgentHelper", "", "MacAgentHelper")] {
            let router = r.server.router, socket = SocketServer(path: r.socket, peers: FakePeers(info: peer.isEmpty ? Rig.agent : Rig.far)) { line, who in await router.handle(line: line, peer: who) }; try socket.start(); defer { socket.stop() }
            let tool = folder.appending(path: name); try? fm.removeItem(at: tool); try fm.createSymbolicLink(at: tool, withDestinationURL: Self.tool)
            let a = try await say(r, peer + "find AH-example-never-019.mov --limit 3", as: tool)
            #expect(a.code == 0 && a.text.contains("\(want) show drives") && !a.text.contains(want == "agentbar" ? "MacAgentHelper" : "agentbar"), "\(name) \(peer): \(a.text)")
        }
    }
}
