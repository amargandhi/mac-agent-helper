import Foundation
import Testing
import HelperCore
@testable import MacKit

/// Which chat an agent has open, from what an ordinary look reads anyway.
struct OpenChatsTests {
    private static func chat(_ id: String?, _ ago: Double = 5, parent: String? = nil, sub: Bool = false) -> AgentScanner.Chat {
        .init(path: "/x/rollout-\(id ?? "none").jsonl", wrote: Date().addingTimeInterval(-ago), head: .init(cwd: "/x", isSubagent: sub, id: id, parent: parent))
    }
    @Test func aSessionNamesItsChatOnlyWhenThereIsOne() {
        let own = Self.chat("a"), kid = Self.chat("k", parent: "a", sub: true)
        #expect(AgentScanner.only([own, kid]) == "a"); #expect(AgentScanner.only([own, Self.chat("b"), kid]) == nil); #expect(AgentScanner.only([kid]) == nil && AgentScanner.only([]) == nil)
    }
    @Test func aServerNamesTheChatOfEachRow() {
        let rows = AgentScanner.serverRuns([Self.chat("a"), Self.chat("b", 9), Self.chat("stray", sub: true)], tree: 0, now: Date())
        #expect(rows.map(\.chat) == ["a", "b", nil], "the work of a chat whose parent is not known has no name")
    }
    /// Two real programs that count as the tools here, so the files they hold open are read from macOS.
    @Test func aLookSaysWhichChatIsWhose() async throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: "open-\(UUID().uuidString)"), home = dir.appending(path: "home"); defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: home.appending(path: "sessions"), withIntermediateDirectories: true)
        let rollout = dir.appending(path: "rollout-1.jsonl"); try Data((#"{"type":"session_meta","payload":{"id":"codex-chat","cwd":"/x"}}"# + "\n").utf8).write(to: rollout)
        var all: [Process] = []; defer { all.forEach { $0.terminate() } }
        for file in [nil, rollout] {
            let p = Process(); p.executableURL = URL(filePath: "/bin/sleep"); p.arguments = ["60"]
            if let file { p.standardInput = try FileHandle(forReadingFrom: file) }; try p.run(); all.append(p)
        }
        let claude = all[0].processIdentifier, codex = all[1].processIdentifier
        try Data(#"{"pid":\#(claude),"sessionId":"claude-chat","cwd":"/x","status":"busy"}"#.utf8).write(to: home.appending(path: "sessions/\(claude).json"))
        // Not shown as children of this test, or they would count as the helper's own.
        let list = try #require(ProcessTable.list()).filter { $0.pid == claude || $0.pid == codex }.map { p in var p = p; p.parent = 1; return p }; #expect(list.count == 2)
        var s = AgentScanner(); for ago in [100.0, 0] { _ = s.notePrograms(list, Date().addingTimeInterval(-ago), path: { $0 == claude ? "/x/claude" : "/x/codex" }) }
        let scan = try #require(await s.scan(claudeHomes: [home], read: { list }, command: { _, _ in .some(.session) }))
        #expect(scan.runs.count == 2 && s.chats.count == 2, "\(scan.runs.map(\.id))")
        for r in scan.runs { #expect(s.chats[r.id] == (r.pid == claude ? "claude-chat" : "codex-chat")) }
        _ = await s.scan(claudeHomes: [home], read: { [] }); #expect(s.chats.isEmpty, "who has gone has no chat open")
    }
}
