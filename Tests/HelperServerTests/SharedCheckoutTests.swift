import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// Two agents in one checkout: the second one is told before it edits.
@Suite struct SharedCheckoutTests {
    private let here = Checkout(device: 1, file: 10), born = 1_800_000_000.25
    private func run(_ pid: Int32, _ c: Checkout?, id: String? = nil, started: Double? = nil, busy: Bool = true) -> AgentRun {
        var a = AgentRun(id: id ?? "a\(pid)", pid: pid, tool: "claude", host: "Terminal", project: "p", startedAt: Date(timeIntervalSince1970: started ?? born), cpuPercent: 0, busy: busy); a.checkout = c; return a
    }
    /// The agent is 40, run from 30, which another agent may be.
    private func who(_ line: [Int32] = [50, 40, 30], pid: Int32 = 50) -> Who {
        var p = PeerInfo(pid: pid, agent: "claude", agentPid: 40); p.line = line.map { .init(pid: $0, started: born) }; return Who(Request(id: "r", verb: "now", args: [:], caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: p)
    }

    @Test func onlySomebodyElseInTheSameCheckoutCounts() {
        func seen(_ r: [AgentRun]) -> Router.Sharing? { Router.sharing(here, who(), r) }
        #expect(seen([run(40, here)]) == nil); #expect(seen([run(40, here), run(41, here)]) == .other); #expect(seen([run(41, here, busy: false)]) == .other, "one that waits may go on at any time")
        #expect(seen([run(40, here), run(30, here)]) == nil, "the one that started it"); #expect(seen([run(41, Checkout(device: 1, file: 11)), run(42, Checkout(device: 2, file: 10)), run(43, nil)]) == nil)
        // One program with two chats there: which of them asks is not known.
        #expect(seen([run(40, here, id: "x"), run(40, here, id: "y")]) == .maybe); #expect(seen([run(40, here, id: "x", started: 5), run(40, here, id: "y", started: 5)]) == nil, "an ended program had this number")
    }
    @Test func theFirstAnswerSaysIt() async throws {
        let r = try await Rig(); defer { r.done() }; let repo = r.folder.appending(path: "repo"), sub = repo.appending(path: "a/b")
        for d in [repo.appending(path: ".git"), sub] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["60"]; p.currentDirectoryURL = sub; try p.run(); defer { p.terminate() }
        let c = try #require(WorkFolder.of(p.processIdentifier).flatMap { WorkFolder.checkout($0)?.id }); var me = PeerInfo(pid: p.processIdentifier, agent: "claude", agentPid: 40); me.line = [.init(pid: p.processIdentifier, started: born), .init(pid: 40, started: born)]
        await r.hub.desk.checkoutPatience(60); r.w.agents = [run(40, c)]; await r.fill(); let a = await r.ask("now", as: me); #expect(!a.text.contains("worktree") && a.data?["checkout_shared"] == .null)
        r.w.agents = [run(40, c), run(41, c)]; await r.hub.refreshAgents()
        for x in [await r.ask("now", as: me), await r.ask("show", as: me)] { #expect(x.text.contains("Another agent was seen here. Use a separate worktree.") && x.data?["checkout_shared"] == true, "\(x.text)"); #expect(try !x.text.contains("repo") && !String(decoding: Wire.encoder().encode(x), as: UTF8.self).contains("\(c.file)")) }
        // Too busy to look in time: it may be shared, and is never told as an all-clear. With nobody else there is nothing to say.
        await r.hub.desk.checkoutPatience(0); let late = await r.ask("now", as: me); #expect(late.text.contains("Checkout may be shared. Check recent changes.") && late.data?["checkout_shared"] == .null)
        r.w.agents = [run(40, c)]; await r.hub.refreshAgents(); #expect(await !r.ask("now", as: me).text.contains("shared")); await r.hub.desk.checkoutPatience(60); r.w.agents = [run(40, c), run(41, c)]; await r.hub.refreshAgents()
        // Not for the owner's app, another Mac's question, or one about the past.
        #expect(await !r.ask("now", as: Rig.app).text.contains("worktree")); #expect(await !r.ask("now", via: "mini").text.contains("worktree"))
    }
    @Test func theWayUpIsKept() {
        let i = SocketPeers.judge([.init(pid: 9, started: 3, path: "/x/MacAgentHelper"), .init(pid: 8, started: 2, path: "/bin/zsh"), .init(pid: 7, started: 1, path: "/x/claude")], whole: true); #expect(i.agentPid == 7 && i.line == [.init(pid: 9, started: 3), .init(pid: 8, started: 2), .init(pid: 7, started: 1)])
    }
}
