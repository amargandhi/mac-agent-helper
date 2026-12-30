import Foundation
import HelperCore
import SQLite3

/// What Antigravity keeps about a chat beside its transcript, in `conversations/CHAT.db`: which model gave each answer, how much of it was thinking,
/// the folder it worked in and the chat that started it. Many versions leave all of that out of the transcript.
/// Its blobs are protocol buffers without a published form, so only the few fields below are taken, and only when they look like what they should be.
/// Prompts and answers are in there too. They are passed over, never kept.
struct GravityChat: Sendable {
    struct Answer: Sendable, Equatable { var model: String? = nil; var rejected = false; var input = 0, cached = 0, output = 0, thinking = 0 }
    var answers: [Int: Answer] = [:]      // by the number of the step in the transcript
    var folder: String?, parent: String?
    private var last: Int64 = -1, about = false

    /// The model of this step. One the database does not have (yet) takes that of the answer before it, or else of the first one after it.
    func model(_ step: Int) -> (name: String, told: Bool)? {
        if answers[step]?.rejected == true { return nil }
        if let m = answers[step]?.model { return (m, true) }
        let known = answers.filter { $0.value.model != nil }
        guard let k = known.keys.filter({ $0 < step }).max() ?? known.keys.min(), let m = known[k]?.model else { return nil }
        return (m, false)
    }

    /// `…/brain/CHAT/.system_generated/logs/transcript.jsonl` belongs to `…/conversations/CHAT.db`.
    static func database(of transcript: String) -> String? {
        AntigravityChats.database(of: transcript).flatMap { Clean.allowed($0) ? $0 : nil }
    }
    /// Changes when the database does. nil: there is none.
    static func stamp(_ path: String) -> String? {
        var s = stat(), w = stat(); guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        let wal = lstat(path + "-wal", &w) == 0 ? "\(w.st_size) \(w.st_mtimespec.tv_sec).\(w.st_mtimespec.tv_nsec)" : ""
        return "\(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(wal)"
    }

