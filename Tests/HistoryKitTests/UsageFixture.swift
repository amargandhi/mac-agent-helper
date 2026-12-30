import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// One made-up Mac: its own database, chat folder and home. No real chat is ever read here.
final class UsageMac {
    let id: String, folder: URL, chats: URL, context: HelperContext, engine: HistoryEngine, home: String
    init(_ id: String = "one", home: String? = nil, folderName: String = "claude:default", in base: URL? = nil) async throws {
        self.id = id; self.home = home ?? "/Users/made-up-\(id)"
        folder = base ?? FileManager.default.temporaryDirectory.appending(path: "usage-" + UUID().uuidString); chats = folder.appending(path: "chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        context = HelperContext(config: try ConfigStore(url: folder.appending(path: "config.json")), db: try Database(path: folder.appending(path: "db.sqlite").path))
        try await context.config.update { $0.macID = id; $0.macTitle = id.capitalized }
        engine = HistoryEngine(context, roots: [chats], usage: [UsageRoot(url: chats, folder: folderName)], home: self.home, rest: 0)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func write(_ lines: [String], _ name: String = "a.jsonl", end: String = "\n") throws {
        let f = chats.appending(path: name); try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + end).utf8).write(to: f)
    }
    /// At the end, wherever that is by then: two writers of one chat in a test must not write over each other, as they could between finding the end and writing.
    func append(_ text: String, _ name: String = "a.jsonl") throws {
        let f = Darwin.open(chats.appending(path: name).path, O_WRONLY | O_APPEND); guard f >= 0 else { throw CocoaError(.fileNoSuchFile) }; defer { Darwin.close(f) }
        let d = Array(text.utf8); guard Darwin.write(f, d, d.count) == d.count else { throw CocoaError(.fileWriteUnknown) }
    }
    func date(_ name: String, _ d: Date) throws { try FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: chats.appending(path: name).path) }

    @discardableResult func count() async throws -> Bool { try await engine.usageCounter().count(engine.countedRoots(), until: ProcessInfo.processInfo.systemUptime + 60, rest: 0) }
    func report(_ q: UsageQuery = UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), zone: "UTC"), prices: PriceBook? = nil, macs: [String: String] = [:], now: Date = at("2026-12-01T00:00:00Z")) async throws -> UsageReport { try await engine.usage(q, prices: prices, macs: macs, now: now) }
    func total() async throws -> UsageTokens { try await count(); return try await report().total.tokens }
    /// The other Mac asks this one until there is nothing new, exactly as over the link: through JSON.
    func send(to other: UsageMac, limit: Int = 2, now: Date = at("2026-12-01T00:00:00Z")) async throws {
        var received: (book: String, next: Int)?
        for _ in 0..<1000 {
            let (book, cursor, saved) = try await other.engine.usageCursor(of: id)
            let totals = received?.book == book ? received?.next ?? saved : saved
            let moved = try await other.engine.usageMoved(of: id, book: book)
            let p = try await Wire.decoder().decode(UsagePage.self, from: Wire.encoder().encode(engine.usagePage(after: cursor, book: book, limit: limit, moved: moved, totals: totals)))
            try await other.engine.addUsage(p, from: id, now: now); if !p.more { return }
            if p.totals != nil, let next = p.totalsNext { received = (p.book, next) }
        }
        Issue.record("The pages never ended.")
    }
}
func at(_ s: String) -> Date { try! Date(s, strategy: .iso8601) }

/// A Claude reply. Its input leaves the cache out.
func reply(_ id: String, _ time: String, new: Int = 10, read: Int = 0, w5: Int = 0, w1: Int = 0, out: Int = 5, think: Int = 0, session: String = "s1", agent: String? = nil, model: String = "amber", cwd: String = "/work/Park", more: String = "") -> String {
    #"{"parentUuid":null,"isSidechain":\#(agent != nil),\#(agent.map { "\"agentId\":\"\($0)\"," } ?? "")"cwd":"\#(cwd)","sessionId":"\#(session)","message":{"model":"\#(model)","id":"m\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"say \"usage\":{ out loud \\"}],"usage":{"input_tokens":\#(new),"cache_creation_input_tokens":\#(w5 + w1),"cache_read_input_tokens":\#(read),"cache_creation":{"ephemeral_5m_input_tokens":\#(w5),"ephemeral_1h_input_tokens":\#(w1)},"output_tokens":\#(out),"output_tokens_details":{"thinking_tokens":\#(think)}\#(more)}},"requestId":"r\#(id)","type":"assistant","timestamp":"\#(time)"}"#
}
func said(_ text: String, _ time: String = "2026-05-01T09:00:00.000Z") -> String { #"{"type":"user","sessionId":"s1","timestamp":"\#(time)","message":{"role":"user","content":"\#(text)"}}"# }

/// Codex counts the cache inside its input. The five are input, cached, written, output, thinking.
private func counts(_ n: [Int]) -> String { #"{"input_tokens":\#(n[0]),"cached_input_tokens":\#(n[1]),"cache_write_input_tokens":\#(n[2]),"output_tokens":\#(n[3]),"reasoning_output_tokens":\#(n[4]),"total_tokens":\#(n[0] + n[3])}"# }
func meta(_ id: String, _ time: String, session: String? = nil, parent: String? = nil, fork: String? = nil) -> String {
    #"{"timestamp":"\#(time)","type":"session_meta","payload":{"id":"\#(id)","session_id":"\#(session ?? id)"\#(parent.map { ",\"parent_thread_id\":\"\($0)\"" } ?? "")\#(fork.map { ",\"forked_from_id\":\"\($0)\"" } ?? ""),"cwd":"/work/Brook"}}"#
}
func turn(_ time: String, model: String = "mint") -> String { #"{"timestamp":"\#(time)","type":"turn_context","payload":{"model":"\#(model)"}}"# }
func total(_ time: String, _ t: [Int], last: [Int]? = nil) -> String { #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\#(counts(t))\#(last.map { ",\"last_token_usage\":" + counts($0) } ?? "")}}}"# }
func record(_ id: String, _ time: String, _ n: [Int], thread: String = "c1", session: String = "c1") -> String { #"{"timestamp":"\#(time)","type":"token_usage_record","payload":{"model":null,"response_id":"\#(id)","session_id":"\#(session)","thread_id":"\#(thread)","usage":\#(counts(n))}}"# }

struct FakePrices: PriceBook {
    /// Dollars per million: new input, cache read, 5 min, 1 h, output.
    var models: [String: [(from: Date, rates: [Double?])]], step: (tokens: Int, times: Double)?
    var version: String { "test" }
    var sizeSteps: [Int] { step.map { [$0.tokens] } ?? [] }
    func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? {
        let r = models[model]?.last { $0.from <= at }?.rates[TokenKind.allCases.firstIndex(of: kind)!]
        return r.map { $0 * (step.map { inputTokens > $0.tokens ? $0.times : 1 } ?? 1) }
    }
    func changes(from: Date, to: Date) -> [Date] { models.values.flatMap { $0.map(\.from) }.filter { $0 > from && $0 < to } }
}
