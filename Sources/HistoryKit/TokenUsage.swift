import CryptoKit
import Foundation
import HelperCore

enum UsageTold {
    enum Amount { case newInput, cacheRead, cacheWrite5m, cacheWrite1h, cacheWrite, output, thinking }
    static func amounts(_ provider: Provider) -> Set<Amount> {
        switch provider {
        case .claude: [.newInput, .cacheRead, .cacheWrite5m, .cacheWrite1h, .output, .thinking]
        case .codex: [.newInput, .cacheRead, .cacheWrite, .output, .thinking]
        case .antigravity: [.newInput, .cacheRead, .output]
        // Grok Build's usage.json: input, output, cache writes and reasoning per turn; cache reads per model, or as the rest of the turn's total.
        case .grok: [.newInput, .cacheRead, .cacheWrite, .output, .thinking]
        // Gemini CLI writes prompt, cached, output, thoughts and tool-use prompt tokens for each reply. Nothing says what was written to a cache.
        case .gemini: [.newInput, .cacheRead, .output, .thinking]
        // Each newer provider's reader narrows this to what its chats really say (docs/PROVIDERS.md).
        // OpenCode's messages and Copilot CLI's session ends both say cache writes, without how long for.
        case .opencode, .copilot: [.newInput, .cacheRead, .cacheWrite, .output, .thinking]
        case .muse: [.newInput, .cacheRead, .output, .thinking]
        }
    }
}

struct UsageMiss: Codable, Sendable, Equatable {
    var key: Int64, reason: String, tokens: Int?
    static let most = 100
    var checked: Self {
        let known = ["messages_changed", "previous_message_not_found", "system_changed", "tools_changed", "model_changed", "unavailable"]
        return Self(key: key, reason: known.contains(reason) ? reason : "other", tokens: tokens.flatMap { (0..<1_000_000_000_000).contains($0) ? $0 : nil })
    }
}

/// One billed request. The same request has the same key in every file and on every Mac.
struct UsageItem: Sendable {
    var key: Int64, at: Double, provider: Provider, model: String?, project: String?, chat: String, run: String
    var copiedIn: String?
    var copiedKey: Int64?                 // old key when neither a message nor a request id was recorded
    var fast = false
    var ran = 1                           // 2: its folder is in this Mac's home, so it ran here. 0: in a home this Mac does not have. 1: cannot tell
    var asked: String?, effort: String?, version: String?, origin: String?      // what was chosen, and the tool that wrote it; kept once for each run
    var ownSignIn = false                 // from the Claude desktop app, which shares the chat folder but not its sign-in
    var told = false                      // the reply itself named the model. Otherwise it is the one that was asked for, or the one before
    var isAdvice = false                  // from a second model that was asked for advice: billed, but not the one that answered
    /// How far this sighting can be trusted: 0 is part of a reply, or counted by an older version, 1 a whole one that is a copy, 2 a whole one in the chat that made it.
    var grade = 2
    var folderName: String?               // the last part of its folder's path, when that is not the project: a worktree, or a folder inside a repository
    var written: Double?                  // when this sighting was written; nil: at `at`, which is the earliest of them all
    var tokens: UsageTokens, miss: UsageMiss? = nil
    var gravity: GravityUsage.Link? = nil
    var t3 = false, t3File: Int64? = nil   // the file hash is only needed for requests without an id

    var seen: Int64 { Int64(((written ?? at) * 1000).rounded()) }

    /// A reply is written over several lines and copied into other files. One whole sighting is kept, never the highest of each
    /// figure: a correction that moves tokens from one kind to another would otherwise be added to what it corrects.
    mutating func join(_ o: UsageItem) {
        var a = self, b = o; let first = a.at <= b.at ? a : b, second = a.at <= b.at ? b : a; a.written = Double(a.seen) / 1000; b.written = Double(b.seen) / 1000
        if UsageItem.beats(b.evidence, a.evidence) || b.evidence == a.evidence && (b.model ?? "") > (a.model ?? "") { swap(&a, &b) }
        if a.miss == nil { a.miss = b.miss }
        else if a.miss?.tokens == nil { a.miss?.tokens = b.miss?.tokens }
        a.fast = a.fast || b.fast
        a.tokens.takeHour(from: b.tokens)
        if a.model == nil || !a.told && b.told { a.model = b.model; a.told = b.told }        // a model that was named beats one that was only asked for
        a.at = first.at; a.chat = first.chat; a.run = first.run; a.project = first.project ?? second.project; a.ran = max(a.ran, b.ran); a.folderName = first.project != nil ? first.folderName : second.folderName
        if second.copiedIn == first.chat { a.chat = second.chat; a.run = second.run }; a.copiedIn = first.copiedIn ?? second.copiedIn; a.copiedKey = first.copiedKey ?? second.copiedKey
        a.asked = a.asked ?? b.asked; a.effort = a.effort ?? b.effort; a.version = a.version ?? b.version; a.origin = a.origin ?? b.origin; self = a
    }
    /// What decides between two sightings, most important first. The same in memory, in the database and on every Mac.
    var evidence: [Int64] { Self.evidence(grade: grade, seen: seen, told: told, fast: fast, tokens) }
    static func evidence(grade: Int, seen: Int64, told: Bool, fast: Bool, _ t: UsageTokens) -> [Int64] {
        [Int64(grade), grade > 0 ? seen : 0, Int64(t.total), Int64(t.cacheWrite1h), Int64(t.cacheWrite), Int64(t.cacheRead), Int64(t.thinking), told ? 1 : 0, fast ? 1 : 0]
    }
    static func beats(_ a: [Int64], _ b: [Int64]) -> Bool { b.lexicographicallyPrecedes(a) }
    static func key(_ parts: String) -> Int64 {
        var parts = parts, h = SHA256(); parts.withUTF8 { h.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        return h.finalize().withUnsafeBytes { $0.loadUnaligned(as: Int64.self).littleEndian }
    }
}
extension UsageTokens {
    /// Not every line says how long the cache was written for, so for the same amount the length is taken from the one that does.
    mutating func takeHour(from o: Self) { if cacheWrite1h == 0, o.cacheWrite1h > 0, cacheWrite == o.cacheWrite { cacheWrite1h = o.cacheWrite1h; cacheWrite5m = o.cacheWrite5m } }
}
