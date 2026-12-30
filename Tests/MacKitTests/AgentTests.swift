import Foundation
import Testing
import HelperCore
@testable import MacKit

/// The bytes macOS gives for a program's arguments: a count, its path, the arguments, then the environment.
private func bytes(_ args: [String]) -> [UInt8] { withUnsafeBytes(of: Int32(args.count)) { Array($0) } + Array("/bin/x\0\0\0".utf8) + args.flatMap { Array($0.utf8) + [0] } + Array("SECRET=app-server\0app-server\0".utf8) }
private func words(_ kind: AgentRules.Kind, _ args: [String]) -> (shape: AgentRules.Shape?, seen: Int) { bytes(args).withUnsafeBytes { var w = AgentWords($0); let s = AgentRules.shape(kind, &w); return (s, w.seen) } }
private func classify(_ path: String, _ args: [String]) -> (tool: String, shape: AgentRules.Shape)? { AgentRules.kind(path: path).flatMap { k in words(k, args).shape.map { (k.tool, $0) } } }

struct AgentRuleTests {
    @Test(arguments: [
        ("/Users/a/.local/share/claude/versions/bundles/2.1.358/claude.app/Contents/MacOS/claude", ["claude"], "claude"),
        ("/Users/a/.local/share/claude/versions/2.1.300", ["claude", "-p", "fix the mcp server"], "claude"),
        ("/opt/homebrew/bin/node", ["node", "/x/node_modules/@anthropic-ai/claude-code/cli.js"], "claude"),
        ("/x/vendor/aarch64-apple-darwin/bin/codex", ["codex", "exec", "go"], "codex"),
        ("/Applications/Gemini.app/Contents/Helpers/agy", ["agy"], "antigravity"),
    ]) func findsSessions(path: String, args: [String], tool: String) {
        let c = classify(path, args)
        #expect(c?.tool == tool); #expect(c?.shape == .session)
    }
    @Test(arguments: [
        ("/Applications/Claude.app/Contents/MacOS/Claude", ["Claude"]),
        ("/x/claude.app/Contents/MacOS/claude", ["claude", "mcp", "serve"]),
        ("/x/bin/codex-code-mode-host", ["codex-code-mode-host"]),
        ("/x/vendor/aarch64-apple-darwin/bin/codex-code-mode-host", ["codex-code-mode-host", "--listen"]),
        ("/opt/homebrew/bin/node", ["node", "/x/codex.js"]),
    ]) func ignoresHelpers(path: String, args: [String]) { #expect(classify(path, args) == nil) }

    @Test func serversAreNotSessions() {
        #expect(classify("/x/codex", ["codex", "-c", "a=b", "app-server"])?.shape == .server)
        #expect(classify("/x/codex", ["codex", "exec", "app-server"])?.shape == .session && classify("/x/codex", ["codex", "--new", "exec", "app-server"])?.shape == .session && classify("/x/codex", ["codex", "--new", "x", "app-server"])?.shape == .server && classify("/x/codex", ["codex", "--new", "login"]) == nil)
        #expect(classify("/x/agy", ["agy", "--hub"])?.shape == .server)
    }
    @Test(arguments: [("claude", "Claude", "Claude Code"), ("claude", "Ghostty", "Claude Code"), ("codex", "ChatGPT", "Codex app"), ("codex", "T3 Code", "Codex CLI"),
                      ("codex", "SSH", "Codex CLI"), ("codex", "unknown", "Codex CLI"), ("antigravity", "Gemini", "Antigravity")])
    func namesWhatIsRunning(tool: String, host: String, product: String) { #expect(AgentRules.product(tool: tool, host: host) == product) }
    @Test func namesTheHostApp() {
        #expect(AgentRules.hostName(parentPaths: ["/bin/zsh", "/Applications/T3 Code (Beta).app/Contents/Frameworks/T3 Code (Beta) Helper.app/Contents/MacOS/h"]) == "T3 Code")
        #expect(AgentRules.hostName(parentPaths: ["/x/claude.app/Contents/MacOS/claude", "/Applications/Claude.app/Contents/Helpers/disclaimer"]) == "Claude")
        #expect(AgentRules.hostName(parentPaths: ["/bin/zsh", "/usr/libexec/sshd-session"]) == "SSH")
        #expect(AgentRules.hostName(parentPaths: ["/bin/zsh"]) == "unknown")
    }
    @Test func openIsNotBusy() {
        let now = Date()
        #expect(!AgentRules.busy(lastWrite: now.addingTimeInterval(-600), treeCPU: 3, now: now))
        #expect(AgentRules.busy(lastWrite: now.addingTimeInterval(-20), treeCPU: 0, now: now))
        #expect(AgentRules.busy(lastWrite: now.addingTimeInterval(-600), treeCPU: 150, now: now))    // a long build
        #expect(!AgentRules.busy(lastWrite: now.addingTimeInterval(-7200), treeCPU: 150, now: now))  // left running
    }
    @Test func whatClaudeSaysComesBeforeAWrite() {
        let now = Date(); func at(_ s: Double) -> Date { now.addingTimeInterval(-s) }
        func busy(_ status: String?, said: Double? = 12, own: Double? = 10, kids: Double? = nil, started: Double = 3600, cpu: Double = 0) -> Bool { AgentRules.claudeBusy(status: status, statusAt: said.map(at), own: own.map(at), children: kids.map(at), started: at(started), treeCPU: cpu, now: now) }
        #expect(!busy("waiting") && !busy("idle") && busy("busy", said: 9000, own: 9000), "a long quiet turn has no heartbeat")
        #expect(busy("waiting", kids: 10) && busy("idle", cpu: 80) && !busy("idle", own: 7200, cpu: 80)); #expect(busy("idle", said: 900) && busy("shell") && busy(nil) && busy("waiting", said: nil), "a chat written long after, or a word not known here: the write decides")
        #expect(!busy(nil, own: nil, started: 5) && busy(nil, own: nil, started: 5, cpu: 30) && !busy(nil, own: nil, started: 7200, cpu: 30), "having just started is not work"); #expect(!busy(nil, own: -4000), "a date in the future is no date")
    }
    /// The owner's rule, 30 December 2026: "i only want to see something here if there is a thread asking for a question or approval".
    /// Each pair is what Claude Code 2.1.358 wrote in its sessions file when driven by hand on 30 December 2026.
    @Test(arguments: [
        ("waiting", "permission prompt"),     // a Bash command to approve, and a plan to approve in plan mode
        ("waiting", "input needed"),          // AskUserQuestion
        ("waiting", "sandbox request"),
        ("waiting", "worker request"),
        ("waiting", " Permission Prompt "),
    ]) func aQuestionOrApprovalIsAsking(status: String, waitingFor: String) {
        #expect(AgentRules.claudeAsking(status: status, waitingFor: waitingFor) == true)
    }
    @Test(arguments: [
        ("waiting", "dialog open"),           // /usage, /config, /model and /resume open
        ("idle", nil), ("idle", "permission prompt"),   // at its prompt, or done with its turn, even with an old reason left behind
        ("busy", nil),
    ] as [(String, String?)]) func aDialogOrAnIdleSessionIsNotAsking(status: String, waitingFor: String?) {
        #expect(AgentRules.claudeAsking(status: status, waitingFor: waitingFor) == false)
    }
    @Test func aWaitForSomethingNotKnownIsNeverShownAsAQuestion() {
        #expect(AgentRules.claudeAsking(status: "waiting", waitingFor: nil) == nil); #expect(AgentRules.claudeAsking(status: "waiting", waitingFor: "goal proposal") == nil)
        #expect(AgentRules.claudeAsking(status: nil, waitingFor: "permission prompt") == nil, "no status, nothing known")
    }
    @Test func twoProgramsWithOneChatAreOneRow() {
        func b(_ cpu: Double, _ busy: Bool, _ mem: Int64?) -> AgentScanner.Built { var r = AgentRun(id: "a", pid: 1, tool: "claude", host: "x", project: nil, startedAt: nil, cpuPercent: cpu, busy: busy); r.load = AgentLoad(memoryBytes: mem, processes: 2, waiting: true); return .init(run: r) }
        let t = AgentScanner.together(b(5, false, 10), b(7, true, nil)).run; #expect(t.busy && t.cpuPercent == 12 && t.load?.memoryBytes == 10 && t.load?.processes == 4 && t.load?.waiting == true)
    }
    @Test func familyTreeSurvivesLoops() {
        func p(_ id: Int32, _ up: Int32) -> Proc { Proc(pid: id, parent: up, uid: 501, name: "x", started: .now) }
        let t = ProcessTable([p(10, 11), p(11, 10), p(20, 1), p(21, 20), p(22, 21)])
        #expect(t.ancestors(of: 10) == [11]); #expect(Set(t.descendants(of: 20)) == [21, 22]); #expect(t.descendants(of: 10) == [11])
    }
    @Test func nothingPastTheCommandIsLookedAt() {
        for (kind, args, shape, seen) in [
            (.codex, ["codex", "exec", "--ephemeral", "app-server"], .session, 2), (.codex, ["codex", "e", "app-server"], .session, 2), (.codex, ["codex", "--model", "x", "--", "app-server"], .session, 4),
            (.codex, ["codex", "fix the app-server"], .session, 2), (.codex, ["codex"], .session, 1), (.codex, ["codex", "--new-option", "v", "app-server", "--listen"], .server, 4), (.codex, ["codex", "-c", "login", "app-server"], .server, 4),
            (.codex, ["codex", "-c", "a", "mcp-server"], nil, 4), (.script, ["node", "worker.js", "--password", "dummy"], nil, 2), (.script, ["node", "-r", "x.js", "/a/@anthropic-ai/claude-code/cli.js", "mcp"], nil, 5),
            (.script, ["node", "--inspect", "/a/@anthropic-ai/claude-code/cli.js", "-p", "mcp"], .session, 4), (.script, ["node", "-e", "/@anthropic-ai/claude-code/"], nil, 2), (.bun, ["bun", "run", "/a/@anthropic-ai/claude-code/cli.js"], .session, 3), (.script, ["node", "run", "/a/@anthropic-ai/claude-code/cli.js"], nil, 2),
            (.claude, ["claude", "-p", "mcp"], .session, 2), (.claude, ["claude", "mcp", "serve"], nil, 2), (.agy, ["agy", "tell me about", "--hub"], .session, 2), (.languageServer, ["x", "secret"], .server, 1),
        ] as [(AgentRules.Kind, [String], AgentRules.Shape?, Int)] { let w = words(kind, args); #expect(w.shape == shape && w.seen <= seen, "\(args): \(w)") }
        for (kind, args, shape) in [
            (.agy, ["agy", "usage", "--json"], nil), (.agy, ["agy", "models"], nil), (.agy, ["agy", "login", "--status"], nil), (.agy, ["agy", "help", "usage"], nil), (.agy, ["agy", "conversations", "list"], nil),
            (.agy, ["agy"], .session), (.agy, ["agy", "-p", "usage"], .session), (.agy, ["agy", "--model", "usage"], .session), (.agy, ["agy", "tell me about usage"], .session), (.agy, ["agy", "agentview"], .session),
            (.agy, ["agy", "server", "run"], .server), (.agy, ["agy", "acp"], .server), (.agy, ["agy", "--hub", "--hub-port", "0"], .server), (.agy, ["agy", "--remote-agent"], nil), (.agy, ["agy", "--hub", "--remote-agent"], nil), (.agy, ["agy", "-p", "x", "--remote-agent"], nil), (.agy, ["agy", "-p", "--remote-agent"], .session),
            (.grok, ["/Users/a/.local/bin/grok"], .session), (.grok, ["grok", "fix it"], .session), (.grok, ["grok", "-m", "usage", "go"], .session), (.grok, ["grok", "--resume", "abc"], .session), (.grok, ["grok", "--", "usage"], .session),
            (.grok, ["grok", "usage"], nil), (.grok, ["grok", "sessions", "list"], nil), (.grok, ["grok", "export", "1"], nil), (.grok, ["grok", "cloud", "list"], nil), (.grok, ["grok", "agent", "stdio"], .server), (.grok, ["grok", "worker"], .server), (.grok, ["cursor-agent"], nil), (.grok, ["agent"], nil), (.grok, ["agent-host", "run"], nil),
            (.devin, ["devin"], .session), (.devin, ["devin", "list the files"], .session), (.devin, ["devin", "--model", "x", "-p", "hello"], .session), (.devin, ["devin", "--cloud"], nil), (.devin, ["devin", "fix it", "--cloud"], nil), (.devin, ["devin", "--", "--cloud"], .session), (.devin, ["devin", "fix it", "update"], .session),
            (.devin, ["devin", "ssh", "x"], nil), (.devin, ["devin", "cloud", "drs"], nil), (.devin, ["devin", "list"], nil), (.devin, ["devin", "worker"], nil), (.devin, ["devin", "acp"], .server), (.devin, ["devin", "acp", "--cloud"], .server),
        ] as [(AgentRules.Kind, [String], AgentRules.Shape?)] { #expect(words(kind, args).shape == shape, "\(args)") }
        #expect(AgentRules.kind(path: "/Users/a/.grok/downloads/agent-host-2.0.21-macos-aarch64") == .grok && AgentRules.kind(path: "/opt/homebrew/bin/devin") == .devin && AgentRules.kind(path: "/x/agent-host-2") == nil && AgentRules.kind(path: "/Applications/Grok Bot.app/Contents/MacOS/Grok Bot") == nil)
        #expect(AgentRules.product(tool: "grok", host: "Terminal") == "Grok Build" && AgentRules.product(tool: "devin", host: "Terminal") == "Devin CLI")
        #expect([UInt8]([1, 0]).withUnsafeBytes { var w = AgentWords($0); return AgentRules.shape(.codex, &w) } == .session)          // cut short: nothing is read past the end
        #expect(ProcInfo.command(getpid(), .claude) == .some(.some(.session))); #expect(ProcInfo.command(1, .claude) == nil)
    }
    @Test func anEmptyServerCannotBecomeLiveWorkThroughCPUAlone() async {
        for tool in ["codex", "devin", "grok"] {
            let p = Proc(pid: 40, parent: 1, uid: getuid(), name: tool, started: Date())
            var scanner = AgentScanner()
            _ = scanner.notePrograms([p], Date(), path: { _ in "/made-up/" + tool })
            let table = ProcessTable([p])
            let found = scanner.find(table, command: { _, _ in .some(.server) })
            #expect(found.count == 1)
            let runs = await scanner.liveRuns([], table)
            #expect(runs?.isEmpty == true)
        }
    }
    /// The one that worked has ended and a new one could not be looked at in time. That is not known, and it is not none.
    @Test func aNewAgentThatWasNotLookedAtIsNotCountedAsNone() async {
        let old = Date(timeIntervalSinceNow: -600), born = Date(), pid: Int32 = 900_000
        func known(_ busy: Bool) -> AgentRun { AgentRun(id: "a", pid: 40, tool: "codex", host: "T3", project: nil, startedAt: old, cpuPercent: 1, busy: busy) }
        func look(_ list: [Proc]) async -> [AgentRun]? {
            var scanner = AgentScanner(); _ = scanner.notePrograms(list, Date(), path: { $0 == pid ? "/made-up/codex" : "/made-up/other" }); let gate = DispatchSemaphore(value: 0)
            let r = await scanner.liveRuns([known(true)], ProcessTable(list), command: { _, _ in gate.wait(); return nil }, ended: { _ in false }); gate.signal(); return r      // no answer before the time is up, however busy the Mac is
        }
        let new = Proc(pid: pid, parent: 1, uid: getuid(), name: "codex", started: born), first = Proc(pid: 40, parent: 1, uid: getuid(), name: "other", started: old)
        #expect(await look([new]) == nil)
        #expect(await look([new, first])?.count == 1, "the one that still works is enough to say that some do")
        #expect(await look([Proc(pid: 40, parent: 1, uid: getuid(), name: "other", started: born), new]) == nil, "its number was used again")
        #expect(await look([])?.isEmpty == true)
    }
    @Test func aProcessThatTurnsIntoAnotherProgramIsNoticed() {
        let me = getuid(), born = Date(timeIntervalSince1970: 1_790_000_000), now = born.addingTimeInterval(1000)
        let it = ProcKey(pid: 42, started: born); func list(_ name: String) -> [Proc] { [Proc(pid: 42, parent: 1, uid: me, name: name, started: born)] }; func table(_ name: String) -> ProcessTable { ProcessTable(list(name)) }
        var s = AgentScanner(), asked = 0; func path(_ p: String?) -> (Int32) -> String? { { _ in asked += 1; return p } }
        #expect(s.notePrograms(list("zsh"), now, path: path("/bin/zsh")).isEmpty && s.find(table("zsh")).isEmpty)
        #expect(s.notePrograms(list("codex"), now.addingTimeInterval(1), path: path("/x/codex")) == [it]); #expect(s.find(table("codex"), command: { _, _ in .some(.session) }).map(\.tool) == ["codex"])
        _ = s.notePrograms(list("codex"), now.addingTimeInterval(2), path: path("/x/codex")); #expect(asked == 2, "nothing changed, nothing asked")
        #expect(s.notePrograms(list("zsh"), now.addingTimeInterval(3), path: path("/bin/zsh")).isEmpty)
        #expect(s.notePrograms(list("zsh"), now.addingTimeInterval(50), path: path("/y/zsh/claude")) == [it], "the same name with another path is noticed within forty seconds")
        var u = AgentScanner(); #expect(u.notePrograms(list("codex"), now, path: path(nil)).isEmpty); #expect(u.notePrograms(list("codex"), now.addingTimeInterval(1), path: path("/x/codex")) == [it], "a path that could not be read is asked for again")
        var tries = 0; _ = u.find(table("codex"), command: { _, _ in tries += 1; return nil }); _ = u.find(table("codex"), command: { _, _ in tries += 1; return .some(.server) }); _ = u.find(table("codex"), command: { _, _ in tries += 1; return nil }); #expect(tries == 2)
        #expect(u.notePrograms([Proc(pid: 42, parent: 1, uid: me, name: "codex", started: now)], now, path: path("/x/codex")) != [it], "the same number again is another program")
    }
    @Test func aProgramThatNeverSaysHowItStartedHoldsNothingUp() async {
        let gate = CommandGate(), free = DispatchSemaphore(value: 0), asked = Log(); func k(_ p: Int32) -> ProcKey { .init(pid: p, started: .distantPast) }
        let ask: CommandGate.Ask = { p, _ in asked.add(p); if p == 1 { free.wait() }; return .some(.session) }
        let t = Date(), a = await gate.read([(k(1), .claude), (k(2), .codex)], within: 0.2, ask); #expect(Date().timeIntervalSince(t) < 2 && !a.all && a.found.isEmpty && gate.stuck == 1)
        let b = await gate.read([(k(1), .claude), (k(2), .codex)], within: 2, ask); #expect(!b.all && b.found.keys.map(\.pid) == [2] && asked.all == [1, 2], "the stuck one is not asked again, the other is")
        free.signal(); for _ in 0..<100 where gate.stuck > 0 { try? await Task.sleep(for: .milliseconds(10)) }
        free.signal(); let c = await gate.read([(k(1), .claude)], within: 2, ask); #expect(c.all && c.found.count == 1 && gate.stuck == 0)
    }
    @Test func theFamilyIsNamedNotItsHundredsOfParts() {
        typealias M = Crowd.Member; let start = Date(), parts = (100..<500).map { M(pid: $0, parent: 50, name: "daemon\($0)") }
        let all = [M(pid: 1, parent: 0, name: "launchd"), M(pid: 50, parent: 1, name: "launchd_sim"), M(pid: 60, parent: 101, name: "deep"), M(pid: 70, parent: 1, name: "Safari"), M(pid: 71, parent: 70, name: "page"), M(pid: 80, parent: 81, name: "loop"), M(pid: 81, parent: 80, name: "loop")] + parts
        var cpu = Dictionary(uniqueKeysWithValues: parts.map { ($0.pid, 1.5) }); cpu[60] = 10; cpu[71] = 45; cpu[80] = 5
        let f = Crowd.families(all, cpu: cpu, platform: "iOS Simulator", simulatorStarted: start); #expect(f.map(\.name) == ["iOS Simulator", "Safari"] && f[0].cpuPercent == 610 && f[0].processes == 402 && f[0].isStarting(at: start.addingTimeInterval(30)) && !f[0].isStarting(at: start.addingTimeInterval(900)) && f[1].startedAt == nil)
        let counted = Crowd.families(all, cpu: nil, simulatorStarted: start); #expect(counted.map(\.name) == ["Simulator"] && counted[0].cpuKnown == false && counted[0].isStarting(at: start))
        #expect(Crowd.families([all[3]], cpu: nil).isEmpty); #expect(Family.simulator(path: "/Library/Developer/CoreSimulator/Volumes/iOS_23C54/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 26.2.simruntime/Contents/x") == "iOS Simulator" && Family.simulator(path: "/usr/libexec/x") == nil)
        #expect((Crowd.look()?.all.count ?? 0) > 50)
    }
    @Test func aFailedListChangesNothing() async {
        var s = AgentScanner(); let home = URL(filePath: "/none", directoryHint: .isDirectory)
        #expect(await s.scan(claudeHomes: [home], read: { nil }) == nil); #expect(await s.scan(claudeHomes: [home]) != nil)
        var t = s; #expect(await t.scan(claudeHomes: [home], read: { nil }) == nil); #expect(await s.scan(claudeHomes: [home])?.complete == true)
    }
    private func chat(_ path: String, _ ago: Double, id: String? = nil, parent: String? = nil, sub: Bool = false, open: Bool = false, cwd: String? = nil) -> AgentScanner.Chat { .init(path: path, wrote: Date().addingTimeInterval(-ago), head: .init(cwd: cwd ?? "/" + path, isSubagent: sub, id: id, parent: parent), turnOpen: open) }
    @Test func aWorkingSubAgentKeepsItsOwnParentWorking() {
        func runs(_ c: [AgentScanner.Chat], tree: Double = 0) -> [AgentScanner.ServerRun] { AgentScanner.serverRuns(c, tree: tree, now: Date()) }
        let old = chat("shop", 31 * 60, id: "p"), kid = chat("kid", 5, id: "k", parent: "p", sub: true), stray = chat("stray", 5, sub: true), other = chat("docs", 300, id: "d")
        #expect(runs([kid, old]).map(\.path) == ["shop"] && runs([kid, old])[0].busy && runs([kid, old])[0].first && !runs([kid, old])[0].midTurn)
        #expect(runs([stray, old]).map(\.path) == [nil] && runs([stray, old])[0].busy && runs([stray, old])[0].first)
        let two = runs([kid, other, old]); #expect(two.map(\.path) == ["docs", "shop"] && two.map(\.busy) == [false, true] && two.filter(\.first).count == 1)
        let lost = runs([stray, other]); #expect(lost.map(\.path) == ["docs", nil] && lost.map(\.busy) == [false, true] && lost.map(\.first) == [true, false])
        #expect(runs([old]).isEmpty && runs([]).isEmpty); #expect(!runs([chat("a", 5, id: "a", open: true)])[0].splits == false)
    }
    @Test func seesItself() {
        let t = ProcessTable.read()!; let me = t.byPID[getpid()]
        #expect(me?.parent == getppid()); #expect(ProcInfo.path(getpid()) != nil); #expect(ProcInfo.use(getpid())?.cpu ?? 0 > 0)
        #expect(ProcInfo.workingDirectory(getpid()) == FileManager.default.currentDirectoryPath)
    }
}

struct SessionFileTests {
    let dir = FileManager.default.temporaryDirectory.appending(path: "mackit-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    @Test func claudeWritesAreFoundForTheRightChat() throws {
        let p = dir.appending(path: "projects/-Users-a-My-App/s1/subagents"); try FileManager.default.createDirectory(at: p, withIntermediateDirectories: true)
        let old = Date().addingTimeInterval(-5000)
        func put(_ path: String, _ d: Date) throws { let u = dir.appending(path: path); try Data("{}".utf8).write(to: u); try FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: u.path) }
        func write(_ session: String?, _ cwd: String = "/Users/a/My App", taken: Set<String> = []) -> Date? { let w = SessionFiles.claudeWrites(session: session, cwd: cwd, homes: [dir], taken: taken); return SessionFiles.later(w.own, w.children) }
        try put("projects/-Users-a-My-App/s1.jsonl", old); try put("projects/-Users-a-My-App/s2.jsonl", Date())
        #expect(abs(write("s1")!.timeIntervalSince(old)) < 2)
        #expect(write(nil)!.timeIntervalSinceNow > -10); #expect(abs(write(nil, taken: ["s2"])!.timeIntervalSince(old)) < 2, "another process has s2"); #expect(write(nil, taken: ["s1", "s2"]) == nil)
        #expect(write("s2", "/somewhere/else")!.timeIntervalSinceNow > -10, "a chat stays where it began"); #expect(write("s3", "/somewhere/else") == nil)
        try put("projects/-Users-a-My-App/s1/subagents/x.jsonl", Date())
        #expect(write("s1")!.timeIntervalSinceNow > -10)
    }
    @Test func aRecordFromAnOlderProcessIsIgnored() throws {
        try FileManager.default.createDirectory(at: dir.appending(path: "sessions"), withIntermediateDirectories: true)
        try Data(#"{"pid":77,"sessionId":"s","cwd":"/a","status":"busy"}"#.utf8).write(to: dir.appending(path: "sessions/77.json"))
        #expect(SessionFiles.claudeRecord(pid: 77, started: .now.addingTimeInterval(-60), homes: [dir])?.status == "busy")
        #expect(SessionFiles.claudeRecord(pid: 77, started: .now.addingTimeInterval(600), homes: [dir]) == nil)
        func put(_ s: String) throws { try Data(s.utf8).write(to: dir.appending(path: "sessions/77.json")) }; let ms = Int(Date().timeIntervalSince1970 * 1000)
        try put(#"{"pid":77,"sessionId":"s","status":"busy","updatedAt":\#(ms - 7_200_000)}"#); #expect(SessionFiles.claudeRecord(pid: 77, started: .now.addingTimeInterval(-60), homes: [dir]) == nil, "touched since, but written by an older program with this number")
        try put(#"{"pid":77,"sessionId":"s","status":{"kind":"new"},"updatedAt":"soon"}"#); let r = SessionFiles.claudeRecord(pid: 77, started: .now.addingTimeInterval(-60), homes: [dir]); #expect(r?.sessionId == "s" && r?.status == nil && r?.statusAt == nil, "a new form of status does not lose whose chat it is")
    }
    /// A line with hundreds of lists inside each other used up the stack of a shared thread and ended the helper.
    @Test func aLineNestedTooDeeplyEndsNothing() async {
        await #expect(processExitsWith: .success) {
            let f = FileManager.default.temporaryDirectory.appending(path: "deep-\(UUID().uuidString).jsonl"); defer { try? FileManager.default.removeItem(at: f) }; let deep = String(repeating: "[", count: 490) + String(repeating: "]", count: 490)
            try Data((#"{"type":"session_meta","payload":{"cwd":"/a/b","x":"# + deep + "}}\n").utf8).write(to: f); precondition(SessionFiles.codexHead(f.path) == nil)
            try Data((#"{"type":"event_msg","payload":{"type":"task_started","turn_id":"1"}}"# + "\n" + #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"1","x":"# + deep + "}}\n").utf8).write(to: f); precondition(ChatLooks.turn(f.path, since: nil)?.open == true)
        }
    }
    @Test func whatAClaudeSessionWaitsForIsRead() throws {
        try FileManager.default.createDirectory(at: dir.appending(path: "sessions"), withIntermediateDirectories: true)
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        func asking(_ status: String, _ reason: String?) throws -> Bool? {
            let w = reason.map { #","waitingFor":"\#($0)""# } ?? ""
            try Data(#"{"pid":79,"sessionId":"s","cwd":"/a","kind":"interactive","entrypoint":"cli","status":"\#(status)"\#(w),"statusUpdatedAt":\#(ms),"updatedAt":\#(ms)}"#.utf8).write(to: dir.appending(path: "sessions/79.json"))
            let r = SessionFiles.claudeRecord(pid: 79, started: .now.addingTimeInterval(-60), homes: [dir], looks: ChatLooks())
            return AgentRules.claudeAsking(status: r?.status, waitingFor: r?.waitingFor)
        }
        #expect(try asking("waiting", "dialog open") == false, "/usage open in a terminal")
        #expect(try asking("waiting", "permission prompt") == true); #expect(try asking("waiting", "input needed") == true)
        #expect(try asking("idle", nil) == false); #expect(try asking("busy", nil) == false)
        try Data(#"{"pid":79,"sessionId":"s","status":"waiting","waitingFor":{"kind":"new"}}"#.utf8).write(to: dir.appending(path: "sessions/79.json"))
        let r = SessionFiles.claudeRecord(pid: 79, started: .now.addingTimeInterval(-60), homes: [dir], looks: ChatLooks()); #expect(r?.sessionId == "s" && r?.status == "waiting" && r?.waitingFor == nil, "a new form of reason does not lose the rest")
    }
    @Test func codexHeadTellsSubagentsApart() throws {
        let f = dir.appending(path: "r.jsonl")
        try Data((#"{"type":"session_meta","payload":{"cwd":"/a/b","source":{"subagent":{"other":"x"}}}}"# + "\n{}\n").utf8).write(to: f)
        #expect(SessionFiles.codexHead(f.path) == .init(cwd: "/a/b", isSubagent: true))
        try Data((#"{"type":"session_meta","payload":{"id":"k","cwd":"/a/b","source":{"subagent":{"thread_spawn":{"parent_thread_id":"p","depth":1}}}}}"# + "\n").utf8).write(to: f); #expect(SessionFiles.codexHead(f.path) == .init(cwd: "/a/b", isSubagent: true, id: "k", parent: "p"))
        try Data(#"{"type":"other","payload":{"cwd":"/no"}}"#.utf8).write(to: f); #expect(SessionFiles.codexHead(f.path) == nil, "not a header")
        try Data((#"{"type":"session_meta","payload":{"instructions":""# + String(repeating: "x", count: 600_000) + #"","id":"m","cwd":"/a/b","source":"cli"}}"# + "\n").utf8).write(to: f); #expect(SessionFiles.codexHead(f.path) == .init(cwd: "/a/b", isSubagent: false, id: "m"))
    }
    @Test func projectNames() throws {
        let repo = dir.appending(path: "Repo"), sub = repo.appending(path: "a/b"), tree = dir.appending(path: "wt-1")
        for d in [sub, repo.appending(path: ".git"), tree] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("gitdir: \(repo.path)/.git/worktrees/wt-1\n".utf8).write(to: tree.appending(path: ".git"))
        #expect(ProjectName.from(sub.path, home: "/none") == "Repo"); #expect(ProjectName.from(tree.path, home: "/none") == "Repo")
        // One checkout from any folder in it. A worktree and a clone of the same name are others.
        let twin = dir.appending(path: "other/Repo"); try FileManager.default.createDirectory(at: twin.appending(path: ".git"), withIntermediateDirectories: true)
        func at(_ u: URL) -> Checkout? { ProjectName.site(u.path, home: "/none").checkout }
        let one = try #require(at(repo)); #expect(at(sub) == one); #expect(at(tree) != nil && at(tree) != one); #expect(at(twin) != nil && at(twin) != one); #expect(ProjectName.site(twin.path, home: "/none").name == "Repo")
        #expect(at(URL(fileURLWithPath: "/Volumes/Archive/Films")) == nil); #expect(ChatLooks().site(sub.path, home: "/none", now: Date()).checkout == one)
        #expect(ProjectName.from("/Users/a", home: "/Users/a") == nil); #expect(ProjectName.from("/Volumes/Archive/Films", home: "/Users/a") == "Films")
    }

    @Test func quietFoldersAreNotListedAgain() throws {
        let root = dir.appending(path: "chat/subagents"), deep = root.appending(path: "workflows/w1"); try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        func put(_ u: URL, _ d: Date) throws { try Data("{}".utf8).write(to: u); try FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: u.path) }
        for i in 0..<300 { try put(root.appending(path: "a\(i).jsonl"), .now.addingTimeInterval(-5000 - Double(i))) }
        let looks = ChatLooks()
        for _ in 0..<20 { #expect(looks.newest(in: root.path, depth: 3)!.timeIntervalSinceNow < -4900) }
        #expect(looks.listings == 1)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: root.appending(path: "a0.jsonl").path)     // written again, folder unchanged
        #expect(looks.newest(in: root.path, depth: 3)!.timeIntervalSinceNow > -10); #expect(looks.listings == 1)
        try put(deep.appending(path: "new.jsonl"), .now.addingTimeInterval(60))                                                     // a new file deep down is noticed at once
        #expect(looks.newest(in: root.path, depth: 3)!.timeIntervalSinceNow > 30); #expect(looks.listings == 2)
        #expect(looks.newest(in: dir.path + "/none", depth: 0) == nil)
        let dotted = root.appending(path: "v1.2"); try FileManager.default.createDirectory(at: dotted, withIntermediateDirectories: true); try put(dotted.appending(path: "z.jsonl"), .now.addingTimeInterval(200)); #expect(looks.newest(in: root.path, depth: 3)!.timeIntervalSinceNow > 100, "a dot in a folder's name")
    }
    @Test func aCodexTurnStaysOpenUntilItEnds() throws {
        let f = dir.appending(path: "rollout-1.jsonl"), pad = String(repeating: #"{"type":"response_item","payload":{"text":"quoted \"type\":\"task_complete\""}}"# + "\n", count: 3000)
        func open(_ s: String) throws -> Bool { try Data(s.utf8).write(to: f); return ChatLooks.turn(f.path, since: nil)!.open }
        let began = #"{"type":"event_msg","payload":{"type":"task_started"}}"# + "\n", done = #"{"type":"event_msg","payload":{"type":"task_complete"}}"# + "\n", stopped = #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"# + "\n"
        #expect(try open(began + pad)); #expect(try !open(began + pad + done)); #expect(try !open(began + stopped)); #expect(try open(began + done + began)); #expect(try !open(pad))
    }
    @Test func codexEventsAreReadAsWholeLines() throws {
        let f = dir.appending(path: "rollout-3.jsonl"); func e(_ t: String, _ id: String? = nil) -> String { #"{ "timestamp": "x", "payload" : {"type" : "\#(t)"\#(id.map { #", "turn_id": "\#($0)""# } ?? "")}, "type": "event_msg" }"# + "\n" }
        func open(_ s: String) throws -> Bool? { try? FileManager.default.removeItem(at: f); try Data(s.utf8).write(to: f); return ChatLooks().codexTurnOpen(f.path) }
        #expect(try open(e("turn_started", "t")) == true && open(e("turn_started", "t") + e("turn_complete", "t")) == false && open(e("task_started") + e("turn_complete", "t")) == false)
        #expect(try open(e("turn_started", "a") + e("turn_started", "b") + e("turn_complete", "a")) == true, "the end of another turn"); #expect(try open(e("turn_started", "a") + #"{"type":"response_item","payload":{"x":{"type":"turn_complete"},"y":["task_complete"]}}"# + "\n") == true, "the same words somewhere else")
        #expect(try open(e("turn_started", "a") + String(e("turn_complete", "a").dropLast(9))) == true, "a line that is not finished")
        #expect(try open(e("turn_started", "a") + #"{"type":"event_msg","payload":{"type":"turn_complete","turn_id":"a","last_agent_message":""# + String(repeating: "y", count: 700_000) + "\"}}\n") == false, "a very long line")
        // Over several looks.
        _ = try open(e("turn_started", "a")); let looks = ChatLooks(); #expect(looks.codexTurnOpen(f.path) == true); func add(_ s: String) throws { let h = try FileHandle(forWritingTo: f); try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8)); try h.close() }
        try add(e("turn_complete", "old")); #expect(looks.codexTurnOpen(f.path) == true); try add(String(repeating: "{}\n", count: 700_000)); #expect(looks.codexTurnOpen(f.path) == true); try add(e("turn_complete", "a")); #expect(looks.codexTurnOpen(f.path) == false)
        // Another file in its place, with the same date.
        let head = { (c: String) in Data((#"{"type":"session_meta","payload":{"cwd":"\#(c)"}}"# + "\n").utf8) }, g = dir.appending(path: "rollout-4.jsonl"); try head("/one").write(to: g); let one = SessionFiles.Stamp(g.path)!; #expect(looks.codexHead(g.path, file: one.id)?.cwd == "/one")
        let n = dir.appending(path: "new"); try head("/two").write(to: n); try FileManager.default.setAttributes([.modificationDate: one.wrote], ofItemAtPath: n.path); #expect(rename(n.path, g.path) == 0); #expect(looks.codexHead(g.path, file: SessionFiles.Stamp(g.path)!.id)?.cwd == "/two")
    }
    @Test func aLongTurnStaysOpenAndOnlyNewLinesAreRead() throws {
        let f = dir.appending(path: "rollout-2.jsonl"), line = #"{"type":"response_item","payload":{"text":"0123456789012345678901234567890123456789"}}"# + "\n", pad = Data(String(repeating: line, count: 3_000_000 / line.utf8.count).utf8)
        func mark(_ s: String) -> Data { Data((#"{"type":"event_msg","payload":{"type":""# + s + "\"}}\n").utf8) }
        func add(_ d: Data) throws { let h = try FileHandle(forWritingTo: f); try h.seekToEnd(); try h.write(contentsOf: d); try h.close() }
        try (mark("task_started") + pad).write(to: f); let cold = ChatLooks(); #expect(cold.codexTurnOpen(f.path) == true && cold.turnBytes >= 3_000_000, "the start is found however far back it is")
        try add(pad); let was = cold.turnBytes; #expect(cold.codexTurnOpen(f.path) == true && cold.turnBytes - was <= Int64(pad.count) + 2000); let quiet = cold.turnBytes; #expect(cold.codexTurnOpen(f.path) == true && cold.turnBytes == quiet)
        let end = mark("task_complete"); try add(end.prefix(50)); #expect(cold.codexTurnOpen(f.path) == true); try add(end.dropFirst(50) + pad); #expect(cold.codexTurnOpen(f.path) == false, "found across two looks, and buried under later lines")
        #expect(ChatLooks().codexTurnOpen(f.path) == false); try add(mark("task_started") + line.data(using: .utf8)!); #expect(cold.codexTurnOpen(f.path) == true)
        for shift in 0..<40 { try (Data(repeating: 32, count: shift) + mark("task_started") + Data(repeating: 32, count: 262_144 - 20)).write(to: f); #expect(ChatLooks().codexTurnOpen(f.path) == true, "across two blocks") }
        try mark("task_complete").write(to: f); #expect(cold.codexTurnOpen(f.path) == false, "a shorter file is read afresh")
        try FileManager.default.removeItem(at: f); #expect(cold.codexTurnOpen(f.path) == false); #expect(ChatLooks().codexTurnOpen(dir.path) == nil, "a failed read is not the same as no turn")
    }
    @Test func theNinthFileCountsToo() throws {
        let root = dir.appending(path: "nine"); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func touch(_ i: Int, _ ago: Double) throws { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: root.appending(path: "a\(i).jsonl").path) }
        for i in 0..<9 { try Data("{}".utf8).write(to: root.appending(path: "a\(i).jsonl")); try touch(i, 500 + Double(i)) }
        let looks = ChatLooks(); #expect(looks.newest(in: root.path, depth: 0)!.timeIntervalSinceNow < -490)
        try touch(8, 0); #expect(looks.newest(in: root.path, depth: 0)!.timeIntervalSinceNow > -10); #expect(looks.listings == 1)
        try touch(8, 1); #expect(looks.newest(in: root.path, depth: 0)!.timeIntervalSinceNow > -10); #expect(looks.listings == 1)
    }
    @Test func otherToolsSessionFilesAreDatedNotRead() throws {
        let root = dir.appending(path: "grok"), one = root.appending(path: "id-1"); try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true); let looks = ChatLooks(), end = [".sqlite", ".sqlite-wal"]
        #expect(looks.newest(in: root.path, depth: 1, ending: end) == nil && looks.newest(in: "/none", depth: 1, ending: end) == nil); try Data("x".utf8).write(to: one.appending(path: "meta.json")); #expect(looks.newest(in: root.path, depth: 1, ending: end) == nil)
        try Data("x".utf8).write(to: one.appending(path: "session.sqlite-wal")); #expect((looks.newest(in: root.path, depth: 1, ending: end)?.timeIntervalSinceNow ?? -99) > -10)
    }
    @Test func recordsAndProjectsAreKeptUntilTheyChange() throws {
        try FileManager.default.createDirectory(at: dir.appending(path: "sessions"), withIntermediateDirectories: true); let f = dir.appending(path: "sessions/78.json"), looks = ChatLooks()
        func status() -> String? { SessionFiles.claudeRecord(pid: 78, started: .now.addingTimeInterval(-60), homes: [dir], looks: looks)?.status }
        try Data(#"{"pid":78,"status":"busy"}"#.utf8).write(to: f); #expect(status() == "busy" && status() == "busy"); try Data(#"{"pid":78,"status":"idle"}"#.utf8).write(to: f); #expect(status() == "idle")
        let repo = dir.appending(path: "Kept/.git"); try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true); let folder = dir.appending(path: "Kept").path, t = Date()
        #expect(looks.project(folder, home: "/none", now: t) == "Kept"); #expect(looks.project(nil, home: "/none", now: t) == nil && looks.project("/none", home: "/none", now: t) == nil)
    }
}

private final class Log: @unchecked Sendable { private let lock = NSLock(); private var list: [Int32] = []; func add(_ p: Int32) { lock.withLock { list.append(p) } }; var all: [Int32] { lock.withLock { list } } }
