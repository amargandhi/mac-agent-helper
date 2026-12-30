import Foundation
import HelperCore
import Testing
@testable import HistoryKit
@testable import HelperServer

/// A made-up Mac whose chats are really counted, for what Watch reads from the counts. No real chat is read here.
final class WatchMac {
    let id: String, folder: URL, chats: URL, context: HelperContext, engine: HistoryEngine
    init(_ id: String = "pro") async throws {
        self.id = id; folder = FileManager.default.temporaryDirectory.appending(path: "watch-" + UUID().uuidString); chats = folder.appending(path: "chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        context = HelperContext(config: try ConfigStore(url: folder.appending(path: "config.json")), db: try Database(path: folder.appending(path: "db.sqlite").path))
        try await context.config.update { $0.macID = id; $0.macTitle = id.capitalized }
        engine = HistoryEngine(context, roots: [chats], usage: [UsageRoot(url: chats, folder: "claude:default")], home: folder.path, rest: 0)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }
    /// Puts lines at the end of a chat and counts them.
    func add(_ lines: [String], to name: String = "a.jsonl") async throws {
        let f = chats.appending(path: name), text = Data((lines.joined(separator: "\n") + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: f) { try h.seekToEnd(); try h.write(contentsOf: text); try h.close() }
        else { try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try text.write(to: f) }
        try await engine.usageCounter().count(engine.countedRoots(), until: ProcessInfo.processInfo.systemUptime + 60, rest: 0)
    }
    /// A reply of Claude, `ago` seconds before `now`.
    static func reply(_ id: String, _ now: Double, ago: Double, new: Int = 0, out: Int, chat: String = "s1", agent: String? = nil, model: String = "amber") -> String {
        let time = Date(timeIntervalSince1970: now - ago).formatted(.iso8601)
        return #"{"parentUuid":null,"isSidechain":\#(agent != nil),\#(agent.map { "\"agentId\":\"\($0)\"," } ?? "")"cwd":"/work/Park","sessionId":"\#(chat)","message":{"model":"\#(model)","id":"m\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"a word that must never leave the chat"}],"usage":{"input_tokens":\#(new),"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":\#(out)}},"requestId":"r\#(id)","type":"assistant","timestamp":"\#(time)"}"#
    }
}
/// A dollar for a million tokens of amber. Nothing else has a price.
struct WatchPrices: PriceBook {
    var version: String { "test" }
    var sizeSteps: [Int] { [] }
    func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? { model == "amber" ? 1 : nil }
    func changes(from: Date, to: Date) -> [Date] { [] }
}
extension [WatchBar] { var tokens: Int { reduce(0) { $0 + $1.tokens } } }
func agent(_ n: Int, _ busy: Bool = true, tool: String = "claude", began: Double = 60) -> AgentRun {
    var a = AgentRun(id: "\(tool):\(n)", pid: Int32(n), tool: tool, host: "T3 Code", project: "Park", startedAt: Date(timeIntervalSinceNow: -began), cpuPercent: 12, busy: busy); a.product = "Claude Code"; return a
}