    /// Adds what is new since the last call. Reads only; a database that is busy or has another form changes nothing.
    mutating func read(_ path: String) {
        guard Clean.canRead(URL(fileURLWithPath: path)), let p = AntigravityChats.open(path) else { return }; defer { sqlite3_close(p) }
        func rows(_ sql: String, _ after: Int64?, _ take: (Int64, ProtoBytes) -> Void) {
            var s: OpaquePointer?; guard sqlite3_prepare_v2(p, sql, -1, &s, nil) == SQLITE_OK else { return }; defer { sqlite3_finalize(s) }
            if let after { sqlite3_bind_int64(s, 1, after) }
            while sqlite3_step(s) == SQLITE_ROW { if let b = sqlite3_column_blob(s, 1) { take(sqlite3_column_int64(s, 0), ProtoBytes(b.assumingMemoryBound(to: UInt8.self), Int(sqlite3_column_bytes(s, 1)))) } }
        }
        if !about { rows("SELECT 0,data FROM trajectory_metadata_blob LIMIT 1", nil) { _, b in
            about = true
            folder = AntigravityChats.folder(in: b); b.each { f, _, v in if f == 5 { parent = v?.text(160).flatMap(Clean.id) ?? parent } }
        } }
        var from = last
        rows("SELECT idx,data FROM gen_metadata WHERE idx>? ORDER BY idx", last) { i, b in
            guard let (steps, a) = Self.answer(b) else { return }        // being written still: looked at again next time
            from = i; for s in steps { answers[s] = a }
        }
        last = from
    }
    private static func answer(_ b: ProtoBytes) -> (steps: [Int], Answer)? {
        var steps: [Int] = [], id: String?, label: String?, use: ProtoBytes?, hasID = false
        b.each { f, n, v in switch f {
            case 1: v?.each { g, _, w in switch g { case 4: use = w; case 19: hasID = true; id = w?.text(80); case 21: label = w?.text(80); default: break } }
            case 2: if let v { steps += v.numbers(most: 1000) } else { steps.append(Int(clamping: n)) }
            default: break
        } }
        guard !steps.isEmpty, let use else { return nil }
        var a = Answer(model: hasID && id == nil ? nil : name(id: id, label: label))
        a.rejected = hasID && a.model == nil
        use.each { f, n, v in guard v == nil else { return }; let n = Int(clamping: n); switch f { case 2: a.input = n; case 3: a.output = n; case 5: a.cached = n; case 9: a.thinking = n; default: break } }
        return (steps, a)
    }
    /// One name for each model, the one newer transcripts use: `gemini-4-neon` and "Gemini 4 Neon (XHigh)" make `gemini-4-neon-xhigh`.
    static func name(id: String?, label: String?) -> String? {
        let settings = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra", "thinking", "fast"]
        var title = label?.lowercased().trimmingCharacters(in: .whitespaces) ?? "", setting: String?
        if title.hasSuffix(")"), let i = title.lastIndex(of: "(") {
            let w = title[title.index(after: i)...].dropLast()
            if let value = settings.first(where: { $0 == w }) { setting = value; title = title[..<i].trimmingCharacters(in: .whitespaces) }
        }
        var name = id?.lowercased() ?? ""
        if name.isEmpty {
            guard ["gemini ", "claude ", "gpt"].contains(where: title.hasPrefix) else { return nil }
            name = title.replacingOccurrences(of: " ", with: "-"); if name.hasPrefix("claude-") { name = name.replacingOccurrences(of: ".", with: "-") }
        }
        // Keep effort in the recorded id for older readers. Never turn an unknown id
        // into a known model on the strength of its label.
        let model = Catalogue.usageModel(name)
        if model.known {
            if name.contains("-tiered") { name = name.replacingOccurrences(of: "-tiered", with: "") }
            if let setting, (setting == "fast" ? !model.fast : model.effort == nil) {
                let variant = Catalogue.usageModel(name + "-" + setting)
                if variant.id == model.id && (setting == "fast" ? variant.fast : variant.effort == setting) { name += "-" + setting }
            }
            return Clean.label(name)
        }
        if let id, !id.isEmpty { name = id }
        // Deployment names may include a provider, version or date. Never keep paths or addresses.
        guard name.utf8.count <= 80, !name.contains(".."), !name.contains("//"), !name.contains(":/"), !name.contains("/Users/"),
              name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:/-]+(?:@[A-Za-z0-9_-]+)?(?:\[1[mM]\])?$"#, options: .regularExpression) != nil else { return nil }
        return Clean.label(name)
    }
}

/// The chats looked at last, so a chat that goes on is not read from its start for every new line.
final class GravityChats {
    private var kept: [String: (stamp: String, chat: GravityChat)] = [:], order: [String] = []
    func chat(_ transcript: String) -> GravityChat? {
        guard let path = GravityChat.database(of: transcript) else { return nil }
        guard let now = GravityChat.stamp(path) else { return kept[path]?.chat }
        var c = kept[path]?.chat ?? GravityChat(); if kept[path]?.stamp == now { return c }
        c.read(path); guard GravityChat.stamp(path) == now else { return c }        // it was written to meanwhile: read once more next time
        if kept[path] == nil { order.append(path); if order.count > 32 { kept[order.removeFirst()] = nil } }
        kept[path] = (now, c); return c
    }
    /// The chat a person started, for a sub-agent of any depth.
    func top(_ transcript: String, _ id: String, _ c: GravityChat?) -> String {
        var top = id, c = c, seen: Set = [id], path = transcript
        while let p = c?.parent, seen.insert(p).inserted, seen.count < 10 { path = path.replacingOccurrences(of: "/brain/\(top)/", with: "/brain/\(p)/"); top = p; c = chat(path) }
        return top
    }
}
