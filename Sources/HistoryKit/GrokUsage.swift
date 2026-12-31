import Darwin
import Foundation
import HelperCore

/// Grok Build's terminal program keeps each chat in a folder of its own: `~/.grok/sessions/<url-encoded folder>/<session id>/`.
/// Two small JSON files there are read, nothing else:
///
/// - `usage.json`, the program's own record of what each turn used, the one `grok usage <session id>` prints: `turns`, each with
///   `turnNumber`, `turnId`, `endedAt`, `inputTokens`, `outputTokens`, `cacheCreationTokens`, `reasoningTokens`, `totalTokens`,
///   `modelCalls`, `costUsdTicks`, `primaryModelId` and `modelUsage` (per model: `inputTokens`, `outputTokens`, `cacheReadInputTokens`,
///   `cacheCreationInputTokens`). `session` holds the same figures for the whole chat.
/// - `summary.json` beside it, for the folder the chat ran in (`info.cwd`), the model (`current_model_id`), its kind and its parent.
///
/// Its other files are the conversation itself (`updates.jsonl`, `chat_history.jsonl`) and are not opened here. Neither is the sign-in.
/// Subagents' chats are left out: their use is already in the turn of the chat that started them, as Grok Build documents.
enum GrokUsage {
    static let fileName = "usage.json"
    /// Larger than any real one by far. A file this big is not what it says it is.
    private static let most = 16 << 20, mostTurns = 100_000

    struct Read: Sendable { var items: [UsageItem] = [], unreadable = 0 }
    typealias Object = [String: Any]

    static func read(_ file: TranscriptFile, _ places: UsagePlaces, after: Double?) throws -> Read {
        let url = file.url, folder = url.deletingLastPathComponent()
        guard url.lastPathComponent == fileName, Clean.canRead(url), Clean.canRead(url.resolvingSymlinksInPath()),
              let usage = object(url.path) else { throw CocoaError(.fileReadCorruptFile) }
        let summary = object(folder.appending(path: "summary.json").path) ?? [:]
        let info = summary["info"] as? Object ?? [:]
        guard let run = places.label(string(info["id"]) ?? folder.lastPathComponent, limit: 160), UUID(uuidString: run) != nil else { throw CocoaError(.fileReadCorruptFile) }
        let kind = string(summary["session_kind"])?.lowercased() ?? ""
        if kind.contains("subagent") { return Read() }
        let chat = string(summary["parent_session_id"]).flatMap { places.label($0, limit: 160) }.flatMap { UUID(uuidString: $0) != nil ? $0 : nil } ?? run
        let cwd = string(info["cwd"]) ?? Self.cwd(of: folder.deletingLastPathComponent())
        let place = cwd.flatMap { $0.hasPrefix("/") && Clean.allowed($0) ? places.look($0) : nil }
        let fallbackModel = string(summary["current_model_id"]) ?? string((usage["session"] as? Object)?["primaryModelId"])
        let lastTime = time(summary["last_active_at"]) ?? time(summary["updated_at"]) ?? time(usage["updatedAt"]) ?? file.modified

        var out = Read()
        func add(key: String, at: Double?, model raw: String?, tokens: UsageTokens) {
            guard tokens.total > 0 else { return }
            let when = at ?? lastTime
            guard when > (after ?? 0) else { return }
            let model = places.claudeModel(raw)
            out.items.append(UsageItem(key: UsageItem.key(key), at: when, provider: .grok, model: model.name, project: place?.project, chat: chat, run: run,
                                       fast: model.fast, ran: place?.ran ?? 1, told: model.name != nil, grade: at == nil ? 1 : 2, folderName: place?.folder, tokens: tokens))
        }
        func turn(_ t: Object, index: Int, slot: String) {
            let id = string(t["turnId"]).flatMap { places.label($0, limit: 160) }
            let number = (t["turnNumber"] as? NSNumber).flatMap { n in count(n).map { String($0) } } ?? String(index)
            let base = id.map { "grok|turn|\($0)" } ?? "grok|\(run)|\(slot)|\(number)"
            let at = time(t["endedAt"])
            let models = (t["modelUsage"] as? Object ?? [:]).compactMap { name, v -> (String, Object)? in (v as? Object).map { (name, $0) } }
                .filter { has($0.1) }.sorted { $0.0 < $1.0 }.prefix(32)
            if !models.isEmpty {
                // Per model, so each is priced as itself. Whether input counts the cache too is told by the turn's total.
                let full = isFull(models.map(\.1), total: count(t["totalTokens"]))
                for (name, m) in models {
                    var tokens = Self.tokens(m, full: full)
                    if models.count == 1, tokens.thinking == 0, let r = count(t["reasoningTokens"]) { tokens.thinking = r; tokens.output = max(tokens.output, r) }
                    add(key: base + "|" + name, at: at, model: name, tokens: tokens)
                }
            } else if has(t) {
                add(key: base, at: at, model: string(t["primaryModelId"]) ?? fallbackModel, tokens: tokens(t, full: nil))
            } else if t["inputTokens"] != nil || t["outputTokens"] != nil || t["totalTokens"] != nil {
                out.unreadable += 1
            }
        }
        if let turns = usage["turns"] as? [Any] {
            for (i, t) in turns.prefix(mostTurns).enumerated() {
                guard let t = t as? Object else { out.unreadable += 1; continue }
                turn(t, index: i + 1, slot: "turn")
            }
        } else if let whole = usage["session"] as? Object {
            // Only the whole chat's figures: one request, at its last turn.
            turn(whole, index: 0, slot: "session")
        }
        return out
    }

