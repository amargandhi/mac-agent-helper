import CryptoKit
import Foundation
import HelperCore

/// Gemini CLI's chats, as its version 0.71 writes them (packages/core/src/services/chatRecordingService.ts):
///
/// `~/.gemini/tmp/<project>/chats/session-<time>-<id8>.jsonl`, and a helper's chat in `chats/<parent session>/<its id>.jsonl`.
/// The first line is the chat itself: `sessionId`, `projectHash` (SHA-256 of the project folder's path), `startTime`, `kind`, sometimes `directories`.
/// Then one line for each message, written again whole each time it changes, so the last line with an id is that message. A reply is
/// `"type":"gemini"` with `model` and `tokens` {input, output, cached, thoughts, tool, total}, from Google's usage figures for that answer.
/// `{"$set":{…}}` changes the chat's own fields, `{"$rewindTo":id}` and `{"$patch":…}` take messages back out of the conversation.
///
/// Older versions wrote one JSON object per chat, `session-*.json`, written again whole as it grew. A chat that is taken up again is
/// copied to a `.jsonl` beside it with the same ids, so the same reply has the same key in both and counts once.
///
/// `<project>` is a short name from `~/.gemini/projects.json` ({"projects": {path: name}}), with the path itself in `<project>/.project_root`.
/// Before that it was the SHA-256 of the path. Under `sandbox-exec` the same tree is in `~/.cache/.gemini`.
enum GeminiChats {
    /// Too large to be a chat. Older files hold every tool's whole output, but not this much.
    static let mostWhole = 64 << 20

    /// A chat of Gemini CLI, from where it is alone: its own lines say nothing that tells them from Claude's.
    static func isChat(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 4, let name = parts.last, name.hasSuffix(".jsonl") || name.hasSuffix(".json") else { return false }
        guard parts.dropLast().contains(where: { $0 == ".gemini" }) else { return false }
        let n = parts.count
        if parts[n - 2] == "chats" { return name.hasPrefix("session-") }
        return parts[n - 3] == "chats"
    }
    /// One written whole, as versions before the JSONL files did.
    static func isWhole(_ path: String) -> Bool { path.hasSuffix(".json") && isChat(path) }

    /// Which names in a folder of Gemini CLI's may be chats, by the whole path: a project's folder, its `chats`, a helper's folder in there, and the chats.
    /// Logs, tool output, checkpoints and plans are passed over, and so is the folder of programs it keeps.
    static func allows(_ path: String, directory: Bool) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true), n = parts.count
        guard n >= 2, let name = parts.last else { return false }
        if directory { return name == "chats" || parts[n - 2] == "chats" || parts[n - 2] == "tmp" && name != "bin" }
        guard name.hasSuffix(".jsonl") || name.hasSuffix(".json") else { return false }
        if parts[n - 2] == "chats" { return name.hasPrefix("session-") }
        return n >= 3 && parts[n - 3] == "chats"
    }

    /// The parts of a chat's path: the project's own folder under tmp, and the parent chat when it is a helper's.
    static func folders(_ path: String) -> (project: String, parent: String?)? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let i = parts.lastIndex(of: "chats"), i >= 1, i + 1 < parts.count else { return nil }
        let project = parts[..<i].joined(separator: "/"), parent = i + 2 < parts.count ? String(parts[i + 1]) : nil
        return (project, parent)
    }

    /// Of a chat written whole, the lines the JSONL files would have: the chat's own fields, then each reply with its figures. Nothing else is needed.
    static func lines(_ data: Data) -> [Data]? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var head: [String: Any] = [:]
        for k in ["sessionId", "projectHash", "startTime", "lastUpdated", "kind", "directories"] { if let v = o[k] { head[k] = v } }
        func line(_ x: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: x, options: [.withoutEscapingSlashes]) }
        var out = [line(head)].compactMap { $0 }
        for case let m as [String: Any] in o["messages"] as? [Any] ?? [] where m["type"] as? String == "gemini" && m["tokens"] is [String: Any] {
            var r: [String: Any] = [:]
            for k in ["id", "timestamp", "type", "model", "tokens"] { if let v = m[k] { r[k] = v } }
            if let l = line(r) { out.append(l) }
        }
        return out
    }

    /// Prompt tokens include those read from the cache. Thoughts are billed as output and tool-use prompts as input, so `total` is all four.
    static func tokens(input: Int, cached: Int, output: Int, thoughts: Int, tool: Int) -> UsageTokens {
        let read = min(cached, input)
        return UsageTokens(newInput: input - read + tool, cacheRead: read, output: output + thoughts, thinking: thoughts)
    }
}

/// The folder each of Gemini CLI's projects is for, looked up once for each project's folder under tmp.
final class GeminiProjects {
    private var known: [String: String?] = [:]
    private var registry: [String: [String: String]] = [:]       // by tmp folder: project name → its path

    /// The project's own folder, as Gemini CLI wrote it. nil when nothing says.
    func root(_ chat: String, hash: String?) -> String? {
        guard let project = GeminiChats.folders(chat)?.project else { return nil }
        if let r = known[project] { return r }
        let r = Self.marker(project) ?? fromRegistry(project, hash: hash)
        if known.count >= 256 { known = [:] }
        known[project] = r; return r
    }
    /// `.project_root`: one line, the path.
    private static func marker(_ project: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: project + "/.project_root") else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 4097), d.count <= 4096, let s = String(data: d, encoding: .utf8) else { return nil }
        return Self.path(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private func fromRegistry(_ project: String, hash: String?) -> String? {
        let tmp = (project as NSString).deletingLastPathComponent, name = (project as NSString).lastPathComponent
        let all = registry[tmp] ?? Self.registry((tmp as NSString).deletingLastPathComponent + "/projects.json")
        registry[tmp] = all
        if let p = all.first(where: { $0.value == name })?.key { return Self.path(p) }
        // A folder from before the short names is named by the hash of the path, which the chat also says.
        for want in [name, hash].compactMap({ $0 }) where want.utf8.count == 64 {
            if let p = all.keys.first(where: { Self.hash($0) == want.lowercased() }) { return Self.path(p) }
        }
        return nil
    }
    private static func registry(_ file: String) -> [String: String] {
        guard let h = FileHandle(forReadingAtPath: file) else { return [:] }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: (4 << 20) + 1), d.count <= 4 << 20,
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let p = o["projects"] as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in p.prefix(10_000) { if let v = v as? String { out[k] = v } }
        return out
    }
    static func hash(_ path: String) -> String { SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined() }
    private static func path(_ s: String) -> String? { s.hasPrefix("/") && s.utf8.count <= 4096 && Clean.allowed(s) ? s : nil }
}
