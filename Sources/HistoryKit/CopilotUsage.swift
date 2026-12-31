import Foundation
import HelperCore

/// GitHub Copilot CLI writes each session as lines of events in `~/.copilot/session-state/`: `<id>.jsonl` in older versions,
/// `<id>/events.jsonl` in newer ones. A line is {"type", "data", "id", "timestamp"}.
///
/// Copilot does not keep a figure for each request: its `assistant.usage` events are sent to whoever is listening and not written down.
/// What is written is the session's total for each model when the session ends, in `session.shutdown`:
/// `data.modelMetrics.<model>.usage` {inputTokens, outputTokens, reasoningTokens, cacheReadTokens, cacheWriteTokens} and
/// `requests.count`. inputTokens holds the cache too. So a session's tokens are known only once it has ended, as one sighting for each model
/// at that time; one that is still open, or ended without saying, has no tokens yet: unknown, not zero. A session that is taken up again
/// and ends again starts its figures anew and writes another end, which is counted as well.
///
/// Not from GitHub's own documentation, which does not describe these files: from the open parsers llm-tokei and obol, which agree on
/// the shape. Whether outputTokens holds the reasoning is not said anywhere; like every other provider's, it is taken to.
enum CopilotUsage {
    struct Line {
        var kind: String, at: Double?, id: String?, cwd: String? = nil, model: String? = nil
        var models: [(name: String, tokens: UsageTokens)] = []
        /// An end whose figures make no sense: missing, and said so.
        var broken = false
    }

    /// The kinds of Copilot CLI's events, by their first word.
    static func isEvent(_ kind: String) -> Bool { ["session.", "user.", "assistant.", "tool.", "system.", "subagent."].contains(where: kind.hasPrefix) }

    /// Only the start and end of a session, and a change of model, are looked at.
    static func matters(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        UsageBytes.find(#""session.shutdown""#, p, n) != nil || UsageBytes.find(#""session.start""#, p, n) != nil
            || UsageBytes.find(#""session.resume""#, p, n) != nil || UsageBytes.find(#""session.model_change""#, p, n) != nil
    }

    /// The chat's id: its folder's name for `<id>/events.jsonl`, the file's for `<id>.jsonl`.
    static func chat(_ path: String) -> String {
        let url = URL(filePath: path), name = url.lastPathComponent
        if name == "events.jsonl" || name == "events.jsonl.zst" { return url.deletingLastPathComponent().lastPathComponent }
        return name.hasSuffix(".jsonl.zst") ? String(name.dropLast(10)) : url.deletingPathExtension().lastPathComponent
    }

    /// nil: a line of another kind, or no whole line.
    static func line(_ b: UsageBytes) -> Line? {
        var kind: String?, data = -1, dataEnd = -1, at: Double?, id: String?
        guard b.isWhole({ k, v, e in
            switch k {
            case "type": kind = b.text(v, e)
            case "data": data = v; dataEnd = e
            case "timestamp": at = b.time(v, e)
            case "id": id = b.text(v, e)
            default: break
            }
        }), let kind, ["session.start", "session.resume", "session.shutdown", "session.model_change"].contains(kind) else { return nil }
        var line = Line(kind: kind, at: at, id: id)
        guard b.isObject(data), dataEnd - data < 1 << 20,
              let o = (try? JSONSerialization.jsonObject(with: Data(bytes: b.p + data, count: dataEnd - data))) as? [String: Any] else {
            line.broken = kind == "session.shutdown"; return line
        }
        let context = o["context"] as? [String: Any]
        line.cwd = (context?["cwd"] ?? o["cwd"]) as? String
        line.model = (o["selectedModel"] ?? o["newModel"]) as? String
        guard kind == "session.shutdown" else { return line }
        guard let metrics = o["modelMetrics"] as? [String: Any] else { return line }      // a session that ended without using a model
        func count(_ v: Any?) -> Int? {
            guard let v else { return 0 }
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let d = n.doubleValue; guard d.isFinite, d >= 0, d < 1e12, d == d.rounded() else { return nil }; return Int(d)
        }
        for (name, value) in metrics.sorted(by: { $0.key < $1.key }).prefix(64) {
            guard let usage = (value as? [String: Any])?["usage"] as? [String: Any],
                  let input = count(usage["inputTokens"]), let output = count(usage["outputTokens"]), let reasoning = count(usage["reasoningTokens"]),
                  let read = count(usage["cacheReadTokens"]), let write = count(usage["cacheWriteTokens"]) else { line.broken = true; continue }
            // The cache is part of inputTokens. A total that says less than its own cache makes no sense.
            guard input >= read + write else { line.broken = true; continue }
            let tokens = UsageTokens(newInput: input - read - write, cacheRead: read, cacheWrite5m: write, output: max(output, reasoning), thinking: reasoning)   // how long the cache is written for: not said
            if tokens.total > 0 { line.models.append((name, tokens)) }
        }
        return line
    }

    /// One sighting for each model at the end of a session.
    static func items(_ line: Line, chat: String, place: (project: String?, ran: Int, folder: String?)?, _ places: UsagePlaces) -> [UsageItem] {
        guard line.kind == "session.shutdown", let at = line.at else { return [] }
        let end = line.id.flatMap { places.label($0, limit: 160) } ?? String(Int64(at * 1000))
        return line.models.map { m in
            // Copilot names some models with its own prefix, "copilot/…".
            var raw = m.name.split(separator: "/").last.map(String.init) ?? m.name
            // And Claude's with dots, "claude-sonnet-4.5", where Anthropic writes "claude-sonnet-4-5".
            if raw.lowercased().hasPrefix("claude-") { raw = raw.replacingOccurrences(of: ".", with: "-") }
            let model = places.claudeModel(raw)
            return UsageItem(key: UsageItem.key("copilot|\(chat)|\(end)|\(m.name)"), at: at, provider: .copilot, model: model.name, project: place?.project,
                             chat: chat, run: chat, fast: model.fast, ran: place?.ran ?? 1, told: model.name != nil, folderName: place?.folder, tokens: m.tokens)
        }
    }
}