    /// Grok Build's headless answers count only uncached input as input, so that total = input + cache read + cache write + output.
    /// Its live session updates count all of it as input. When the turn's total says which, that is followed; otherwise input is new input.
    static func tokens(_ o: Object, full: Bool?) -> UsageTokens {
        let input = count(o["inputTokens"]) ?? count(o["input_tokens"]) ?? 0
        let output = count(o["outputTokens"]) ?? count(o["output_tokens"]) ?? 0
        let write = count(o["cacheCreationTokens"]) ?? count(o["cacheCreationInputTokens"]) ?? count(o["cacheWriteTokens"]) ?? count(o["cache_creation_input_tokens"]) ?? 0
        var read = count(o["cacheReadTokens"]) ?? count(o["cacheReadInputTokens"]) ?? count(o["cache_read_input_tokens"])
        let thinking = count(o["reasoningTokens"]) ?? count(o["reasoning_tokens"]) ?? 0
        let total = count(o["totalTokens"]) ?? count(o["total_tokens"])
        var isFull = full ?? false
        if full == nil, let total {
            if read == nil, total > input + write + output { read = total - input - write - output }     // the rest of the total is what came from the cache
            else if total == input + output, (read ?? 0) + write > 0, input >= (read ?? 0) + write { isFull = true }
        }
        let cached = read ?? 0, fresh = isFull ? max(0, input - cached - write) : input
        return UsageTokens(newInput: fresh, cacheRead: cached, cacheWrite5m: write, output: max(output, thinking), thinking: thinking)
    }
    /// Whether the models' input already holds their cache, by the turn's total. nil: the total does not tell.
    private static func isFull(_ models: [Object], total: Int?) -> Bool? {
        guard let total else { return nil }
        var plain = 0, all = 0
        for m in models {
            let t = tokens(m, full: false); plain += t.newInput + t.output; all += t.total
        }
        return all == total ? false : plain == total && all != plain ? true : nil
    }
    private static func has(_ o: Object) -> Bool {
        ["inputTokens", "outputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "cacheCreationTokens", "totalTokens", "input_tokens", "output_tokens"].contains { count(o[$0]) != nil }
    }

    /// A whole number of tokens, never a true or false and never more than anybody could use.
    static func count(_ v: Any?) -> Int? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite, n.doubleValue >= 0, n.doubleValue < 1e12, n.doubleValue.rounded() == n.doubleValue else { return nil }
        return n.intValue
    }
    private static func string(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty || $0.utf8.count > 4096 ? nil : $0 } }
    /// ISO 8601 text, or seconds or milliseconds since 1970.
    static func time(_ v: Any?) -> Double? {
        if let s = v as? String, s.utf8.count <= 64 {
            let d = (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(s, strategy: .iso8601))
            return d.map(\.timeIntervalSince1970).flatMap(plausible)
        }
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let x = n.doubleValue
        return plausible(x > 1e14 ? x / 1e6 : x > 1e11 ? x / 1000 : x)
    }
    private static func plausible(_ t: Double) -> Double? { t.isFinite && t > 1_600_000_000 && t < 4_000_000_000 ? t : nil }

    /// The folder a group of chats ran in: its name is that folder, url-encoded. A name too long for that is a slug, and a `.cwd` file beside the chats says it.
    static func cwd(of group: URL) -> String? {
        let name = group.lastPathComponent
        if let decoded = name.removingPercentEncoding, decoded.hasPrefix("/") { return decoded }
        guard let data = whole(group.appending(path: ".cwd").path, most: 8192), let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), s.hasPrefix("/") else { return nil }
        return s
    }
    private static func object(_ path: String) -> Object? {
        guard let data = whole(path, most: most) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? Object
    }
    /// A regular file only, never a link, read whole.
    private static func whole(_ path: String, most: Int) -> Data? {
        var s = stat()
        guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size <= most else { return nil }
        return FileManager.default.contents(atPath: path).flatMap { $0.count <= most ? $0 : nil }
    }
}
